import Foundation
import Network

enum FileShareServerState: Equatable, Sendable {
    case stopped
    case starting
    case running(port: UInt16)
    case failed(String)
}

/// 局域网 HTTP 文件服务：不需要在 Windows 安装任何软件，浏览器打开界面即可上传/下载。
/// 仅绑定 TCP 端口、仅访问用户选择的共享目录；不写共享目录之外的位置。
final class FileShareServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.unixnu.shengcompanion.httpserver")
    private var listener: NWListener?
    private var handlers: [ObjectIdentifier: HTTPConnectionHandler] = [:]
    private var rootURL: URL
    private var accessCode: String
    private var port: UInt16
    private let stateHandler: (FileShareServerState) -> Void
    private var currentState: FileShareServerState = .stopped

    init(rootURL: URL, port: UInt16, accessCode: String, stateHandler: @escaping (FileShareServerState) -> Void) {
        self.rootURL = rootURL
        self.port = port
        self.accessCode = accessCode
        self.stateHandler = stateHandler
    }

    func update(rootURL: URL? = nil, accessCode: String? = nil) {
        queue.async {
            if let rootURL { self.rootURL = rootURL }
            if let accessCode { self.accessCode = accessCode }
        }
    }

    func start() {
        queue.async {
            guard self.listener == nil else { return }
            guard let nwPort = NWEndpoint.Port(rawValue: self.port) else {
                self.setState(.failed("端口无效（\(self.port)）"))
                return
            }
            do {
                let parameters = NWParameters.tcp
                parameters.allowLocalEndpointReuse = true
                let listener = try NWListener(using: parameters, on: nwPort)
                self.listener = listener
                self.setState(.starting)
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.setState(.running(port: self.port))
                    case .failed(let error):
                        self.listener?.stateUpdateHandler = nil
                        self.listener?.cancel()
                        self.listener = nil
                        self.setState(.failed("监听失败：\(error.localizedDescription)"))
                    case .waiting(let error):
                        self.listener?.stateUpdateHandler = nil
                        self.listener?.cancel()
                        self.listener = nil
                        self.setState(.failed("无法监听端口 \(self.port)：\(error.localizedDescription)（可能端口被占用，请换一个端口重试）"))
                    case .cancelled:
                        self.setState(.stopped)
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    self?.accept(connection)
                }
                listener.start(queue: self.queue)
            } catch {
                self.listener = nil
                self.setState(.failed("无法启动文件服务：\(error.localizedDescription)"))
            }
        }
    }

    func stop() {
        queue.async {
            self.listener?.stateUpdateHandler = nil
            self.listener?.newConnectionHandler = nil
            self.listener?.cancel()
            self.listener = nil
            let activeHandlers = Array(self.handlers.values)
            self.handlers.removeAll()
            for handler in activeHandlers {
                handler.cancel()
            }
            self.setState(.stopped)
        }
    }

    private func setState(_ state: FileShareServerState) {
        currentState = state
        stateHandler(state)
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        let handler = HTTPConnectionHandler(
            connection: connection,
            queue: queue,
            rootProvider: { [weak self] in self?.rootURL ?? URL(fileURLWithPath: NSTemporaryDirectory()) },
            accessCodeProvider: { [weak self] in self?.accessCode ?? "" },
            onClose: { [weak self] in self?.handlers.removeValue(forKey: id) }
        )
        handlers[id] = handler
        handler.start()
    }
}

struct HTTPRequest {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]

    var token: String { query["k"] ?? "" }

    static func parse(_ headerData: Data) -> HTTPRequest? {
        guard let text = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        guard let components = URLComponents(string: "http://localhost" + target) else { return nil }
        let rawPath = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        let path = rawPath.removingPercentEncoding ?? rawPath
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let range = line.range(of: ":") else { continue }
            let key = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                headers[key] = value
            }
        }
        return HTTPRequest(method: method, path: path, query: query, headers: headers)
    }
}

final class HTTPConnectionHandler: @unchecked Sendable {
    private final class UploadContext {
        let tempURL: URL
        let finalURL: URL
        let fileName: String
        let totalBytes: Int64
        var remaining: Int64
        let handle: FileHandle

        init(tempURL: URL, finalURL: URL, fileName: String, totalBytes: Int64, handle: FileHandle) {
            self.tempURL = tempURL
            self.finalURL = finalURL
            self.fileName = fileName
            self.totalBytes = totalBytes
            self.remaining = totalBytes
            self.handle = handle
        }
    }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let rootProvider: () -> URL
    private let accessCodeProvider: () -> String
    private let onClose: () -> Void

    private var headerBuffer = Data()
    private var request: HTTPRequest?
    private var upload: UploadContext?
    private var closed = false
    private var didFinish = false

    private static let maxHeaderBytes = 64 * 1024
    private static let maxUploadBytes: Int64 = 64 * 1024 * 1024 * 1024

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        rootProvider: @escaping () -> URL,
        accessCodeProvider: @escaping () -> String,
        onClose: @escaping () -> Void
    ) {
        self.connection = connection
        self.queue = queue
        self.rootProvider = rootProvider
        self.accessCodeProvider = accessCodeProvider
        self.onClose = onClose
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.receive()
            case .failed, .cancelled:
                self?.finish()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func cancel() {
        connection.cancel()
        finish()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                self.process(data)
            }
            if self.closed { return }
            if isComplete || error != nil {
                self.closeNow()
                return
            }
            self.receive()
        }
    }

    private func process(_ data: Data) {
        if request == nil {
            headerBuffer.append(data)
            let separator = Data([13, 10, 13, 10])
            guard let headerEnd = headerBuffer.range(of: separator) else {
                if headerBuffer.count > Self.maxHeaderBytes {
                    sendError(status: 431, reason: "Request Header Fields Too Large", message: "请求头过大")
                }
                return
            }
            let headerData = headerBuffer.subdata(in: 0..<headerEnd.lowerBound)
            let bodyStart = headerEnd.upperBound
            let leftover = headerBuffer.count > bodyStart
                ? headerBuffer.subdata(in: bodyStart..<headerBuffer.count)
                : Data()
            headerBuffer.removeAll(keepingCapacity: false)

            guard let parsed = HTTPRequest.parse(headerData) else {
                sendError(status: 400, reason: "Bad Request", message: "请求格式错误")
                return
            }
            request = parsed
            if parsed.method == "PUT", parsed.path == "/api/upload" {
                beginUpload(parsed, initialBody: leftover)
            } else {
                handleSimple(parsed)
            }
        } else if upload != nil {
            appendUpload(data)
        }
    }

    // MARK: - 简单请求（列表 / 下载 / 页面 / 健康检查）

    private func handleSimple(_ req: HTTPRequest) {
        guard isAuthorized(req) else {
            sendError(status: 401, reason: "Unauthorized", message: "需要访问口令：请使用应用中显示的完整链接打开。")
            return
        }
        switch (req.method, req.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            let body = Self.loadIndexHTML()
            sendResponse(status: 200, reason: "OK", contentType: "text/html; charset=utf-8", body: body)
        case ("GET", "/api/health"):
            let body = jsonData(["ok": true, "app": "ShengCompanion"])
            sendResponse(status: 200, reason: "OK", contentType: "application/json; charset=utf-8", body: body)
        case ("GET", "/api/files"):
            serveListing(req)
        case ("GET", "/download"), ("HEAD", "/download"):
            serveDownload(req, headOnly: req.method == "HEAD")
        case ("GET", "/favicon.ico"):
            sendResponse(status: 204, reason: "No Content", contentType: "image/x-icon", body: Data())
        default:
            if req.method == "PUT" {
                sendError(status: 405, reason: "Method Not Allowed", message: "仅支持 PUT /api/upload。")
            } else {
                sendError(status: 404, reason: "Not Found", message: "未找到该路径。")
            }
        }
    }

    private func isAuthorized(_ req: HTTPRequest) -> Bool {
        let required = accessCodeProvider()
        if required.isEmpty { return true }
        return req.token == required
    }

    private func serveListing(_ req: HTTPRequest) {
        let root = rootProvider()
        let relative = req.query["path"] ?? ""
        guard let dirURL = SharedPath.resolve(root: root, relative: relative) else {
            sendError(status: 403, reason: "Forbidden", message: "路径无效或超出共享目录。")
            return
        }
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: dirURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            sendError(status: 404, reason: "Not Found", message: "目录不存在。")
            return
        }
        let normalizedRelative = SharedPath.normalize(relative) ?? ""
        var entries: [[String: Any]] = []
        let names = (try? fm.contentsOfDirectory(atPath: dirURL.path)) ?? []
        for name in names where !name.hasPrefix(".") {
            if entries.count >= 2000 { break }
            let itemURL = dirURL.appendingPathComponent(name)
            let values = try? itemURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            let itemIsDirectory = values?.isDirectory ?? false
            let size = Int64(values?.fileSize ?? 0)
            let modified = (values?.contentModificationDate ?? Date(timeIntervalSince1970: 0)).timeIntervalSince1970
            entries.append([
                "name": name,
                "isDirectory": itemIsDirectory,
                "size": size,
                "modified": modified
            ])
        }
        entries.sort { lhs, rhs in
            let lhsDir = lhs["isDirectory"] as? Bool ?? false
            let rhsDir = rhs["isDirectory"] as? Bool ?? false
            if lhsDir != rhsDir { return lhsDir && !rhsDir }
            let lhsName = lhs["name"] as? String ?? ""
            let rhsName = rhs["name"] as? String ?? ""
            return lhsName.localizedCaseInsensitiveCompare(rhsName) == .orderedAscending
        }
        let body = jsonData([
            "ok": true,
            "path": normalizedRelative,
            "entries": entries
        ])
        sendResponse(status: 200, reason: "OK", contentType: "application/json; charset=utf-8", body: body)
    }

    private func serveDownload(_ req: HTTPRequest, headOnly: Bool) {
        let relative = req.query["path"] ?? ""
        guard let fileURL = SharedPath.resolve(root: rootProvider(), relative: relative) else {
            sendError(status: 403, reason: "Forbidden", message: "路径无效或超出共享目录。")
            return
        }
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: fileURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            sendError(status: 404, reason: "Not Found", message: "文件不存在。")
            return
        }
        let attributes = try? fm.attributesOfItem(atPath: fileURL.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let filename = fileURL.lastPathComponent
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encodedName = filename.addingPercentEncoding(withAllowedCharacters: allowed) ?? filename
        let headers = headerBytes(
            status: 200,
            reason: "OK",
            contentType: "application/octet-stream",
            contentLength: Int(size),
            extra: ["Content-Disposition": "attachment; filename*=UTF-8''\(encodedName)"]
        )
        closed = true
        if headOnly {
            connection.send(content: headers, completion: .contentProcessed { [weak self] _ in self?.closeNow() })
            return
        }
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            closed = false
            sendError(status: 500, reason: "Internal Server Error", message: "无法打开文件。")
            return
        }
        connection.send(content: headers, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil {
                try? handle.close()
                self.closeNow()
                return
            }
            self.sendNextChunk(handle: handle)
        })
    }

    private func sendNextChunk(handle: FileHandle) {
        let chunk: Data
        do {
            chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
        } catch {
            try? handle.close()
            closeNow()
            return
        }
        if chunk.isEmpty {
            try? handle.close()
            closeNow()
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil {
                try? handle.close()
                self.closeNow()
                return
            }
            self.sendNextChunk(handle: handle)
        })
    }

    // MARK: - 上传（PUT /api/upload?path=&name=）

    private func beginUpload(_ req: HTTPRequest, initialBody: Data) {
        guard isAuthorized(req) else {
            sendError(status: 401, reason: "Unauthorized", message: "需要访问口令：请使用应用中显示的完整链接打开。")
            return
        }
        let directoryRelative = req.query["path"] ?? ""
        let fileName = req.query["name"] ?? ""
        guard SharedPath.isSafeFileName(fileName) else {
            sendError(status: 400, reason: "Bad Request", message: "文件名无效。")
            return
        }
        guard let directoryURL = SharedPath.resolve(root: rootProvider(), relative: directoryRelative) else {
            sendError(status: 403, reason: "Forbidden", message: "上传目录无效或超出共享目录。")
            return
        }
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            sendError(status: 404, reason: "Not Found", message: "上传目录不存在。")
            return
        }
        let finalURL = directoryURL.appendingPathComponent(fileName).standardizedFileURL
        var finalIsDirectory: ObjCBool = false
        if fm.fileExists(atPath: finalURL.path, isDirectory: &finalIsDirectory), finalIsDirectory.boolValue {
            sendError(status: 409, reason: "Conflict", message: "目标位置已有同名文件夹。")
            return
        }
        guard let lengthText = req.headers["content-length"], let total = Int64(lengthText), total >= 0 else {
            sendError(status: 411, reason: "Length Required", message: "上传请求必须带 Content-Length。")
            return
        }
        guard total <= Self.maxUploadBytes else {
            sendError(status: 413, reason: "Payload Too Large", message: "单文件超过 64 GiB 上限。")
            return
        }
        if let expect = req.headers["expect"], expect.lowercased().contains("100-continue") {
            connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .contentProcessed { _ in })
        }

        let tempURL = directoryURL.appendingPathComponent(".upload-\(UUID().uuidString).part")
        guard fm.createFile(atPath: tempURL.path, contents: nil) else {
            sendError(status: 500, reason: "Internal Server Error", message: "无法创建临时文件（磁盘空间或权限不足）。")
            return
        }
        do {
            let handle = try FileHandle(forWritingTo: tempURL)
            upload = UploadContext(
                tempURL: tempURL,
                finalURL: finalURL,
                fileName: fileName,
                totalBytes: total,
                handle: handle
            )
        } catch {
            try? fm.removeItem(at: tempURL)
            sendError(status: 500, reason: "Internal Server Error", message: "无法写入临时文件：\(error.localizedDescription)")
            return
        }
        if initialBody.isEmpty {
            if total == 0, let ctx = upload {
                finalizeUpload(ctx)
            }
        } else {
            appendUpload(initialBody)
        }
    }

    private func appendUpload(_ data: Data) {
        guard let ctx = upload, !data.isEmpty else { return }
        let count = Int(min(Int64(data.count), ctx.remaining))
        if count > 0 {
            do {
                try ctx.handle.write(contentsOf: Data(data.prefix(count)))
            } catch {
                abortUpload(ctx, message: "写入文件失败：\(error.localizedDescription)")
                return
            }
            ctx.remaining -= Int64(count)
        }
        if ctx.remaining <= 0 {
            finalizeUpload(ctx)
        }
    }

    private func finalizeUpload(_ ctx: UploadContext) {
        upload = nil
        do {
            try ctx.handle.close()
            let fm = FileManager.default
            if fm.fileExists(atPath: ctx.finalURL.path) {
                try fm.removeItem(at: ctx.finalURL)
            }
            try fm.moveItem(at: ctx.tempURL, to: ctx.finalURL)
            let body = jsonData([
                "ok": true,
                "name": ctx.fileName,
                "size": ctx.totalBytes
            ])
            sendResponse(status: 200, reason: "OK", contentType: "application/json; charset=utf-8", body: body)
        } catch {
            fmRemoveQuietly(ctx.tempURL)
            sendError(status: 500, reason: "Internal Server Error", message: "保存上传文件失败：\(error.localizedDescription)")
        }
    }

    private func abortUpload(_ ctx: UploadContext, message: String) {
        upload = nil
        try? ctx.handle.close()
        try? FileManager.default.removeItem(at: ctx.tempURL)
        sendError(status: 500, reason: "Internal Server Error", message: message)
    }

    private func fmRemoveQuietly(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - 响应与关闭

    private func headerBytes(status: Int, reason: String, contentType: String, contentLength: Int, extra: [String: String] = [:]) -> Data {
        var lines = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: \(contentType)",
            "Content-Length: \(contentLength)",
            "Connection: close",
            "Cache-Control: no-store"
        ]
        for (key, value) in extra.sorted(by: { $0.key < $1.key }) {
            lines.append("\(key): \(value)")
        }
        lines.append("")
        lines.append("")
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    private func jsonData(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [])) ?? Data("{}".utf8)
    }

    private func sendResponse(status: Int, reason: String, contentType: String, body: Data) {
        guard !closed else { return }
        closed = true
        var payload = headerBytes(status: status, reason: reason, contentType: contentType, contentLength: body.count)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { [weak self] _ in
            self?.closeNow()
        })
    }

    private func sendError(status: Int, reason: String, message: String) {
        let body = jsonData(["ok": false, "error": message])
        sendResponse(status: status, reason: reason, contentType: "application/json; charset=utf-8", body: body)
    }

    private func closeNow() {
        connection.cancel()
        finish()
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        closed = true
        connection.stateUpdateHandler = nil
        if let upload {
            try? upload.handle.close()
            try? FileManager.default.removeItem(at: upload.tempURL)
            self.upload = nil
        }
        onClose()
    }

    private static func loadIndexHTML() -> Data {
        if let url = Bundle.module.url(forResource: "index", withExtension: "html", subdirectory: "Resources"),
           let data = try? Data(contentsOf: url) {
            return data
        }
        let fallback = "<!doctype html><html lang=\"zh-CN\"><meta charset=\"utf-8\"><title>Sheng 伴侣 · 文件互传</title>" +
            "<h3>文件互传服务已启动</h3><p>前端页面资源缺失（Resources/index.html）。请重新构建应用，或使用 /api/files 与 /download 接口。</p></html>"
        return Data(fallback.utf8)
    }
}
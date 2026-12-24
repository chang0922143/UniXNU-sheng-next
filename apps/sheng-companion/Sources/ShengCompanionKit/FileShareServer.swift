import Foundation
import Darwin

enum FileShareServerState: Equatable, Sendable {
    case stopped
    case starting
    case running(port: UInt16)
    case failed(String)
}

struct HandlerError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 局域网 HTTP 文件服务（POSIX socket 实现，不依赖 Network.framework）。
/// 每个连接在阻塞 socket 上由独立工作线程处理，响应后关闭连接；避免 NWConnection 回调重入/释放导致崩溃。
/// 只绑定 TCP 端口、只访问用户选择的共享目录；不写共享目录之外的位置。
final class FileShareServer: @unchecked Sendable {
    private let acceptQueue = DispatchQueue(label: "com.unixnu.shengcompanion.accept")
    private let lock = NSLock()
    private var listenerFD: Int32 = -1
    private var listenerSource: DispatchSourceRead?
    private var handlers: [UInt64: HTTPConnectionHandler] = [:]
    private var nextConnectionID: UInt64 = 1
    private var rootURL: URL
    private var accessCode: String
    private var port: UInt16
    private let stateHandler: (FileShareServerState) -> Void

    init(rootURL: URL, port: UInt16, accessCode: String, stateHandler: @escaping (FileShareServerState) -> Void) {
        self.rootURL = rootURL
        self.port = port
        self.accessCode = accessCode
        self.stateHandler = stateHandler
    }

    func update(rootURL: URL? = nil, accessCode: String? = nil) {
        lock.lock()
        if let rootURL { self.rootURL = rootURL }
        if let accessCode { self.accessCode = accessCode }
        lock.unlock()
        if let rootURL {
            AppLog.info("文件服务共享目录更新为：\(rootURL.path)")
        }
    }

    func start() {
        acceptQueue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    private func startOnQueue() {
        lock.lock()
        let alreadyRunning = listenerSource != nil
        lock.unlock()
        if alreadyRunning { return }

        setState(.starting)
        guard port >= 1 else {
            let message = "端口无效（\(port)）"
            AppLog.error(message)
            setState(.failed(message))
            return
        }

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            let err = String(cString: strerror(errno))
            let message = "无法创建套接字：\(err)"
            AppLog.error(message)
            setState(.failed(message))
            return
        }

        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: 0)

        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = String(cString: strerror(errno))
            Darwin.close(fd)
            let message = "无法监听端口 \(port)：\(err)（端口可能被占用或权限不足，请换一个端口重试）"
            AppLog.error(message)
            setState(.failed(message))
            return
        }

        guard Darwin.listen(fd, 32) == 0 else {
            let err = String(cString: strerror(errno))
            Darwin.close(fd)
            let message = "无法监听端口 \(port)：\(err)"
            AppLog.error(message)
            setState(.failed(message))
            return
        }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptConnections()
        }
        source.setCancelHandler {
            _ = Darwin.close(fd)
        }

        lock.lock()
        listenerFD = fd
        listenerSource = source
        lock.unlock()
        source.resume()

        AppLog.info("文件服务监听已就绪：0.0.0.0:\(port)，socket fd=\(fd)")
        setState(.running(port: port))
    }

    private func acceptConnections() {
        while true {
            lock.lock()
            let fd = listenerFD
            let active = listenerSource != nil
            lock.unlock()
            guard active, fd >= 0 else { return }

            var addr = sockaddr_in()
            var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &addr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(fd, sa, &addrLen)
                }
            }
            if clientFD < 0 {
                let err = errno
                if err == EAGAIN || err == EWOULDBLOCK { return }
                if err == EINTR { continue }
                AppLog.warn("accept 失败：\(String(cString: strerror(err)))")
                return
            }

            configureClientSocket(clientFD)
            let peer = peerDescription(addr)

            lock.lock()
            let id = nextConnectionID
            nextConnectionID += 1
            let fallbackRoot = rootURL
            let fallbackCode = accessCode
            let handler = HTTPConnectionHandler(
                fd: clientFD,
                id: id,
                peer: peer,
                rootProvider: { [weak self] in self?.snapshotRootURL() ?? fallbackRoot },
                accessCodeProvider: { [weak self] in self?.snapshotAccessCode() ?? fallbackCode },
                onClose: { [weak self] in self?.removeHandler(id: id) }
            )
            handlers[id] = handler
            lock.unlock()

            AppLog.info("接受连接 #\(id)：\(peer)")
            DispatchQueue.global(qos: .utility).async {
                handler.run()
            }
        }
    }

    private func configureClientSocket(_ fd: Int32) {
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 120, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        // 明确使用阻塞模式，保证一个连接一个工作线程时读写语义简单可靠。
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }
    }

    private func peerDescription(_ addr: sockaddr_in) -> String {
        var copy = addr
        var host = [CChar](repeating: 0, count: 64)
        _ = withUnsafePointer(to: &copy.sin_addr) { ptr in
            inet_ntop(AF_INET, UnsafeRawPointer(ptr), &host, socklen_t(host.count))
        }
        let ip = host.withUnsafeBufferPointer { buffer -> String in
            guard let base = buffer.baseAddress else { return "?" }
            return String(cString: base)
        }
        let peerPort = UInt16(bigEndian: addr.sin_port)
        return "\(ip):\(peerPort)"
    }

    private func snapshotRootURL() -> URL {
        lock.lock()
        defer { lock.unlock() }
        return rootURL
    }

    private func snapshotAccessCode() -> String {
        lock.lock()
        defer { lock.unlock() }
        return accessCode
    }

    private func removeHandler(id: UInt64) {
        lock.lock()
        handlers.removeValue(forKey: id)
        lock.unlock()
    }

    func stop() {
        acceptQueue.async { [weak self] in
            self?.stopOnQueue()
        }
    }

    private func stopOnQueue() {
        lock.lock()
        let source = listenerSource
        listenerSource = nil
        listenerFD = -1
        let activeHandlers = Array(handlers.values)
        handlers.removeAll()
        lock.unlock()

        if let source {
            source.cancel()
        }
        for handler in activeHandlers {
            handler.cancel()
        }
        AppLog.info("文件服务已停止")
        setState(.stopped)
    }

    private func setState(_ state: FileShareServerState) {
        stateHandler(state)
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
    private let fd: Int32
    private let id: UInt64
    private let peer: String
    private let rootProvider: () -> URL
    private let accessCodeProvider: () -> String
    private let onClose: () -> Void
    private let stateLock = NSLock()
    private var finished = false

    private static let maxHeaderBytes = 64 * 1024
    private static let maxUploadBytes: Int64 = 64 * 1024 * 1024 * 1024

    init(
        fd: Int32,
        id: UInt64,
        peer: String,
        rootProvider: @escaping () -> URL,
        accessCodeProvider: @escaping () -> String,
        onClose: @escaping () -> Void
    ) {
        self.fd = fd
        self.id = id
        self.peer = peer
        self.rootProvider = rootProvider
        self.accessCodeProvider = accessCodeProvider
        self.onClose = onClose
    }

    /// 由 FileShareServer.stop() 从其他线程调用：shutdown 唤醒阻塞的 recv/send，fd 由 run() 的 defer 统一关闭。
    func cancel() {
        stateLock.lock()
        let done = finished
        stateLock.unlock()
        if done { return }
        _ = Darwin.shutdown(fd, SHUT_RDWR)
        AppLog.info("连接 #\(id) 收到取消请求（shutdown）")
    }

    func run() {
        AppLog.info("连接 #\(id) 开始处理（\(peer)）")
        defer { finish() }
        do {
            let (request, leftover) = try readRequest()
            AppLog.info("连接 #\(id) 请求：\(request.method) \(request.path)（Content-Length=\(request.headers["content-length"] ?? "-")，预读正文 \(leftover.count) 字节）")
            if request.method == "PUT", request.path == "/api/upload" {
                handleUpload(request, initialBody: leftover)
            } else {
                handleSimple(request)
            }
        } catch {
            AppLog.warn("连接 #\(id) 处理结束：\(error.localizedDescription)")
        }
    }

    private func finish() {
        stateLock.lock()
        if finished {
            stateLock.unlock()
            return
        }
        finished = true
        stateLock.unlock()
        Darwin.close(fd)
        AppLog.info("连接 #\(id) 关闭")
        onClose()
    }

    // MARK: - 读取请求

    private func readRequest() throws -> (HTTPRequest, Data) {
        let separator = Data([13, 10, 13, 10])
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            if let range = buffer.range(of: separator) {
                let headerData = buffer.subdata(in: 0..<range.lowerBound)
                let leftover = buffer.count > range.upperBound
                    ? buffer.subdata(in: range.upperBound..<buffer.count)
                    : Data()
                guard let parsed = HTTPRequest.parse(headerData) else {
                    sendError(status: 400, reason: "Bad Request", message: "请求格式错误")
                    throw HandlerError(message: "请求头无法解析")
                }
                return (parsed, leftover)
            }
            if buffer.count > Self.maxHeaderBytes {
                sendError(status: 431, reason: "Request Header Fields Too Large", message: "请求头过大")
                throw HandlerError(message: "请求头过大")
            }
            let count = try recvChunk(into: &chunk)
            if count == 0 {
                throw HandlerError(message: "客户端在发送完整请求头前关闭连接")
            }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }

    private func recvChunk(into buffer: inout [UInt8]) throws -> Int {
        while true {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.recv(fd, base, raw.count, 0)
            }
            if count > 0 { return count }
            if count == 0 { return 0 }
            let err = errno
            if err == EINTR { continue }
            if err == EAGAIN || err == EWOULDBLOCK {
                throw HandlerError(message: "读取超时（120 秒无数据）")
            }
            throw HandlerError(message: "recv 失败：\(String(cString: strerror(err)))")
        }
    }

    private func sendAll(_ data: Data) throws {
        guard !data.isEmpty else { return }
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Void in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let total = raw.count
            var offset = 0
            while offset < total {
                let count = Darwin.send(fd, UnsafeRawPointer(base + offset), total - offset, 0)
                if count > 0 {
                    offset += count
                    continue
                }
                if count < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    throw HandlerError(message: "send 失败：\(String(cString: strerror(err)))")
                }
                throw HandlerError(message: "send 返回 0")
            }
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
        guard let attributes = try? fm.attributesOfItem(atPath: fileURL.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value else {
            sendError(status: 500, reason: "Internal Server Error", message: "无法读取文件信息。")
            return
        }
        let filename = fileURL.lastPathComponent
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encodedName = filename.addingPercentEncoding(withAllowedCharacters: allowed) ?? filename
        let headers = headerBytes(
            status: 200,
            reason: "OK",
            contentType: "application/octet-stream",
            contentLength: Int(clamping: size),
            extra: ["Content-Disposition": "attachment; filename*=UTF-8''\(encodedName)"]
        )
        if headOnly {
            do {
                try sendAll(headers)
                AppLog.info("连接 #\(id) HEAD 下载：\(relative)（\(size) 字节）")
            } catch {
                AppLog.warn("连接 #\(id) HEAD 下载发送失败：\(error.localizedDescription)")
            }
            return
        }
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            sendError(status: 500, reason: "Internal Server Error", message: "无法打开文件。")
            return
        }
        defer { try? handle.close() }
        AppLog.info("连接 #\(id) 开始下载：\(relative)（\(filename)，\(size) 字节）")
        do {
            try sendAll(headers)
            var sent: Int64 = 0
            while true {
                let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
                if chunk.isEmpty { break }
                try sendAll(chunk)
                sent += Int64(chunk.count)
            }
            AppLog.info("连接 #\(id) 下载完成：\(relative)（已发送 \(sent) 字节）")
        } catch {
            AppLog.warn("连接 #\(id) 下载中断：\(relative)：\(error.localizedDescription)")
        }
    }

    // MARK: - 上传（PUT /api/upload?path=&name=）

    private func handleUpload(_ req: HTTPRequest, initialBody: Data) {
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
        AppLog.info("连接 #\(id) 上传开始：目录“\(directoryRelative)”，文件“\(fileName)”，总大小 \(total) 字节")
        if let expect = req.headers["expect"], expect.lowercased().contains("100-continue") {
            do {
                try sendAll(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
            } catch {
                AppLog.warn("连接 #\(id) 发送 100 Continue 失败：\(error.localizedDescription)")
                return
            }
        }

        let tempURL = directoryURL.appendingPathComponent(".upload-\(UUID().uuidString).part")
        guard fm.createFile(atPath: tempURL.path, contents: nil) else {
            sendError(status: 500, reason: "Internal Server Error", message: "无法创建临时文件（磁盘空间或权限不足）。")
            return
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: tempURL)
        } catch {
            try? fm.removeItem(at: tempURL)
            sendError(status: 500, reason: "Internal Server Error", message: "无法写入临时文件：\(error.localizedDescription)")
            return
        }

        var remaining = total
        do {
            if !initialBody.isEmpty {
                let take = Int(min(Int64(initialBody.count), remaining))
                if take > 0 {
                    try handle.write(contentsOf: Data(initialBody.prefix(take)))
                    remaining -= Int64(take)
                }
            }
            var buffer = [UInt8](repeating: 0, count: 256 * 1024)
            while remaining > 0 {
                let count = try recvChunk(into: &buffer)
                if count == 0 {
                    throw HandlerError(message: "上传数据提前结束（还差 \(remaining) 字节）")
                }
                let take = Int(min(Int64(count), remaining))
                if take > 0 {
                    try handle.write(contentsOf: Data(buffer[0..<take]))
                    remaining -= Int64(take)
                }
            }
            try handle.close()
            if fm.fileExists(atPath: finalURL.path) {
                try fm.removeItem(at: finalURL)
            }
            try fm.moveItem(at: tempURL, to: finalURL)
            AppLog.info("连接 #\(id) 上传完成：\(finalURL.path)（\(total) 字节）")
            let body = jsonData([
                "ok": true,
                "name": fileName,
                "size": total
            ])
            sendResponse(status: 200, reason: "OK", contentType: "application/json; charset=utf-8", body: body)
        } catch {
            try? handle.close()
            try? fm.removeItem(at: tempURL)
            AppLog.warn("连接 #\(id) 上传失败：\(error.localizedDescription)")
            sendError(status: 500, reason: "Internal Server Error", message: "保存上传文件失败：\(error.localizedDescription)")
        }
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
        var payload = headerBytes(status: status, reason: reason, contentType: contentType, contentLength: body.count)
        payload.append(body)
        do {
            try sendAll(payload)
            AppLog.info("连接 #\(id) 已发送响应 \(status) \(reason)（\(payload.count) 字节）")
        } catch {
            AppLog.warn("连接 #\(id) 发送响应失败：\(error.localizedDescription)")
        }
    }

    private func sendError(status: Int, reason: String, message: String) {
        let body = jsonData(["ok": false, "error": message])
        sendResponse(status: status, reason: reason, contentType: "application/json; charset=utf-8", body: body)
    }

    private static func loadIndexHTML() -> Data {
        // 不访问 SwiftPM 的 Bundle 资源访问器：它在找不到 bundle 时会 fatalError。
        // 这里优先读取 build-app.sh 直接复制到 Contents/Resources/index.html 的文件，再兼容 bundle 路径。
        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("index.html"))
            candidates.append(resourceURL.appendingPathComponent("Resources/index.html"))
            candidates.append(resourceURL.appendingPathComponent("ShengCompanion_ShengCompanionKit.bundle/Resources/index.html"))
            if let items = try? FileManager.default.contentsOfDirectory(at: resourceURL, includingPropertiesForKeys: nil) {
                for item in items where item.pathExtension == "bundle" {
                    candidates.append(item.appendingPathComponent("Resources/index.html"))
                    candidates.append(item.appendingPathComponent("index.html"))
                }
            }
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/index.html"))
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Resources/index.html"))

        for url in candidates {
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                AppLog.info("已加载网页资源：\(url.path)（\(data.count) 字节）")
                return data
            }
        }
        AppLog.warn("未找到 index.html，使用内置简易页面。已检查：\(candidates.map(\.path).joined(separator: " | "))")
        let fallback = "<!doctype html><html lang=\"zh-CN\"><meta charset=\"utf-8\"><title>Sheng 伴侣 · 文件互传</title>" +
            "<h3>文件互传服务已启动</h3><p>前端页面资源缺失（Resources/index.html）。请重新构建应用，或使用 /api/files 与 /download 接口。</p></html>"
        return Data(fallback.utf8)
    }
}
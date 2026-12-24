import Foundation
import AppKit

struct SharedEntry: Identifiable, Hashable, Sendable {
    let name: String
    let isDirectory: Bool
    let size: Int64

    var id: String { name }
}

@MainActor
final class FileShareViewModel: ObservableObject {
    @Published var settings: FileShareSettings {
        didSet {
            FileShareSettingsStore.save(settings)
            if oldValue.accessCode != settings.accessCode {
                server?.update(accessCode: settings.accessCode)
            }
            if oldValue.sharedFolderPath != settings.sharedFolderPath {
                _ = ensureSharedFolder()
                server?.update(rootURL: sharedFolderURL)
                reloadSharedEntries()
            }
        }
    }
    @Published var serverState: FileShareServerState = .stopped
    @Published var addresses: [NetworkAddress] = []
    @Published var sharedEntries: [SharedEntry] = []
    @Published var notice: String = ""

    private var server: FileShareServer?

    init() {
        var loaded = FileShareSettingsStore.load()
        if loaded.sharedFolderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            loaded.sharedFolderPath = FileShareSettingsStore.defaultSharedFolder().path
        }
        self.settings = loaded
        _ = ensureSharedFolder()
        self.addresses = LocalAddresses.ipv4Addresses()
        self.reloadSharedEntries()
        if loaded.autoStart {
            Task { @MainActor in
                self.startServer()
            }
        }
    }

    var sharedFolderURL: URL {
        let expanded = (settings.sharedFolderPath as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    var isRunning: Bool {
        if case .running = serverState { return true }
        return false
    }

    var isStarting: Bool {
        if case .starting = serverState { return true }
        return false
    }

    @discardableResult
    private func ensureSharedFolder() -> Bool {
        do {
            try FileManager.default.createDirectory(at: sharedFolderURL, withIntermediateDirectories: true)
            return true
        } catch {
            notice = "无法创建共享文件夹：\(error.localizedDescription)"
            return false
        }
    }

    func refreshAddresses() {
        let latest = LocalAddresses.ipv4Addresses()
        if latest != addresses {
            addresses = latest
        }
    }

    func startServer() {
        guard server == nil else { return }
        guard settings.port >= 1 else {
            notice = "端口无效，请填写 1–65535。"
            AppLog.warn("拒绝启动文件服务：端口无效 \(settings.port)")
            return
        }
        guard ensureSharedFolder() else { return }
        notice = ""
        AppLog.info("请求启动文件服务：端口 \(settings.port)，共享目录 \(sharedFolderURL.path)，访问口令\(settings.accessCode.isEmpty ? "关闭" : "开启")")
        let srv = FileShareServer(
            rootURL: sharedFolderURL,
            port: settings.port,
            accessCode: settings.accessCode
        ) { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                self.serverState = state
                if case .failed = state {
                    self.server = nil
                }
            }
        }
        server = srv
        srv.start()
        refreshAddresses()
        reloadSharedEntries()
    }

    func stopServer() {
        server?.stop()
        server = nil
        serverState = .stopped
    }

    func toggleServer() {
        switch serverState {
        case .running, .starting:
            stopServer()
        case .stopped, .failed:
            startServer()
        }
    }

    func restartServer() {
        stopServer()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            self.startServer()
        }
    }

    func setPort(_ rawPort: Int) {
        guard (1...65535).contains(rawPort) else {
            AppLog.warn("忽略无效端口：\(rawPort)")
            notice = "端口需为 1–65535 的整数。"
            return
        }
        let newPort = UInt16(rawPort)
        if settings.port != newPort {
            AppLog.info("文件服务端口修改：\(settings.port) → \(newPort)")
            settings.port = newPort
        }
    }

    func reportInvalidPort(_ raw: String) {
        let shown = raw.isEmpty ? "空" : raw
        notice = "端口需为 1–65535 的整数（当前输入：\(shown)）。"
        AppLog.warn("端口输入无效：\(shown)")
    }

    func chooseSharedFolder(_ url: URL) {
        settings.sharedFolderPath = url.path
    }

    func revealSharedFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([sharedFolderURL])
    }

    func openInBrowser(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        _ = NSWorkspace.shared.open(url)
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        notice = "已复制：\(text)"
    }

    func reloadSharedEntries() {
        let fm = FileManager.default
        let url = sharedFolderURL
        let names = (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
        var entries: [SharedEntry] = []
        for name in names where !name.hasPrefix(".") {
            if entries.count >= 200 { break }
            let itemURL = url.appendingPathComponent(name)
            let values = try? itemURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let isDir = values?.isDirectory ?? false
            let size = Int64(values?.fileSize ?? 0)
            entries.append(SharedEntry(name: name, isDirectory: isDir, size: size))
        }
        entries.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory && !rhs.isDirectory }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        sharedEntries = entries
    }

    func browserURL(for address: NetworkAddress) -> String {
        let code = settings.accessCode.trimmingCharacters(in: .whitespacesAndNewlines)
        var url = "http://\(address.address):\(settings.port)/"
        if !code.isEmpty {
            let encoded = code.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics) ?? code
            url += "?k=\(encoded)"
        }
        return url
    }
}

@MainActor
final class DeviceViewModel: ObservableObject {
    @Published var snapshot: DeviceSnapshot?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var autoRefresh = false

    private let collector = MetricsCollector()

    func refresh(includeStatic: Bool = true) {
        guard !isLoading else { return }
        isLoading = true
        let previous = snapshot
        Task { [weak self] in
            guard let self else { return }
            let newSnapshot = await self.collector.collect(includeStatic: includeStatic, previous: previous)
            self.snapshot = newSnapshot
            self.isLoading = false
            if newSnapshot.commandErrors.count >= 6 {
                self.errorMessage = "多项只读采集命令不可用，部分信息可能显示为“不可用”。"
            } else {
                self.errorMessage = nil
            }
        }
    }
}

@MainActor
final class GraphicsViewModel: ObservableObject {
    @Published var inspection: GraphicsInspection?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var draftValues: [String: String] = [:]
    @Published var draft: BootArgsDraft?
    @Published var draftError: String?
    @Published var notice: String = ""

    private let executor = LocalExecutor()

    func refresh() {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        notice = ""
        Task { [weak self] in
            guard let self else { return }
            let result = await GraphicsService.inspect(executor: self.executor)
            self.inspection = result
            self.isLoading = false
            self.recompute()
        }
    }

    func setValue(_ raw: String, for parameter: GraphicsParameter) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            draftValues.removeValue(forKey: parameter.argumentKey)
        } else {
            draftValues[parameter.argumentKey] = value
        }
        notice = ""
        recompute()
    }

    func reset(_ parameter: GraphicsParameter) {
        draftValues.removeValue(forKey: parameter.argumentKey)
        notice = ""
        recompute()
    }

    func clearAll() {
        draftValues.removeAll()
        notice = ""
        recompute()
    }

    func valueError(for parameter: GraphicsParameter) -> String? {
        guard let value = draftValues[parameter.argumentKey] else { return nil }
        return parameter.validationMessage(for: value)
    }

    private func recompute() {
        for (key, value) in draftValues {
            if let parameter = GraphicsCatalog.parameter(for: key),
               let message = parameter.validationMessage(for: value) {
                draft = nil
                draftError = "\(parameter.title)（\(key)）：\(message)"
                return
            }
        }
        if draftValues.isEmpty {
            draft = nil
            draftError = nil
            return
        }
        do {
            draft = try BootArgsEditor.merge(base: inspection?.bootArgs, overrides: draftValues)
            draftError = nil
        } catch {
            draft = nil
            draftError = error.localizedDescription
        }
    }

    func copyDraft() {
        guard let draft, !draft.text.isEmpty else {
            notice = "暂无可复制的参数草稿。"
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(draft.text, forType: .string)
        notice = draft.isPartial ? "已复制追加参数片段到剪贴板（当前无法读取完整启动参数）。" : "已复制完整启动参数到剪贴板。"
    }

    func exportDraft(to url: URL) {
        guard let draft, !draft.text.isEmpty else {
            notice = "暂无可导出的参数草稿。"
            return
        }
        do {
            let header = "# Sheng 伴侣生成的启动参数草稿\n" +
                "# 说明：本文件不会自动写入设备；请在主机 UniXNU 仓库重新打包 boot 后应用。\n" +
                "# 读取到的当前启动参数：\(inspection?.bootArgsSource ?? "未知")\n" +
                "# 参数总字节数：\(draft.byteCount)\n\n"
            try (header + draft.text + "\n").write(to: url, atomically: true, encoding: .utf8)
            notice = "已导出：\(url.lastPathComponent)"
        } catch {
            notice = "导出失败：\(error.localizedDescription)"
        }
    }
}
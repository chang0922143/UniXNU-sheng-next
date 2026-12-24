import Foundation

public enum AppModule: String, CaseIterable, Identifiable, Sendable {
    case transfer
    case device
    case graphics

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .transfer: return "文件互传"
        case .device: return "设备信息和性能"
        case .graphics: return "图形驱动参数"
        }
    }

    public var subtitle: String {
        switch self {
        case .transfer: return "平板与 Windows 浏览器互传"
        case .device: return "CPU、内存、磁盘、图形与电源"
        case .graphics: return "查看启动参数并生成本地草稿"
        }
    }

    public var symbol: String {
        switch self {
        case .transfer: return "arrow.left.arrow.right.circle"
        case .device: return "speedometer"
        case .graphics: return "slider.horizontal.3"
        }
    }
}

public extension Notification.Name {
    static let shengSelectModule = Notification.Name("com.unixnu.shengcompanion.selectModule")
    static let shengRefresh = Notification.Name("com.unixnu.shengcompanion.refresh")
}

/// “文件互传”持久化设置。只保存端口、共享目录和可选的访问口令，不保存任何系统凭据。
struct FileShareSettings: Codable, Equatable, Sendable {
    var port: UInt16 = 8787
    var sharedFolderPath: String = ""
    var accessCode: String = ""
    var autoStart: Bool = false
}

enum FileShareSettingsStore {
    private static let key = "ShengCompanion.fileShareSettings.v1"

    static func load() -> FileShareSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              var settings = try? JSONDecoder().decode(FileShareSettings.self, from: data) else {
            return FileShareSettings()
        }
        // 旧版本数值输入框在移植 macOS 上可能把端口写成 UInt16 上限 65535；读回时修正为默认 8787。
        if settings.port == 0 || settings.port == 65535 {
            AppLog.warn("读取到异常端口 \(settings.port)，已恢复默认端口 8787")
            settings.port = 8787
        }
        AppLog.info("读取文件互传设置：端口 \(settings.port)，共享目录 \(settings.sharedFolderPath)，口令\(settings.accessCode.isEmpty ? "关闭" : "开启")")
        return settings
    }

    static func save(_ settings: FileShareSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func defaultSharedFolder() -> URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads", isDirectory: true)
        return downloads.appendingPathComponent("Sheng伴侣共享", isDirectory: true)
    }
}
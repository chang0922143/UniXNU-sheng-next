import Foundation
import Darwin

/// 轻量日志：同时写入 `~/Library/Logs/ShengCompanion.log` 与 stderr。
/// 只用 POSIX 文件描述符加锁写入，避免 FileHandle / 重入问题；任何日志失败都不影响主流程。
public enum AppLog {
    private static let lock = NSLock()
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    private static var logFD: Int32 = -1
    private static var crashLogFD: Int32 = -1

    static let logURL: URL = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Logs/ShengCompanion.log")
    }()

    public static var logPath: String { logURL.path }

    /// 安装未捕获异常 / 崩溃信号处理器，并初始化日志文件。重复调用安全。
    public static func installCrashHandlers() {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            // 目录创建失败时后续 open 也会失败，stderr 仍然可用。
        }
        if let attrs = try? fm.attributesOfItem(atPath: logURL.path),
           let size = attrs[.size] as? NSNumber,
           size.int64Value > 4 * 1024 * 1024 {
            try? fm.removeItem(at: logURL)
        }
        lock.lock()
        if logFD < 0 {
            logFD = open(logURL.path, O_WRONLY | O_CREAT | O_APPEND, mode_t(0o644))
        }
        if crashLogFD < 0 {
            crashLogFD = open(logURL.path, O_WRONLY | O_CREAT | O_APPEND, mode_t(0o644))
        }
        shengCrashFD = crashLogFD
        lock.unlock()

        signal(SIGPIPE, SIG_IGN)
        NSSetUncaughtExceptionHandler(shengUncaughtExceptionHandler)
        signal(SIGABRT, shengCrashSignalHandler)
        signal(SIGILL, shengCrashSignalHandler)
        signal(SIGTRAP, shengCrashSignalHandler)
        signal(SIGSEGV, shengCrashSignalHandler)
        signal(SIGBUS, shengCrashSignalHandler)
    }

    public static func info(_ message: String) { write(level: "INFO", message) }
    public static func warn(_ message: String) { write(level: "WARN", message) }
    public static func error(_ message: String) { write(level: "ERROR", message) }
    public static func exception(_ message: String) { write(level: "EXCEPTION", message) }

    private static func write(level: String, _ message: String) {
        lock.lock()
        if logFD < 0 {
            try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            logFD = open(logURL.path, O_WRONLY | O_CREAT | O_APPEND, mode_t(0o644))
        }
        let stamp = dateFormatter.string(from: Date())
        let line = "\(stamp) [\(level)] [pid \(getpid())] \(message)\n"
        line.withCString { ptr in
            let length = strlen(ptr)
            if logFD >= 0 {
                _ = Darwin.write(logFD, ptr, length)
            }
            _ = Darwin.write(STDERR_FILENO, ptr, length)
        }
        lock.unlock()
    }
}

private func shengUncaughtExceptionHandler(_ exception: NSException) {
    var lines: [String] = []
    lines.append("未捕获 Objective-C 异常：\(exception.name.rawValue)")
    lines.append("原因：\(exception.reason ?? "（无）")")
    if !exception.callStackSymbols.isEmpty {
        lines.append("调用栈：\n" + exception.callStackSymbols.joined(separator: "\n"))
    }
    AppLog.exception(lines.joined(separator: "\n"))
}

// 以下全局量只供信号处理器使用：只做 write(2) 和 _exit(2)，避免在信号上下文里使用 Foundation。
private var shengCrashFD: Int32 = -1
private let shengSignalAbortMessage: [UInt8] = Array("\n[FATAL] 收到 SIGABRT（异常终止）\n".utf8)
private let shengSignalIllMessage: [UInt8] = Array("\n[FATAL] 收到 SIGILL（非法指令 / Swift trap）\n".utf8)
private let shengSignalTrapMessage: [UInt8] = Array("\n[FATAL] 收到 SIGTRAP（断点 / Swift trap / fatalError）\n".utf8)
private let shengSignalSegvMessage: [UInt8] = Array("\n[FATAL] 收到 SIGSEGV（段错误 / 非法内存访问）\n".utf8)
private let shengSignalBusMessage: [UInt8] = Array("\n[FATAL] 收到 SIGBUS（总线错误）\n".utf8)

private func shengWriteSignalMessage(_ bytes: [UInt8]) {
    let fd = shengCrashFD
    guard fd >= 0 else { return }
    bytes.withUnsafeBufferPointer { buffer in
        guard let base = buffer.baseAddress else { return }
        _ = Darwin.write(fd, base, buffer.count)
    }
}

private func shengCrashSignalHandler(_ sig: Int32) {
    switch sig {
    case SIGABRT:
        shengWriteSignalMessage(shengSignalAbortMessage)
    case SIGILL:
        shengWriteSignalMessage(shengSignalIllMessage)
    case SIGTRAP:
        shengWriteSignalMessage(shengSignalTrapMessage)
    case SIGSEGV:
        shengWriteSignalMessage(shengSignalSegvMessage)
    case SIGBUS:
        shengWriteSignalMessage(shengSignalBusMessage)
    default:
        break
    }
    _exit(128 + sig)
}
import Foundation
import Darwin

struct CommandResult: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32

    var succeeded: Bool { exitCode == 0 }
}

enum CommandError: LocalizedError, Sendable {
    case launchFailed(String)
    case timedOut(TimeInterval)
    case invalidArgument(String)

    var errorDescription: String? {
        switch self {
        case .launchFailed(let detail):
            return "无法启动命令：\(detail)"
        case .timedOut(let seconds):
            return "命令执行超时（\(Int(seconds)) 秒）"
        case .invalidArgument(let detail):
            return detail
        }
    }
}

final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ value: Data) {
        lock.lock()
        data = value
        lock.unlock()
    }

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func value() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }

    func string() -> String {
        String(decoding: value(), as: UTF8.self)
    }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    func value() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}

enum ProcessRunner {
    static func baseEnvironment(adding extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["LANG"] = "C"
        env["LC_ALL"] = "C"
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin"
        for (key, value) in extra {
            env[key] = value
        }
        return env
    }

    /// 同步执行命令，非零退出码通过 CommandResult 返回，不抛错；只有无法启动或超时才抛错。
    static func runSync(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 20
    ) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = baseEnvironment(adding: environment ?? [:])

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw CommandError.launchFailed("\(executable)：\(error.localizedDescription)")
        }

        let outBox = DataBox()
        let errBox = DataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.set(outPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.set(errPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        let timedOut = LockedFlag()
        let watchdog = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut.set()
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)

        process.waitUntilExit()
        watchdog.cancel()
        group.wait()

        if timedOut.value() {
            throw CommandError.timedOut(timeout)
        }
        return CommandResult(
            stdout: outBox.string(),
            stderr: errBox.string(),
            exitCode: process.terminationStatus
        )
    }

    static func runAsync(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 20
    ) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try runSync(
                        executable: executable,
                        arguments: arguments,
                        environment: environment,
                        timeout: timeout
                    )
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

protocol CommandExecuting: AnyObject, Sendable {
    func run(_ command: String, timeout: TimeInterval) async throws -> CommandResult
}

/// 只读采集在本机（当前运行应用的这台设备）上执行 /bin/sh -c 命令。
final class LocalExecutor: CommandExecuting, @unchecked Sendable {
    func run(_ command: String, timeout: TimeInterval = 20) async throws -> CommandResult {
        try await ProcessRunner.runAsync(
            executable: "/bin/sh",
            arguments: ["-c", command],
            timeout: timeout
        )
    }
}
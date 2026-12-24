import Foundation

struct DeviceInfo: Equatable, Sendable {
    var hostName: String = ""
    var osName: String = ""
    var osVersion: String = ""
    var osBuild: String = ""
    var kernel: String = ""
    var machine: String = ""
    var model: String = ""
    var chip: String = ""
    var cpuCores: String = ""
    var physicalCores: String = ""
    var logicalCores: String = ""
    var memoryBytes: UInt64 = 0
    var pageSize: UInt64 = 0
    var bootTime: Date?
    var uptime: String = ""
    var macModel: String = ""
    var macChip: String = ""
}

struct ProcessSample: Identifiable, Equatable, Sendable {
    let pid: Int
    let name: String
    let cpuPercent: Double
    var id: String { "\(pid)-\(name)" }
}

struct CPUSnapshot: Equatable, Sendable {
    var loadAverage: String = ""
    var load1: Double?
    var userPercent: Double?
    var sysPercent: Double?
    var idlePercent: Double?
    var topProcesses: [ProcessSample] = []
    var frequencyLines: [String] = []
    var speedLimit: Int?
    var thermLogSpeedLimit: Int?
    var thermRaw: String = ""
    var thermLogRaw: String = ""
}

struct MemorySnapshot: Equatable, Sendable {
    var totalBytes: UInt64 = 0
    var pageSize: UInt64 = 0
    var freePages: UInt64?
    var activePages: UInt64?
    var inactivePages: UInt64?
    var speculativePages: UInt64?
    var wiredPages: UInt64?
    var compressorPages: UInt64?
    var swapTotalMB: Double?
    var swapUsedMB: Double?
    var swapFreeMB: Double?
    var pressurePercent: Int?
    var pressureRaw: String = ""
    var vmStatRaw: String = ""
    var swapRaw: String = ""
}

struct DiskSnapshot: Equatable, Sendable {
    var rootUsage: String = ""
    var dataUsage: String = ""
    var dfRaw: String = ""
    var mountSummary: String = ""
    var diskInfo: String = ""
    var diskutilSummary: String = ""
    var iostatRaw: String = ""
}

struct DisplaySnapshot: Equatable, Sendable {
    var gpuName: String = ""
    var metalSupport: String = ""
    var resolution: String = ""
    var uiResolution: String = ""
    var hardwareModel: String = ""
    var hardwareChip: String = ""
    var hardwareMemory: String = ""
    var raw: String = ""
}

struct ThermalSnapshot: Equatable, Sendable {
    var batterySummary: String = ""
    var batteryRaw: String = ""
    var assertionsRaw: String = ""
}

struct NetworkSnapshot: Equatable, Sendable {
    var interfaces: [String] = []
    var defaultRoute: String = ""
}

struct DeviceSnapshot: Sendable {
    var timestamp: Date
    var device: DeviceInfo
    var cpu: CPUSnapshot
    var memory: MemorySnapshot
    var disk: DiskSnapshot
    var display: DisplaySnapshot
    var thermal: ThermalSnapshot
    var network: NetworkSnapshot
    var commandErrors: [String]
}

extension MemorySnapshot {
    func bytes(pages: UInt64?) -> UInt64? {
        guard let pages else { return nil }
        return pages * pageSize
    }
}
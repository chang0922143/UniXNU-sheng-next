import SwiftUI
import AppKit

@MainActor
struct DeviceView: View {
    @ObservedObject var model: DeviceViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let errorMessage = model.errorMessage {
                    ErrorBanner(message: errorMessage)
                }
                if let snapshot = model.snapshot {
                    Text("更新于 \(Formatters.formatTime(snapshot.timestamp)) · 来源：本机只读采集（不修改系统）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    OverviewCard(device: snapshot.device)
                    CPUCard(cpu: snapshot.cpu)
                    MemoryCard(memory: snapshot.memory)
                    DiskCard(disk: snapshot.disk)
                    DisplayCard(display: snapshot.display)
                    ThermalCard(thermal: snapshot.thermal, cpu: snapshot.cpu)
                    NetworkCard(network: snapshot.network)
                    if !snapshot.commandErrors.isEmpty {
                        Card(title: "未采集到的项（已自动跳过）", systemImage: "exclamationmark.triangle") {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(snapshot.commandErrors, id: \.self) { error in
                                    Text("· \(error)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text(model.isLoading ? "正在采集本机只读信息…" : "尚未采集。点击右上角“刷新”开始。")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 220)
                }
            }
            .padding(20)
        }
        .onAppear {
            if model.snapshot == nil && !model.isLoading {
                model.refresh(includeStatic: true)
            }
        }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            if model.autoRefresh && !model.isLoading {
                model.refresh(includeStatic: false)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("设备信息和性能")
                    .font(.system(size: 24, weight: .semibold))
                Text("只读采集当前设备（sheng 平板）的系统、CPU、内存、磁盘、图形与电源信息；缺失的工具或 sysctl 会显示“不可用”。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            HStack(spacing: 10) {
                if model.isLoading {
                    ProgressView().controlSize(.small)
                }
                Toggle("自动刷新（5 秒）", isOn: $model.autoRefresh)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Button {
                    model.refresh(includeStatic: true)
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(model.isLoading)
            }
        }
    }
}

private struct OverviewCard: View {
    let device: DeviceInfo

    var body: some View {
        Card(title: "设备概览", systemImage: "ipad.and.iphone") {
            LazyVGrid(columns: [
                GridItem(.flexible(), alignment: .topLeading),
                GridItem(.flexible(), alignment: .topLeading)
            ], alignment: .leading, spacing: 10) {
                InfoRow(label: "主机名", value: device.hostName.isEmpty ? "—" : device.hostName)
                InfoRow(label: "机型", value: deviceSummary)
                InfoRow(label: "芯片", value: device.macChip.isEmpty ? (device.chip.isEmpty ? "—" : device.chip) : device.macChip)
                InfoRow(label: "系统", value: osSummary)
                InfoRow(label: "CPU 核数", value: coreSummary)
                InfoRow(label: "内存 / 页大小", value: "\(Formatters.formatBytes(device.memoryBytes)) · \(device.pageSize > 0 ? "\(device.pageSize) 字节" : "—")")
                InfoRow(label: "运行时长", value: device.uptime.isEmpty ? "—" : device.uptime)
                InfoRow(label: "启动时间", value: device.bootTime.map { Formatters.formatDateTime($0) } ?? "—")
            }
            if !device.kernel.isEmpty {
                Divider()
                InfoRow(label: "内核", value: device.kernel)
            }
        }
    }

    private var deviceSummary: String {
        var parts: [String] = []
        if !device.macModel.isEmpty { parts.append(device.macModel) }
        if !device.model.isEmpty, device.model != device.macModel { parts.append(device.model) }
        if !device.machine.isEmpty { parts.append(device.machine) }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private var osSummary: String {
        var parts: [String] = []
        let name = device.osName.isEmpty ? "macOS" : device.osName
        parts.append([name, device.osVersion].filter { !$0.isEmpty }.joined(separator: " "))
        if !device.osBuild.isEmpty { parts.append("(\(device.osBuild))") }
        return parts.joined(separator: " ")
    }

    private var coreSummary: String {
        var parts: [String] = []
        if !device.physicalCores.isEmpty { parts.append("物理 \(device.physicalCores)") }
        if !device.logicalCores.isEmpty { parts.append("逻辑 \(device.logicalCores)") }
        if parts.isEmpty, !device.cpuCores.isEmpty { parts.append("ncpu \(device.cpuCores)") }
        return parts.isEmpty ? "—" : parts.joined(separator: " / ")
    }
}

private struct CPUCard: View {
    let cpu: CPUSnapshot

    var body: some View {
        Card(title: "CPU 与调度负载", systemImage: "cpu") {
            LazyVGrid(columns: [
                GridItem(.flexible(), alignment: .topLeading),
                GridItem(.flexible(), alignment: .topLeading),
                GridItem(.flexible(), alignment: .topLeading)
            ], alignment: .leading, spacing: 10) {
                MetricTile(
                    title: "1 / 5 / 15 分钟负载",
                    value: cpu.loadAverage.isEmpty ? "—" : cpu.loadAverage,
                    detail: "Load Avg"
                )
                MetricTile(
                    title: "CPU 使用率",
                    value: cpu.idlePercent.map { String(format: "%.1f%% 空闲", $0) } ?? "—",
                    detail: "user \(Formatters.formatPercent(cpu.userPercent)) · sys \(Formatters.formatPercent(cpu.sysPercent))",
                    tint: idleColor
                )
                MetricTile(
                    title: "降频限制（热管理）",
                    value: speedLimitText,
                    detail: thermLogDetail,
                    tint: speedLimitColor
                )
            }

            Text("频点 / 热管理 sysctl 接口")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            if cpu.frequencyLines.isEmpty {
                Text("当前系统未导出 cpufreq / hw.cpufrequency / perflevel 等频点接口（不可用）。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(cpu.frequencyLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxHeight: 110)
            }

            Text("高 CPU 进程（top 快照）")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            if cpu.topProcesses.isEmpty {
                Text("top 不可用或没有返回进程列表。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(cpu.topProcesses) { process in
                        HStack(spacing: 8) {
                            Text(process.name)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1)
                                .frame(width: 170, alignment: .leading)
                            Text("PID \(process.pid)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(width: 72, alignment: .leading)
                            ProgressView(value: min(max(process.cpuPercent, 0), 100), total: 100)
                                .frame(width: 120)
                            Text(String(format: "%.1f%%", process.cpuPercent))
                                .font(.system(.caption, design: .monospaced))
                                .frame(width: 56, alignment: .trailing)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }

            if !cpu.thermRaw.isEmpty || !cpu.thermLogRaw.isEmpty {
                RawDisclosure(title: "原始 pmset -g therm / thermlog 输出", text: [cpu.thermRaw, cpu.thermLogRaw].filter { !$0.isEmpty }.joined(separator: "\n---\n"))
            }
        }
    }

    private var speedLimitText: String {
        if let limit = cpu.speedLimit {
            return "\(limit)%"
        }
        if let limit = cpu.thermLogSpeedLimit {
            return "\(limit)%"
        }
        return "不可用"
    }

    private var thermLogDetail: String {
        if let limit = cpu.thermLogSpeedLimit {
            return "thermlog 最近限制 \(limit)%"
        }
        return cpu.speedLimit == nil ? "pmset -g therm 未提供 CPU_Speed_Limit" : "thermlog 未提供"
    }

    private var speedLimitColor: Color {
        guard let value = cpu.speedLimit ?? cpu.thermLogSpeedLimit else { return .secondary }
        if value >= 95 { return .green }
        if value >= 80 { return .orange }
        return .red
    }

    private var idleColor: Color {
        guard let idle = cpu.idlePercent else { return .primary }
        if idle >= 40 { return .green }
        if idle >= 15 { return .orange }
        return .red
    }
}

private struct MemoryCard: View {
    let memory: MemorySnapshot

    var body: some View {
        Card(title: "内存", systemImage: "memorychip") {
            LazyVGrid(columns: [
                GridItem(.flexible(), alignment: .topLeading),
                GridItem(.flexible(), alignment: .topLeading),
                GridItem(.flexible(), alignment: .topLeading),
                GridItem(.flexible(), alignment: .topLeading)
            ], alignment: .leading, spacing: 10) {
                MetricTile(
                    title: "内存总量",
                    value: Formatters.formatBytes(memory.totalBytes > 0 ? memory.totalBytes : nil),
                    detail: memory.pageSize > 0 ? "页大小 \(memory.pageSize) 字节" : ""
                )
                MetricTile(
                    title: "内存空闲率",
                    value: memory.pressurePercent.map { "\($0)%" } ?? "不可用",
                    detail: memory.pressurePercent == nil ? "memory_pressure 未提供" : "来自 memory_pressure",
                    tint: pressureColor
                )
                MetricTile(
                    title: "交换空间（Swap）",
                    value: Formatters.formatMB(memory.swapUsedMB),
                    detail: memory.swapTotalMB.map { "共 \(Formatters.formatMB($0)) · 可用 \(Formatters.formatMB(memory.swapFreeMB))" } ?? "vm.swapusage 不可用"
                )
                MetricTile(
                    title: "压缩器占用",
                    value: Formatters.formatBytes(memory.bytes(pages: memory.compressorPages)),
                    detail: "Pages occupied by compressor"
                )
            }

            if !memory.vmStatRaw.isEmpty {
                LazyVGrid(columns: [
                    GridItem(.flexible(), alignment: .topLeading),
                    GridItem(.flexible(), alignment: .topLeading),
                    GridItem(.flexible(), alignment: .topLeading)
                ], alignment: .leading, spacing: 6) {
                    InfoRow(label: "空闲页", value: Formatters.formatBytes(memory.bytes(pages: memory.freePages)))
                    InfoRow(label: "活跃页", value: Formatters.formatBytes(memory.bytes(pages: memory.activePages)))
                    InfoRow(label: "非活跃页", value: Formatters.formatBytes(memory.bytes(pages: memory.inactivePages)))
                    InfoRow(label: "可清除页", value: Formatters.formatBytes(memory.bytes(pages: memory.speculativePages)))
                    InfoRow(label: "联动页", value: Formatters.formatBytes(memory.bytes(pages: memory.wiredPages)))
                    InfoRow(label: "压缩器页", value: Formatters.formatBytes(memory.bytes(pages: memory.compressorPages)))
                }
            } else {
                Text("vm_stat 不可用。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !memory.pressureRaw.isEmpty {
                RawDisclosure(title: "原始 memory_pressure 输出", text: memory.pressureRaw)
            }
            if !memory.vmStatRaw.isEmpty || !memory.swapRaw.isEmpty {
                RawDisclosure(title: "原始 vm_stat / vm.swapusage 输出", text: [memory.swapRaw, memory.vmStatRaw].filter { !$0.isEmpty }.joined(separator: "\n---\n"))
            }
        }
    }

    private var pressureColor: Color {
        guard let percent = memory.pressurePercent else { return .secondary }
        if percent >= 40 { return .green }
        if percent >= 15 { return .orange }
        return .red
    }
}

private struct DiskCard: View {
    let disk: DiskSnapshot

    var body: some View {
        Card(title: "磁盘与文件系统", systemImage: "internaldrive") {
            LazyVGrid(columns: [
                GridItem(.flexible(), alignment: .topLeading),
                GridItem(.flexible(), alignment: .topLeading)
            ], alignment: .leading, spacing: 10) {
                MetricTile(title: "根卷 /", value: disk.rootUsage.isEmpty ? "不可用" : disk.rootUsage)
                MetricTile(title: "数据卷 /System/Volumes/Data", value: disk.dataUsage.isEmpty ? "不可用" : disk.dataUsage)
            }
            if !disk.diskInfo.isEmpty {
                Text("根磁盘信息")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(disk.diskInfo.split(separator: "\n").map(String.init), id: \.self) { line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            if disk.rootUsage.isEmpty && disk.dfRaw.isEmpty && disk.iostatRaw.isEmpty {
                Text("df / diskutil / iostat 均未返回数据（磁盘信息不可用）。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !disk.iostatRaw.isEmpty {
                RawDisclosure(title: "iostat 快照（2 次采样）", text: disk.iostatRaw)
            }
            if !disk.dfRaw.isEmpty {
                RawDisclosure(title: "原始 df -h 输出", text: disk.dfRaw)
            }
            if !disk.diskutilSummary.isEmpty {
                RawDisclosure(title: "diskutil list 输出", text: disk.diskutilSummary)
            }
            if !disk.mountSummary.isEmpty {
                RawDisclosure(title: "mount 输出（前 10 行）", text: disk.mountSummary)
            }
        }
    }
}

private struct DisplayCard: View {
    let display: DisplaySnapshot

    var body: some View {
        Card(title: "图形与显示", systemImage: "display") {
            LazyVGrid(columns: [
                GridItem(.flexible(), alignment: .topLeading),
                GridItem(.flexible(), alignment: .topLeading),
                GridItem(.flexible(), alignment: .topLeading)
            ], alignment: .leading, spacing: 10) {
                MetricTile(
                    title: "GPU",
                    value: display.gpuName.isEmpty ? (display.hardwareChip.isEmpty ? "不可用" : display.hardwareChip) : display.gpuName,
                    detail: display.hardwareModel
                )
                MetricTile(
                    title: "Metal 支持",
                    value: display.metalSupport.isEmpty ? "不可用" : display.metalSupport,
                    detail: "system_profiler SPDisplaysDataType",
                    tint: display.metalSupport.lowercased().contains("metal") ? .green : .secondary
                )
                MetricTile(
                    title: "分辨率 / 刷新率",
                    value: display.resolution.isEmpty ? "不可用" : display.resolution,
                    detail: display.uiResolution.isEmpty ? "" : "UI: \(display.uiResolution)"
                )
            }
            if display.raw.isEmpty {
                Text("system_profiler 未返回显示/硬件信息（当前系统可能未提供该工具）。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [
                    GridItem(.flexible(), alignment: .topLeading),
                    GridItem(.flexible(), alignment: .topLeading),
                    GridItem(.flexible(), alignment: .topLeading)
                ], alignment: .leading, spacing: 6) {
                    InfoRow(label: "机型", value: display.hardwareModel.isEmpty ? "—" : display.hardwareModel)
                    InfoRow(label: "芯片", value: display.hardwareChip.isEmpty ? "—" : display.hardwareChip)
                    InfoRow(label: "内存", value: display.hardwareMemory.isEmpty ? "—" : display.hardwareMemory)
                }
                RawDisclosure(title: "原始 system_profiler 输出（显示 + 硬件）", text: display.raw)
            }
        }
    }
}

private struct ThermalCard: View {
    let thermal: ThermalSnapshot
    let cpu: CPUSnapshot

    var body: some View {
        Card(title: "发热与电源", systemImage: "thermometer.medium") {
            LazyVGrid(columns: [
                GridItem(.flexible(), alignment: .topLeading),
                GridItem(.flexible(), alignment: .topLeading)
            ], alignment: .leading, spacing: 10) {
                MetricTile(
                    title: "CPU 降频限制",
                    value: (cpu.speedLimit ?? cpu.thermLogSpeedLimit).map { "\($0)%" } ?? "不可用",
                    detail: cpu.speedLimit == nil && cpu.thermLogSpeedLimit == nil ? "当前系统没有 pmset 热管理数据（移植系统可能无风扇/温控模型）" : "CPU_Speed_Limit"
                )
                MetricTile(
                    title: "电池 / 供电",
                    value: thermal.batterySummary.isEmpty ? "不可用" : thermal.batterySummary,
                    detail: thermal.batterySummary.isEmpty ? "pmset -g batt 未提供" : ""
                )
            }
            if thermal.batteryRaw.isEmpty && cpu.thermRaw.isEmpty && thermal.assertionsRaw.isEmpty {
                Text("pmset 相关命令未返回数据（电源/热管理信息不可用）。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !cpu.thermRaw.isEmpty || !cpu.thermLogRaw.isEmpty {
                RawDisclosure(title: "pmset -g therm / thermlog", text: [cpu.thermRaw, cpu.thermLogRaw].filter { !$0.isEmpty }.joined(separator: "\n---\n"))
            }
            if !thermal.batteryRaw.isEmpty {
                RawDisclosure(title: "pmset -g batt", text: thermal.batteryRaw)
            }
            if !thermal.assertionsRaw.isEmpty {
                RawDisclosure(title: "pmset -g assertions（前 25 行）", text: thermal.assertionsRaw)
            }
            Text("普通用户模式下不运行 powermetrics（需要 sudo）；风扇转速/更多温度传感器若系统未提供，将显示为不可用。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct NetworkCard: View {
    let network: NetworkSnapshot

    var body: some View {
        Card(title: "网络", systemImage: "wifi") {
            InfoRow(label: "默认路由", value: network.defaultRoute.isEmpty ? "不可用" : network.defaultRoute)
            if network.interfaces.isEmpty {
                Text("ifconfig 未返回接口信息。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                RawDisclosure(title: "接口与 IPv4 地址（ifconfig 摘要）", text: network.interfaces.joined(separator: "\n"))
            }
        }
    }
}
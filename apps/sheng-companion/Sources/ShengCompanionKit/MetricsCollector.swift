import Foundation

/// 只读性能采集器：所有命令都是只读系统命令，缺失或失败时在 commandErrors 中记录并继续。
struct MetricsCollector: @unchecked Sendable {
    private let executor: CommandExecuting

    init(executor: CommandExecuting = LocalExecutor()) {
        self.executor = executor
    }

    func collect(includeStatic: Bool, previous: DeviceSnapshot? = nil) async -> DeviceSnapshot {
        var errors: [String] = []
        var snapshot = previous ?? DeviceSnapshot(
            timestamp: Date(),
            device: DeviceInfo(),
            cpu: CPUSnapshot(),
            memory: MemorySnapshot(),
            disk: DiskSnapshot(),
            display: DisplaySnapshot(),
            thermal: ThermalSnapshot(),
            network: NetworkSnapshot(),
            commandErrors: []
        )
        let needsStatic = includeStatic || previous == nil

        func runSection(_ name: String, _ command: String, timeout: TimeInterval = 20) async -> String {
            do {
                let result = try await executor.run(command, timeout: timeout)
                let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                if result.exitCode != 0 && result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    errors.append("\(name)：\(stderr.isEmpty ? "退出码 \(result.exitCode)" : stderr)")
                }
                return result.stdout
            } catch {
                errors.append("\(name)：\(error.localizedDescription)")
                return ""
            }
        }

        var identityText = ""
        if needsStatic {
            let identityCommand = "echo '===HOST==='; hostname 2>/dev/null; " +
                "echo '===SWVERS==='; sw_vers 2>/dev/null; " +
                "echo '===UNAME==='; uname -a 2>/dev/null; " +
                "echo '===SYSCTL==='; sysctl hw.model hw.machine hw.ncpu hw.physicalcpu hw.logicalcpu hw.memsize machdep.cpu.brand_string kern.boottime vm.pagesize kern.maxvnodes 2>/dev/null"
            identityText = await runSection("系统信息", identityCommand, timeout: 15)
        }

        let cpuCommand = "echo '===CPUFREQ==='; sysctl -a 2>/dev/null | grep -iE 'cpufreq|hw.cpufrequency|hw.perflevel|hw.tbfrequency|thermal|unixnu_cpufreq' | head -n 40; " +
            "echo '===TOP==='; top -l 1 -n 8 -o cpu 2>/dev/null | head -n 70"
        let cpuText = await runSection("CPU", cpuCommand, timeout: 20)

        let memoryCommand = "echo '===SWAP==='; sysctl -n vm.swapusage 2>/dev/null; " +
            "echo '===VM==='; vm_stat 2>/dev/null; " +
            "echo '===PRESSURE==='; memory_pressure 2>/dev/null | tail -n 12; " +
            "echo '===VMSYS==='; sysctl -n vm.pagesize vm.compressor_mode vm.compressor_is_active 2>/dev/null"
        let memoryText = await runSection("内存", memoryCommand, timeout: 20)

        let diskCommand = "echo '===DF==='; df -h 2>/dev/null; " +
            "echo '===MOUNT==='; mount 2>/dev/null; " +
            "echo '===DISKUTIL==='; diskutil list 2>/dev/null; " +
            "echo '===INFO==='; diskutil info / 2>/dev/null | grep -E 'File System Personality|Solid State|Device Node|Volume Name|Total Size|Free Space|Protocol|Disk / Partition UUID'; " +
            "echo '===IOSTAT==='; iostat -d -w 1 -c 2 2>/dev/null"
        let diskText = await runSection("磁盘", diskCommand, timeout: 25)

        let thermalCommand = "echo '===THERM==='; pmset -g therm 2>/dev/null; " +
            "echo '===THERMLOG==='; pmset -g thermlog 2>/dev/null | tail -n 15; " +
            "echo '===BATT==='; pmset -g batt 2>/dev/null; " +
            "echo '===ASSERT==='; pmset -g assertions 2>/dev/null | head -n 25"
        let thermalText = await runSection("电源与热管理", thermalCommand, timeout: 20)

        let networkCommand = "echo '===IF==='; ifconfig 2>/dev/null | grep -E '^[a-z0-9]+:|inet ' | head -n 30; " +
            "echo '===ROUTE==='; route -n get default 2>/dev/null | head -n 12"
        let networkText = await runSection("网络", networkCommand, timeout: 15)

        var displayText = ""
        if needsStatic {
            displayText = await runSection("图形", "system_profiler SPDisplaysDataType SPHardwareDataType 2>/dev/null | head -n 160", timeout: 30)
        }

        if needsStatic, !identityText.isEmpty {
            let sections = MetricsParsers.splitSections(identityText)
            var info = DeviceInfo()
            info.hostName = (sections["HOST"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let sw = MetricsParsers.parseKV(sections["SWVERS"] ?? "")
            info.osName = sw["ProductName"] ?? ""
            info.osVersion = sw["ProductVersion"] ?? ""
            info.osBuild = sw["BuildVersion"] ?? ""
            info.kernel = (sections["UNAME"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let sysctl = MetricsParsers.parseKV(sections["SYSCTL"] ?? "")
            info.model = sysctl["hw.model"] ?? ""
            info.machine = sysctl["hw.machine"] ?? ""
            info.chip = sysctl["machdep.cpu.brand_string"] ?? ""
            info.cpuCores = sysctl["hw.ncpu"] ?? ""
            info.physicalCores = sysctl["hw.physicalcpu"] ?? ""
            info.logicalCores = sysctl["hw.logicalcpu"] ?? ""
            info.memoryBytes = MetricsParsers.parseUInt64(sysctl["hw.memsize"]) ?? 0
            info.pageSize = MetricsParsers.parseUInt64(sysctl["vm.pagesize"]) ?? 0
            info.bootTime = MetricsParsers.parseBootTime(sysctl["kern.boottime"] ?? "")
            if let bootTime = info.bootTime {
                info.uptime = Formatters.formatUptime(Date().timeIntervalSince(bootTime))
            }

            if displayText.isEmpty == false {
                let displays = MetricsParsers.parseDisplays(displayText)
                var display = DisplaySnapshot()
                display.gpuName = displays.gpuName
                display.metalSupport = displays.metalSupport
                display.resolution = displays.resolution
                display.uiResolution = displays.uiResolution
                display.hardwareModel = displays.hardwareModel
                display.hardwareChip = displays.hardwareChip
                display.hardwareMemory = displays.hardwareMemory
                display.raw = displayText
                snapshot.display = display
                info.macModel = displays.hardwareModel
                info.macChip = displays.hardwareChip
            }
            snapshot.device = info
        }

        // CPU
        var cpu = snapshot.cpu
        let cpuSections = MetricsParsers.splitSections(cpuText)
        let freqLines = (cpuSections["CPUFREQ"] ?? "")
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        cpu.frequencyLines = Array(freqLines.prefix(14))
        let topParsed = MetricsParsers.parseTop(cpuSections["TOP"] ?? "")
        cpu.loadAverage = topParsed.loadAverage
        cpu.load1 = topParsed.load1
        cpu.userPercent = topParsed.user
        cpu.sysPercent = topParsed.sys
        cpu.idlePercent = topParsed.idle
        cpu.topProcesses = topParsed.processes
        snapshot.cpu = cpu

        // Memory
        var memory = snapshot.memory
        memory.pageSize = snapshot.device.pageSize > 0 ? snapshot.device.pageSize : (memory.pageSize > 0 ? memory.pageSize : 16384)
        memory.totalBytes = snapshot.device.memoryBytes
        let memorySections = MetricsParsers.splitSections(memoryText)
        memory.swapRaw = (memorySections["SWAP"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let swap = MetricsParsers.parseSwap(memorySections["SWAP"] ?? "")
        memory.swapTotalMB = swap.total
        memory.swapUsedMB = swap.used
        memory.swapFreeMB = swap.free
        memory.vmStatRaw = (memorySections["VM"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let vm = MetricsParsers.parseVMStat(memorySections["VM"] ?? "")
        memory.freePages = vm["Pages free"]
        memory.activePages = vm["Pages active"]
        memory.inactivePages = vm["Pages inactive"]
        memory.speculativePages = vm["Pages speculative"]
        memory.wiredPages = vm["Pages wired down"]
        memory.compressorPages = vm["Pages occupied by compressor"] ?? vm["Pages stored in compressor"]
        memory.pressureRaw = (memorySections["PRESSURE"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        memory.pressurePercent = MetricsParsers.parseMemoryPressure(memory.pressureRaw)
        snapshot.memory = memory

        // Disk
        var disk = DiskSnapshot()
        let diskSections = MetricsParsers.splitSections(diskText)
        disk.dfRaw = (diskSections["DF"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let df = MetricsParsers.parseDF(diskSections["DF"] ?? "")
        disk.rootUsage = df.root
        disk.dataUsage = df.data
        let mountLines = (diskSections["MOUNT"] ?? "").split(separator: "\n").prefix(10).map(String.init)
        disk.mountSummary = mountLines.joined(separator: "\n")
        let diskutilLines = (diskSections["DISKUTIL"] ?? "").split(separator: "\n").prefix(30).map(String.init)
        disk.diskutilSummary = diskutilLines.joined(separator: "\n")
        disk.diskInfo = (diskSections["INFO"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        disk.iostatRaw = (diskSections["IOSTAT"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        snapshot.disk = disk

        // Thermal / power
        var thermal = ThermalSnapshot()
        let thermalSections = MetricsParsers.splitSections(thermalText)
        let thermRaw = (thermalSections["THERM"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let thermLogRaw = (thermalSections["THERMLOG"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        thermal.batteryRaw = (thermalSections["BATT"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        thermal.batterySummary = MetricsParsers.parseBatterySummary(thermal.batteryRaw)
        thermal.assertionsRaw = (thermalSections["ASSERT"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        snapshot.thermal = thermal
        cpu.thermRaw = thermRaw
        cpu.thermLogRaw = thermLogRaw
        cpu.speedLimit = MetricsParsers.parseSpeedLimit(thermRaw)
        cpu.thermLogSpeedLimit = MetricsParsers.parseSpeedLimit(thermLogRaw)
        snapshot.cpu = cpu

        // Network
        var network = NetworkSnapshot()
        let networkSections = MetricsParsers.splitSections(networkText)
        network.interfaces = (networkSections["IF"] ?? "")
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        network.defaultRoute = MetricsParsers.parseDefaultRoute(networkSections["ROUTE"] ?? "")
        snapshot.network = network

        snapshot.commandErrors = Array(Set(errors)).sorted()
        snapshot.timestamp = Date()
        return snapshot
    }
}
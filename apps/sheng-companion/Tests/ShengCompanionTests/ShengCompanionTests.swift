import XCTest
@testable import ShengCompanionKit

final class ShengCompanionTests: XCTestCase {
    func testVMStatAndSwapParsing() {
        let vm = """
        Mach Virtual Memory Statistics: (page size of 16384 bytes)
        Pages free:                               12345.
        Pages active:                            234567.
        Pages inactive:                          111111.
        Pages speculative:                         2222.
        Pages wired down:                         44444.
        Pages occupied by compressor:              3333.
        """
        let parsed = MetricsParsers.parseVMStat(vm)
        XCTAssertEqual(parsed["Pages free"], 12345)
        XCTAssertEqual(parsed["Pages occupied by compressor"], 3333)

        let swap = MetricsParsers.parseSwap("vm.swapusage: total = 2048.00M used = 512.50M free = 1535.50M (encrypted)")
        XCTAssertEqual(swap.total ?? 0, 2048.0, accuracy: 0.01)
        XCTAssertEqual(swap.used ?? 0, 512.5, accuracy: 0.01)
        XCTAssertEqual(swap.free ?? 0, 1535.5, accuracy: 0.01)
    }

    func testTopParsing() {
        let top = """
        Processes: 500 total, 2 running, 498 sleeping, 2000 threads
        Load Avg: 1.82, 1.45, 1.20
        CPU usage: 12.50% user, 6.25% sys, 81.25% idle
        PhysMem: 3G used (500M wired), 2G unused.
        PID COMMAND %CPU TIME #TH #WQ #PORTS MEM RES PRT NICE PGRP PPID STATE UID
        123 WindowServer 24.5 01:23.45 5 2 300 100M 80M 170 0 123 1 running 0
        456 kernel_task 8.0 00:30.10 100 0 500 200M 100M 0 0 456 0 running 0
        """
        let result = MetricsParsers.parseTop(top)
        XCTAssertEqual(result.load1 ?? 0, 1.82, accuracy: 0.001)
        XCTAssertEqual(result.user ?? 0, 12.5, accuracy: 0.001)
        XCTAssertEqual(result.sys ?? 0, 6.25, accuracy: 0.001)
        XCTAssertEqual(result.idle ?? 0, 81.25, accuracy: 0.001)
        XCTAssertEqual(result.processes.count, 2)
        XCTAssertEqual(result.processes.first?.name, "WindowServer")
        XCTAssertEqual(result.processes.first?.cpuPercent ?? 0, 24.5, accuracy: 0.001)
    }

    func testThermMemoryPressureBootTimeAndDF() {
        XCTAssertEqual(MetricsParsers.parseSpeedLimit("CPU_Speed_Limit = 92"), 92)
        XCTAssertEqual(MetricsParsers.parseSpeedLimit("old = 100\nCPU_Speed_Limit = 75"), 75)
        XCTAssertEqual(MetricsParsers.parseMemoryPressure("System-wide memory free percentage: 64%"), 64)
        let boot = MetricsParsers.parseBootTime("{ sec = 1766500000, usec = 123456 }")
        XCTAssertEqual(boot?.timeIntervalSince1970 ?? 0, 1766500000, accuracy: 0.001)

        let df = """
        Filesystem      Size   Used  Avail Capacity iused ifree %iused Mounted on
        /dev/disk3s1s1  494Gi  180Gi  314Gi    37%  400000 4.0M    9%   /
        /dev/disk3s5    494Gi  120Gi  314Gi    28%  500000 4.0M   11%   /System/Volumes/Data
        """
        let usage = MetricsParsers.parseDF(df)
        XCTAssertTrue(usage.root.contains("180Gi"))
        XCTAssertTrue(usage.root.contains("37%"))
        XCTAssertTrue(usage.data.contains("120Gi"))
    }

    func testDisplayParsing() {
        let text = """
        Graphics/Displays:
            Chipset Model: Adreno (TM) 740
              Metal Support: Metal 3
              Resolution: 3048 x 2032
              UI Looks like: 1524 x 1016
        Hardware:
          Model Name: Sheng Pad
          Chip: Qualcomm SM8550
          Memory: 8 GB
        """
        let parsed = MetricsParsers.parseDisplays(text)
        XCTAssertEqual(parsed.gpuName, "Adreno (TM) 740")
        XCTAssertEqual(parsed.metalSupport, "Metal 3")
        XCTAssertEqual(parsed.resolution, "3048 x 2032")
        XCTAssertEqual(parsed.uiResolution, "1524 x 1016")
        XCTAssertEqual(parsed.hardwareModel, "Sheng Pad")
        XCTAssertEqual(parsed.hardwareChip, "Qualcomm SM8550")
        XCTAssertEqual(parsed.hardwareMemory, "8 GB")
    }

    func testBootArgsMerge() throws {
        let draft = try BootArgsEditor.merge(
            base: "gpu-preempt=1 keep=1",
            overrides: ["gpu-preempt": "2", "gpu-dcvs-span": "4"]
        )
        XCTAssertEqual(draft.text, "keep=1 gpu-dcvs-span=4 gpu-preempt=2")
        XCTAssertFalse(draft.isPartial)
        XCTAssertEqual(draft.overrideKeys, ["gpu-dcvs-span", "gpu-preempt"])
        XCTAssertEqual(draft.byteCount, draft.text.utf8.count)
    }

    func testBootArgsPartialAndTooLong() throws {
        let partial = try BootArgsEditor.merge(base: nil, overrides: ["gpu-preempt": "2"])
        XCTAssertEqual(partial.text, "gpu-preempt=2")
        XCTAssertTrue(partial.isPartial)

        let base = "x=" + String(repeating: "1", count: 990)
        XCTAssertThrowsError(try BootArgsEditor.merge(base: base, overrides: ["gpu-preempt": "1"])) { error in
            guard case BootArgsEditorError.tooLong = error else {
                XCTFail("应返回 tooLong，实际：\(error)")
                return
            }
        }
    }

    func testBootArgsValidation() {
        XCTAssertThrowsError(try BootArgsEditor.merge(base: nil, overrides: ["bad key": "1"]))
        XCTAssertThrowsError(try BootArgsEditor.merge(base: nil, overrides: ["gpu-preempt": "2;rm"]))
    }

    func testGraphicsCatalogKeys() {
        let required = [
            "gpu-power", "gpu-metal", "gpu-owned-coherent", "gpu-bundle-system",
            "gpu-pool", "gpu-dcvs-span", "gpu-dcvs-display-top", "gpu-preempt",
            "gpu-preempt-min-slice-us", "gpu-fence-wake", "vsync", "vsync-fixed",
            "dp", "dpu-scanout", "dpu-ubwc", "dpu-vblank", "fb-half", "fb-gpu",
            "fb-bgra", "ca-fb-8bit", "ca-triple-buffer", "backlight",
            "sheng-video", "vt-paravirt", "log-video"
        ]
        for key in required {
            XCTAssertNotNil(GraphicsCatalog.parameter(for: key), "缺少参数：\(key)")
        }
        XCTAssertEqual(GraphicsCatalog.bootArgumentKeys.count, GraphicsCatalog.bootParameters.count)
        XCTAssertEqual(GraphicsCatalog.environmentParameters.count, 5)
        XCTAssertTrue(GraphicsCatalog.readOnlyFacts.contains { $0.id == "encoder" })
        XCTAssertTrue(GraphicsCatalog.readOnlyFacts.contains { $0.id == "write" })
    }

    func testParameterValidation() {
        let preempt = GraphicsCatalog.parameter(for: "gpu-preempt")!
        XCTAssertNil(preempt.validationMessage(for: "2"))
        XCTAssertNotNil(preempt.validationMessage(for: "9"))
        let slice = GraphicsCatalog.parameter(for: "gpu-preempt-min-slice-us")!
        XCTAssertNil(slice.validationMessage(for: "1200"))
        XCTAssertNotNil(slice.validationMessage(for: "5000"))
        XCTAssertNotNil(slice.validationMessage(for: "abc"))
    }

    func testSharedPathSafety() {
        XCTAssertEqual(SharedPath.normalize("a//b/./c"), "a/b/c")
        XCTAssertNil(SharedPath.normalize("../etc/passwd"))
        XCTAssertNil(SharedPath.normalize("a/../../b"))
        XCTAssertNil(SharedPath.normalize("a\\b"))
        XCTAssertTrue(SharedPath.isSafeFileName("测试 文件.zip"))
        XCTAssertFalse(SharedPath.isSafeFileName("../x"))
        XCTAssertFalse(SharedPath.isSafeFileName("a/b"))
        XCTAssertEqual(SharedPath.join("sub/dir", "a.txt"), "sub/dir/a.txt")
        XCTAssertEqual(SharedPath.join("", "a.txt"), "a.txt")
        XCTAssertEqual(SharedPath.parent(of: "a/b/c"), "a/b")
        XCTAssertEqual(SharedPath.parent(of: "a"), "")
    }

    func testHTTPRequestParsing() {
        let raw = "GET /api/files?path=sub%2Fdir&k=abc HTTP/1.1\r\nHost: 192.168.1.5:8787\r\nContent-Length: 5\r\n"
        let req = HTTPRequest.parse(Data(raw.utf8))
        XCTAssertEqual(req?.method, "GET")
        XCTAssertEqual(req?.path, "/api/files")
        XCTAssertEqual(req?.query["path"], "sub/dir")
        XCTAssertEqual(req?.query["k"], "abc")
        XCTAssertEqual(req?.headers["content-length"], "5")
        XCTAssertEqual(req?.token, "abc")

        let upload = HTTPRequest.parse(Data("PUT /api/upload?path=&name=hello.txt HTTP/1.1\r\nContent-Length: 3\r\n".utf8))
        XCTAssertEqual(upload?.method, "PUT")
        XCTAssertEqual(upload?.path, "/api/upload")
        XCTAssertEqual(upload?.query["name"], "hello.txt")
    }
}
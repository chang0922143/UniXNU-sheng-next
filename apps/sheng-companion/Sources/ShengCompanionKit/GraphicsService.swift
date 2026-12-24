import Foundation

struct DiagnosticItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let value: String
    let source: String
}

struct GraphicsInspection: Sendable {
    var bootArgs: String?
    var bootArgsSource: String = "未读取"
    var diagnostics: [DiagnosticItem] = []
    var notes: [String] = []
    var timestamp: Date = Date()
}

/// 只读检查本机当前启动参数与 unixnu 图形诊断 sysctl；任何命令不可用都优雅降级为空。
enum GraphicsService {
    static func inspect(executor: CommandExecuting = LocalExecutor()) async -> GraphicsInspection {
        let command = "echo '===BOOTARGS==='; sysctl -n kern.bootargs 2>/dev/null; echo; " +
            "echo '===NVRAM==='; nvram boot-args 2>/dev/null; echo; " +
            "echo '===DISPDIAG==='; sysctl -n kern.unixnu_disp_diag 2>/dev/null | head -c 4096; echo; " +
            "echo '===DPSTATUS==='; sysctl -n kern.unixnu_dp_status 2>/dev/null | head -c 2048; echo; " +
            "echo '===UBWC==='; sysctl -n hw.unixnu_dpu_ubwc_scanout 2>/dev/null; echo; " +
            "echo '===CPUFREQ==='; sysctl -n kern.unixnu_cpufreq 2>/dev/null | head -c 2048; echo"

        var inspection = GraphicsInspection()
        do {
            let result = try await executor.run(command, timeout: 15)
            let sections = MetricsParsers.splitSections(result.stdout)

            let kernBoot = (sections["BOOTARGS"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let nvramRaw = (sections["NVRAM"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let nvramValue = normalizeNVRAM(nvramRaw)

            if !kernBoot.isEmpty {
                inspection.bootArgs = kernBoot
                inspection.bootArgsSource = "sysctl kern.bootargs"
                if !nvramValue.isEmpty, nvramValue != kernBoot {
                    inspection.notes.append("nvram boot-args 与 kern.bootargs 不一致；界面显示 kern.bootargs，实际应由本次启动镜像传入的参数为准。")
                }
            } else if !nvramValue.isEmpty {
                inspection.bootArgs = nvramValue
                inspection.bootArgsSource = "nvram boot-args"
            } else {
                inspection.bootArgs = nil
                inspection.bootArgsSource = "未能读取"
                inspection.notes.append("未能读取当前启动参数（kern.bootargs 未暴露，nvram 中也没有 boot-args）；仍可编辑参数，生成结果将是仅包含改动项的追加片段。")
            }

            let candidates: [(String, String, String, String)] = [
                ("dispdiag", "显示诊断（kern.unixnu_disp_diag）", sections["DISPDIAG"] ?? "", "sysctl kern.unixnu_disp_diag"),
                ("dpstatus", "USB-C DP 状态（kern.unixnu_dp_status）", sections["DPSTATUS"] ?? "", "sysctl kern.unixnu_dp_status"),
                ("ubwc", "DPU UBWC 扫描（hw.unixnu_dpu_ubwc_scanout）", sections["UBWC"] ?? "", "sysctl hw.unixnu_dpu_ubwc_scanout"),
                ("cpufreq", "调频/热管理（kern.unixnu_cpufreq）", sections["CPUFREQ"] ?? "", "sysctl kern.unixnu_cpufreq")
            ]
            for (id, title, raw, source) in candidates {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    inspection.diagnostics.append(DiagnosticItem(id: id, title: title, value: value, source: source))
                }
            }
            if inspection.diagnostics.isEmpty {
                inspection.notes.append("当前系统没有导出 unixnu 图形诊断 sysctl（或该版本未启用）；这部分只读诊断将保持为空。")
            }
            if result.exitCode != 0 && inspection.bootArgs == nil && inspection.diagnostics.isEmpty {
                let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                if !stderr.isEmpty {
                    inspection.notes.append("读取命令退出码 \(result.exitCode)：\(stderr)")
                }
            }
        } catch {
            inspection.notes.append("读取启动参数/诊断失败：\(error.localizedDescription)")
        }
        inspection.timestamp = Date()
        return inspection
    }

    private static func normalizeNVRAM(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = value.range(of: "boot-args\t") {
            value = String(value[range.upperBound...])
        } else if let range = value.range(of: "boot-args ") {
            value = String(value[range.upperBound...])
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
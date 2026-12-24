import Foundation

enum GraphicsCategory: String, CaseIterable, Identifiable, Sendable {
    case gpu = "GPU"
    case display = "显示"
    case video = "视频"

    var id: String { rawValue }
}

enum ParameterSafety: String, Sendable {
    case candidate = "可调候选"
    case caution = "谨慎"
    case dangerous = "高风险 / 勿动"
}

/// 图形/显示/视频相关的内核启动参数（boot-args / kernel_args）。
/// 名称、默认值与说明均来自仓库源码与文档；本应用只读取当前值，并把用户改动生成为本地草稿。
struct GraphicsParameter: Identifiable, Hashable, Sendable {
    let argumentKey: String
    let title: String
    let category: GraphicsCategory
    let options: [String]?
    let integerRange: ClosedRange<Int>?
    let placeholder: String
    let referenceDefault: String
    let profileValue: String
    let summary: String
    let applyNote: String
    let source: String
    let safety: ParameterSafety

    var id: String { argumentKey }

    init(
        argumentKey: String,
        title: String,
        category: GraphicsCategory,
        options: [String]? = nil,
        integerRange: ClosedRange<Int>? = nil,
        placeholder: String = "",
        referenceDefault: String,
        profileValue: String,
        summary: String,
        applyNote: String,
        source: String,
        safety: ParameterSafety
    ) {
        self.argumentKey = argumentKey
        self.title = title
        self.category = category
        self.options = options
        self.integerRange = integerRange
        self.placeholder = placeholder
        self.referenceDefault = referenceDefault
        self.profileValue = profileValue
        self.summary = summary
        self.applyNote = applyNote
        self.source = source
        self.safety = safety
    }

    func validationMessage(for raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return nil }
        if let options {
            return options.contains(value) ? nil : "可选值：\(options.joined(separator: " / "))"
        }
        if let integerRange {
            guard let number = Int(value), integerRange.contains(number) else {
                return "请输入 \(integerRange.lowerBound)–\(integerRange.upperBound) 的整数"
            }
            return nil
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.,-")
        if value.unicodeScalars.contains(where: { !allowed.contains($0) }) {
            return "只能包含字母、数字、下划线、点、逗号和连字符"
        }
        return nil
    }
}

struct EnvironmentParameter: Identifiable, Hashable, Sendable {
    let environmentKey: String
    let defaultValue: String
    let summary: String
    let source: String

    var id: String { environmentKey }
}

struct ReadOnlyFact: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let value: String
    let detail: String
    let source: String
}

enum GraphicsCatalog {
    static let bootParameters: [GraphicsParameter] = [
        // MARK: GPU 调度 / 电源 / 内存
        GraphicsParameter(
            argumentKey: "gpu-power",
            title: "GPU 电源序列",
            category: .gpu,
            options: ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"],
            referenceDefault: "0（驱动自动）",
            profileValue: "9（board.toml macOS 27.3）",
            summary: "选择 GPU 供电/上电序列。macOS 27.3 配置显式使用 9；错误取值可能导致 GPU 无法上电。",
            applyNote: "重启后生效；不要随意降低——属于高风险参数。",
            source: "UniXNU-sheng-next/board.toml macOS 27.3 kernel_args；package/GpuPowerProbe.cpp",
            safety: .dangerous
        ),
        GraphicsParameter(
            argumentKey: "gpu-metal",
            title: "Metal 驱动路径",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "1",
            summary: "启用 NativeMetal 路径。关闭会失去 GPU 加速，WindowServer 基本不可用。",
            applyNote: "重启后生效；该参数属于基础开关，不建议改动。",
            source: "UniXNU-sheng-next/board.toml macOS 27.3 kernel_args；package/GpuPowerProbe.cpp",
            safety: .dangerous
        ),
        GraphicsParameter(
            argumentKey: "gpu-addon",
            title: "GPU addon 挂载",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "1",
            summary: "挂载 GPU 驱动/taskgated addon。关闭后 Metal 驱动不会被加载。",
            applyNote: "重启后生效；基础开关，不建议改动。",
            source: "UniXNU-sheng-next/board.toml macOS 27.3 kernel_args；package/GpuPowerProbe.cpp",
            safety: .dangerous
        ),
        GraphicsParameter(
            argumentKey: "gpu-owned-coherent",
            title: "GPU 自有缓冲区一致性映射",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "0（驱动默认）",
            profileValue: "1（BootWatchdogPolicy 内置）",
            summary: "让 GPU 自有缓冲区走 IO 一致性映射；源码注释说明关闭后 Metal 插件会没有可用设备，WindowServer 会 abort。",
            applyNote: "重启后生效；不要关闭。",
            source: "package/BootWatchdogPolicy.c（内置 macOS kernel args）；package/GpuPowerProbe.cpp",
            safety: .dangerous
        ),
        GraphicsParameter(
            argumentKey: "gpu-bundle-system",
            title: "Metal 插件仅系统目录",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "1（BootWatchdogPolicy 内置）",
            profileValue: "存在冲突：内置为 1；porting.toml 记录 run64 设 1 时 WindowServer 无 Metal，标注 stays off",
            summary: "限制 Metal 插件只从系统扩展目录的 union 挂载加载。仓库记录存在已知启动失败风险，当前状态未完全统一。",
            applyNote: "重启后生效；高风险，保持现状，等待仓库自身澄清后再动。",
            source: "package/BootWatchdogPolicy.c；porting.toml（GPU Metal plugin findings）",
            safety: .dangerous
        ),
        GraphicsParameter(
            argumentKey: "gpu-dcvs",
            title: "GPU 动态调频 (DCVS)",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "1",
            summary: "启用 GPU 负载跟踪与动态调频；关闭会退回固定/简化频点策略，功耗与帧率表现都会改变。",
            applyNote: "重启后生效；优先通过下面的 dcvs 细项调整，而不是整个关闭。",
            source: "UniXNU-sheng-next/board.toml macOS 27.3 kernel_args；package/GpuPowerProbe.cpp",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "gpu-dcvs-span",
            title: "DCVS 统计窗口数",
            category: .gpu,
            options: ["1", "2", "3", "4", "5", "6", "7", "8"],
            referenceDefault: "3",
            profileValue: "默认 3（board.toml 未显式覆盖）",
            summary: "GPU 忙度取最近多少个 16ms 窗口汇总。更小＝升档更快但抖动更大；更大＝更平滑但升档滞后。",
            applyNote: "重启后生效；游戏/视频帧率抖动时可做 1/2/3/4 的真机 A/B 对照。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md；package/GpuPowerProbe.cpp",
            safety: .candidate
        ),
        GraphicsParameter(
            argumentKey: "gpu-dcvs-min",
            title: "GPU 最低 OPP 档位",
            category: .gpu,
            options: ["1", "2", "3", "4", "5", "6", "7", "8"],
            referenceDefault: "3（348 MHz）",
            profileValue: "默认 3",
            summary: "空闲时 GPU 允许降到的最低频率档位（仍受温控上限约束）。提高可减少降频后的卡顿，但会更耗电发热。",
            applyNote: "重启后生效；与热管理/续航一起评估。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md；package/GpuPowerProbe.cpp",
            safety: .candidate
        ),
        GraphicsParameter(
            argumentKey: "gpu-dcvs-active-min",
            title: "GPU 活跃期最低档位",
            category: .gpu,
            options: ["1", "2", "3", "4", "5", "6", "7", "8"],
            referenceDefault: "3（348 MHz）",
            profileValue: "默认 3",
            summary: "有持续负载期间的最低档位（取 max(最低档位, 本值)）。提高可改善桌面/视频交互时的最低频率。",
            applyNote: "重启后生效；提高会增加功耗，建议先看体检报告中的 GPU 忙时频率与温度。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md；package/GpuPowerProbe.cpp",
            safety: .candidate
        ),
        GraphicsParameter(
            argumentKey: "gpu-dcvs-display-top",
            title: "显示活动时请求最高档",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "0",
            profileValue: "默认 0",
            summary: "GPU 忙度 ≥3% 且 250ms 内有显示活动时直接请求最高档（680 MHz）。可试验桌面滑动流畅度，但增加耗电发热。",
            applyNote: "重启后生效；先确认卡顿时 GPU 是否在低频。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md；package/GpuPowerProbe.cpp",
            safety: .candidate
        ),
        GraphicsParameter(
            argumentKey: "gpu-dcvs-thermal",
            title: "GPU 渐进温控上限",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "1",
            summary: "按 88/92/96 °C 把 GPU 上限压到 7/6/4 档。设为 0 会绕过这层温控保护，可能导致过热、降频甚至硬件损伤。",
            applyNote: "重启后生效；不建议关闭，仅作为散热故障诊断对比。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md；package/GpuPowerProbe.cpp",
            safety: .dangerous
        ),
        GraphicsParameter(
            argumentKey: "gpu-preempt",
            title: "GPU 抢占分环模式",
            category: .gpu,
            options: ["0", "1", "2"],
            referenceDefault: "0（驱动默认）",
            profileValue: "0（board.toml 未显式设置）",
            summary: "0 仅 ring 0；1 后台任务进 ring 1；2 普通及更低优先级进 ring 1。用于改善帧节奏/抢占，ipados27-gpu.md 仍标 Pending。",
            applyNote: "重启后生效；建议真机按 0 → 1 → 2 A/B，并观察帧间隔与 ring switch 超时日志。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md；package/GpuPowerProbe.cpp；reports/ipados27-gpu.md",
            safety: .candidate
        ),
        GraphicsParameter(
            argumentKey: "gpu-preempt-min-slice-us",
            title: "抢占最小时间片（微秒）",
            category: .gpu,
            integerRange: 0...4000,
            placeholder: "参考默认 1200",
            referenceDefault: "1200",
            profileValue: "默认 1200",
            summary: "ring 0 无排队时，ring 1 允许执行的最小时间片（微秒）；0 表示 ring 0 可立即抢占。",
            applyNote: "重启后生效；调整会影响后台 GPU 任务与桌面渲染的延迟分配。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md；package/GpuPowerProbe.cpp",
            safety: .candidate
        ),
        GraphicsParameter(
            argumentKey: "gpu-fence-wake",
            title: "GPU 完成中断唤醒 fence",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "默认 1",
            summary: "1＝由 GPU 完成中断唤醒 fence 等待者；0＝保留定时轮询。关闭通常增加延迟和 CPU 开销，仅作回退/诊断。",
            applyNote: "重启后生效；建议保持 1。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md；package/GpuPowerProbe.cpp",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "gpu-pool",
            title: "GPU 内核内存池复用",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "1（驱动默认）",
            profileValue: "0（BootWatchdogPolicy 内置）",
            summary: "内核侧 GPU 内存池复用。macOS 采用外置低内存后内置参数设为 0；改成 1 可能挤占可用内存，需先确认内存压力。",
            applyNote: "重启后生效；当前 macOS 运行配置以 0 为基线。",
            source: "package/BootWatchdogPolicy.c；package/GpuMemoryPool.cpp；UniXNU-core-next/docs/zh/xnu/boot-arguments.md",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "gpu-coherent",
            title: "GPU IO 一致性证明",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "默认 1",
            summary: "GPU 内存 IO 一致性检查/证明开关。关闭后可能影响正确性与性能，仅用于驱动回退。",
            applyNote: "重启后生效；保持默认。",
            source: "package/GpuPowerProbe.cpp",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "gpu-wc",
            title: "GPU 写合并（WC）路径",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "默认 1",
            summary: "GPU 写合并缓存路径开关。关闭可能改变帧缓冲/纹理上传吞吐，通常只用于回退排查。",
            applyNote: "重启后生效；保持默认。",
            source: "package/GpuPowerProbe.cpp",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "gpu-llcc",
            title: "GPU LLCC / GBIF 使用",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "默认 1",
            summary: "是否使用系统级缓存/总线接口（LLCC/GBIF）。设 0 为回退路径，可能降低 GPU 带宽表现。",
            applyNote: "重启后生效；仅作为带宽问题排查对照。",
            source: "package/GpuPowerProbe.cpp",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "gpu-trace",
            title: "GPU 追踪日志",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "0",
            profileValue: "默认 0",
            summary: "opt-in 的 GPU 追踪日志。排障时可用于观察提交、fence、抢占；开启会增加日志开销。",
            applyNote: "重启后生效；平时保持 0，排障时临时打开。",
            source: "package/BootLog.c；package/GpuPowerProbe.cpp",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "gpu-perf",
            title: "GPU 性能计数",
            category: .gpu,
            options: ["0", "1"],
            referenceDefault: "0",
            profileValue: "默认 0",
            summary: "GPU 性能统计/追踪开关，用于定位频率与忙度问题，有额外开销。",
            applyNote: "重启后生效；诊断用途。",
            source: "package/GpuPowerProbe.cpp",
            safety: .caution
        ),

        // MARK: 显示
        GraphicsParameter(
            argumentKey: "vsync",
            title: "面板刷新率请求",
            category: .display,
            options: ["60", "90", "120"],
            referenceDefault: "120",
            profileValue: "120（board.toml macOS 27.3）",
            summary: "请求的显示刷新率（Hz）。120Hz 是当前配置；降到 60/90 可试验减负，但会降低滑动/动画流畅度。",
            applyNote: "重启后生效；刷新率改变需要面板/显示管线支持。",
            source: "UniXNU-sheng-next/board.toml macOS 27.3 kernel_args；package/BootWatchdogPolicy.c",
            safety: .candidate
        ),
        GraphicsParameter(
            argumentKey: "vsync-fixed",
            title: "固定 VSync 间隔",
            category: .display,
            options: ["0", "1"],
            referenceDefault: "0",
            profileValue: "1（board.toml macOS 27.3）",
            summary: "固定 VSync 步进（用于避免 120Hz 节奏 latch-up / 帧间隔抖动）。关闭后行为待真机验证。",
            applyNote: "重启后生效；与帧节奏/掉帧直接相关，需配合日志验证。",
            source: "UniXNU-sheng-next/board.toml macOS 27.3 kernel_args；package/ShengDisplayStandby.cpp",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "dpu-scanout",
            title: "DPU 直出模式",
            category: .display,
            options: ["0", "1", "2"],
            referenceDefault: "2（直出）",
            profileValue: "2",
            summary: "DPU 9.0 扫描输出模式；2 为直出（GPU 帧缓冲直接显示）。回退模式可能增加拷贝，通常更慢，仅用于诊断显示花屏/卡顿。",
            applyNote: "重启后生效；当前配置为 2，不建议降低。",
            source: "package/ShengDpu9Backend.cpp；UniXNU-sheng-next/board.toml",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "dpu-ubwc",
            title: "DPU UBWC 压缩直出",
            category: .display,
            options: ["0", "1", "2"],
            referenceDefault: "2",
            profileValue: "2（board.toml macOS 27.3）",
            summary: "DPU 对 GPU 帧缓冲的 UBWC 压缩直出模式。回退会改变带宽占用与显示路径，可能影响帧率与功耗。",
            applyNote: "重启后生效；UBWC 带宽问题需用 GPU/显示日志确认。",
            source: "package/ShengDpu9Backend.cpp；UniXNU-sheng-next/board.toml",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "dpu-vblank",
            title: "硬件 VBlank 中断",
            category: .display,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "1",
            summary: "使用硬件 DPU VBlank 中断驱动直出节拍。关闭可能造成帧节奏异常，仅作为回退。",
            applyNote: "重启后生效；保持默认。",
            source: "package/ShengDisplayStandby.cpp；UniXNU-sheng-next/board.toml",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "dp",
            title: "USB-C DP Alt-Mode 外接显示",
            category: .display,
            options: ["0", "3"],
            referenceDefault: "0",
            profileValue: "3（开启，board.toml macOS 27.3）",
            summary: "3 开启 USB-C DisplayPort 外接显示；0 关闭。若不用外接屏，可试验关闭以排除 DP 热插拔/中断对性能和功耗的干扰。",
            applyNote: "重启后生效；关闭后 USB-C 外接屏不可用。",
            source: "UniXNU-sheng-next/board.toml kernel_args（DP alt-mode）",
            safety: .candidate
        ),
        GraphicsParameter(
            argumentKey: "fb-half",
            title: "WindowServer 半浮点帧读取",
            category: .display,
            options: ["0", "1", "2"],
            referenceDefault: "2",
            profileValue: "2（board.toml macOS 27.3）",
            summary: "外部显示/呈现链路的 half-float 读取模式；2 为已编码正确的 half-float 路径，仓库记录设为 1 时颜色发灰。",
            applyNote: "重启后生效；不建议改为 1。",
            source: "package/ShengExternalDisplay.cpp；UniXNU-sheng-next/reports/macos-cover-input.md",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "fb-gpu",
            title: "GPU 呈现帧缓冲",
            category: .display,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "1",
            summary: "使用 GPU 呈现帧缓冲；关闭会回退 CPU 呈现。仓库其他 sheng 记录显示 CPU 呈现约 170ms/帧（GPU 约 10ms），会严重卡顿。",
            applyNote: "重启后生效；不要关闭。",
            source: "UniXNU-sheng-next/board.toml；package/ShengDpu9Backend.cpp",
            safety: .dangerous
        ),
        GraphicsParameter(
            argumentKey: "fb-bgra",
            title: "8-bit BGRA 帧缓冲",
            category: .display,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "1",
            summary: "使用 8-bit BGRA 帧缓冲；DPU 直出需要该格式。关闭可能导致直出失效或颜色异常。",
            applyNote: "重启后生效；保持 1。",
            source: "UniXNU-sheng-next/board.toml；package/ShengDpu9Backend.cpp",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "ca-fb-8bit",
            title: "WindowServer 8-bit 呈现",
            category: .display,
            options: ["0", "1"],
            referenceDefault: "0",
            profileValue: "1（porting.toml 记录 macOS 27.3 加入；board.toml 未列出）",
            summary: "让 QuartzCore/WindowServer 以 8-bit BGRA 呈现，供 DPU 直接扫描。改 0 会回到 half-float 路径，性能/色彩差异需真机验证。",
            applyNote: "重启后生效；与 fb-bgra/fb-half 联动，改动前先确认显示链路。",
            source: "porting.toml（macOS 27.3 kernel_args）；UniXNU-core-next/docs/porting/display.md",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "ca-triple-buffer",
            title: "QuartzCore 三缓冲",
            category: .display,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "1",
            summary: "WindowServer 三缓冲交换链。改 0 会改变帧队列深度，可能影响掉帧与输入延迟，需结合帧节奏日志判断。",
            applyNote: "重启后生效；作为卡顿/延迟的试验项。",
            source: "UniXNU-sheng-next/board.toml；porting.toml",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "backlight",
            title: "背光探针",
            category: .display,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "1",
            summary: "启用背光探针/背光控制路径。关闭可能导致无法调节亮度或屏幕黑屏。",
            applyNote: "重启后生效；不要关闭。",
            source: "package/BacklightProbe.cpp；UniXNU-sheng-next/board.toml",
            safety: .dangerous
        ),

        // MARK: 视频 / QcomIris
        GraphicsParameter(
            argumentKey: "sheng-video",
            title: "启动 VPU / 视频硬解",
            category: .video,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "1（默认开启 VPU）",
            summary: "启动 sheng VPU 固件并启用 QcomIris 硬解。设 0 关闭 VPU，VideoToolbox 会回退到系统自带 codec（通常更慢、更耗 CPU）。",
            applyNote: "重启后生效；仅在排查硬解错误/花屏时临时关闭。",
            source: "package/VideoProbe.cpp；UniXNU-sheng-next/porting.toml（video findings）",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "vt-paravirt",
            title: "VideoToolbox 半虚拟化解码",
            category: .video,
            options: ["0", "1"],
            referenceDefault: "1",
            profileValue: "1",
            summary: "VideoToolbox 解码走 QcomIris 半虚拟化后端。设 0 让 VideoToolbox 使用自带 codec，通常只用于排障对比。",
            applyNote: "重启后生效；不要与 sheng-video=0 同时改，避免无法归因。",
            source: "package/VideoToolboxProbe.cpp；UniXNU-sheng-next/porting.toml",
            safety: .caution
        ),
        GraphicsParameter(
            argumentKey: "log-video",
            title: "视频/解码诊断日志",
            category: .video,
            options: ["0", "1"],
            referenceDefault: "0",
            profileValue: "默认 0",
            summary: "输出 VPU / VideoToolbox / 解码路径诊断日志。排障时打开，会产生额外日志开销。",
            applyNote: "重启后生效；平时保持 0。",
            source: "package/VideoProbe.cpp；UniXNU-sheng-next/porting.toml",
            safety: .caution
        )
    ]

    static let environmentParameters: [EnvironmentParameter] = [
        EnvironmentParameter(
            environmentKey: "NM_V2_COHERENT_CLIENT_IOSURFACE",
            defaultValue: "1",
            summary: "客户端 IOSurface 走一致性映射；仅诊断时尝试设为 0。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md"
        ),
        EnvironmentParameter(
            environmentKey: "NM_V2_SKIP_WC_IMPORT_MAINT",
            defaultValue: "0",
            summary: "跳过写合并导入维护；诊断用途。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md"
        ),
        EnvironmentParameter(
            environmentKey: "NM_V2_GL_ASYNC_COMMIT",
            defaultValue: "1",
            summary: "GL 异步提交；0 可对比提交延迟（仓库测试无收益）。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md"
        ),
        EnvironmentParameter(
            environmentKey: "NM_V2_GCD_COMPLETION",
            defaultValue: "1",
            summary: "GCD 完成回调路径；仅诊断用途。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md"
        ),
        EnvironmentParameter(
            environmentKey: "NM_V2_ZERO_FULL_DESC_SLICE",
            defaultValue: "0",
            summary: "清空整段描述符缓冲；诊断用途。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md"
        )
    ]

    static let readOnlyFacts: [ReadOnlyFact] = [
        ReadOnlyFact(
            id: "encoder",
            title: "硬件视频编码",
            value: "未提供（No encoder is offered）",
            detail: "当前 QcomIris 只提供解码（H.264/HEVC/VP9/AV1 硬解）；VideoToolbox host 的编码半边已编译剔除，仓库明确记录“硬件视频编码还缺”。没有可开启编码器的启动参数，本应用也无法开启。",
            source: "README.md:168；UniXNU-sheng-next/porting.toml limits / QcomIris findings"
        ),
        ReadOnlyFact(
            id: "hdr",
            title: "HDR",
            value: "未发现已验证的 HDR 开关",
            detail: "仓库只记录 8-bit BGRA / half-float 呈现路径与 sRGB 色域设置（artwork-display-gamut=sRGB），没有可调的 HDR 驱动参数；本模块不提供 HDR 调整。",
            source: "UniXNU-sheng-next/board.toml；UniXNU-core-next/docs/porting/display.md"
        ),
        ReadOnlyFact(
            id: "scale",
            title: "显示缩放（display-scale）",
            value: "设备树 /chosen/display-scale，默认 2",
            detail: "由 MobileGestalt 从设备树读取，不是内核启动参数；修改需要改设备树/重打包镜像。本应用只读展示，未接入修改。",
            source: "UniXNU-core-next/docs/guide/mobilegestalt.md"
        ),
        ReadOnlyFact(
            id: "write",
            title: "设备端写入启动参数",
            value: "未接入（只读 / 生成本地草稿）",
            detail: "本应用不会写入设备、NVRAM 或 boot.img。应用方式：在主机 UniXNU 仓库用 ./unixnu payload --kernel-arg …、./unixnu bootimg 重新打包 boot（或修改 board.toml 对应 profile 后重新构建），再通过 fastboot boot/flash 写入并重启。启动参数总长度约 1000 字节上限。",
            source: "UniXNU-core-next/docs/zh/xnu/boot-arguments.md"
        )
    ]

    static let bootArgumentKeys: [String] = bootParameters.map { $0.argumentKey }

    static func parameter(for key: String) -> GraphicsParameter? {
        bootParameters.first { $0.argumentKey == key }
    }
}
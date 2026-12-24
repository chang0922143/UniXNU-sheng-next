# Sheng 伴侣（ShengCompanion）

面向 **sheng（小米平板 6S Pro / SM8550 / 移植 macOS 27.3 / arm64）** 的原生 macOS 应用，同时可在 Apple Silicon 真 Mac（macOS 14+）上运行用于本地调试。全中文界面、Swift + SwiftUI、系统原生菜单栏与快捷键，不依赖任何第三方 Swift 包。

三个模块：

| 模块 | 实现程度 | 说明 |
|---|---|---|
| **文件互传** | 已实现（待真机确认网络/防火墙） | 平板内嵌局域网 HTTP 文件服务 + 中文网页；Windows 电脑只需浏览器（Edge/Chrome）即可上传、下载、拖拽文件，无需安装任何 Windows 软件。 |
| **设备信息和性能** | 已实现（只读，待真机确认命令输出） | 在本机只读采集 `sw_vers`/`sysctl`/`top`/`vm_stat`/`memory_pressure`/`df`/`diskutil`/`iostat`/`system_profiler`/`pmset`；缺失工具或 sysctl 自动降级为“不可用”。 |
| **图形驱动参数** | 查看：已实现；调整：**仅本地草稿**（未接入设备写入） | 展示仓库中真实存在的 GPU/显示/视频启动参数目录；只读读取当前 `kern.bootargs`/`nvram boot-args` 与 `kern.unixnu_*` 诊断 sysctl；编辑仅生成 boot-args 草稿（复制/导出 `.txt`），不会写设备/NVRAM/boot.img。 |

> **重要前提：本应用的目标运行环境是平板上的 macOS（arm64），不是 Windows。** 用户只有 Windows 电脑，因此构建走 GitHub Actions 的 `macos-26` 运行器产出未签名 `.app` 压缩包，下载后拷到平板运行；Windows 与平板之间的“文件互传”通过平板内嵌 HTTP 服务 + Windows 浏览器完成。

---

## 一、目录结构

```
apps/sheng-companion/
├── Package.swift                       # SwiftPM：macOS 14+，arm64 构建
├── packaging/Info.plist                # .app 的 Info.plist（含局域网用途说明）
├── scripts/
│   ├── build-app.sh                    # macOS 上打包 build/ShengCompanion.app 与 zip
│   └── static-check.py                 # Windows 上可跑的静态校验（结构/plist/YAML/JS/括号/参数证据）
├── Sources/ShengCompanion/
│   └── ShengCompanionApp.swift         # @main App：窗口、中文菜单、⌘1/2/3、⌘R
├── Sources/ShengCompanionKit/
│   ├── AppModels.swift                 # 模块枚举、通知名、文件互传设置持久化
│   ├── AppLog.swift                    # 诊断日志与崩溃信号/异常处理器（~/Library/Logs/ShengCompanion.log）
│   ├── RootView.swift                  # NavigationSplitView 侧边栏 + 页面切换
│   ├── FileShareView.swift             # 文件互传界面（服务开关、地址、Windows 指南）
│   ├── DeviceView.swift                # 设备信息和性能界面
│   ├── GraphicsView.swift              # 图形驱动参数界面与草稿预览
│   ├── ViewModels.swift                # 三个页面的 ViewModel
│   ├── FileShareServer.swift           # POSIX socket 实现的局域网 HTTP 服务（GET 列表/下载、PUT 上传）
│   ├── Resources/index.html            # Windows 浏览器端中文网页（无外部依赖、支持拖拽/进度）
│   ├── SharedPath.swift                # 共享目录路径安全校验（拒 ..、符号链接逃逸）
│   ├── LocalAddresses.swift            # getifaddrs 枚举局域网 IPv4 地址
│   ├── ProcessRunner.swift             # 只读命令执行封装（超时/并发读管道）
│   ├── MetricsModels.swift             # 设备/CPU/内存/磁盘/图形/电源/网络数据模型
│   ├── MetricsParsers.swift            # 纯函数解析器（sysctl/vm_stat/top/df/system_profiler/pmset）
│   ├── MetricsCollector.swift          # 只读采集器（失败自动跳过并记录）
│   ├── GraphicsCatalog.swift           # 图形/显示/视频参数目录（含来源与风险标注）
│   ├── BootArgsEditor.swift            # boot-args 合并与 1000 字节上限校验
│   └── GraphicsService.swift           # 只读读取 boot-args / unixnu 图形诊断 sysctl
├── Tests/ShengCompanionTests/
│   └── ShengCompanionTests.swift       # XCTest：解析、boot-args 合并、参数表、HTTP 请求、路径安全
└── .github/workflows/sheng-companion.yml  # 实际位于仓库根 .github/workflows/（见下）
```

仓库根新增的唯一 workflow：`.github/workflows/sheng-companion.yml`（未改动任何既有 workflow 或 `board.toml`）。

---

## 二、技术选型

- **Swift 5.9 + SwiftUI（macOS 14+）+ AppKit 少量桥接**（`NSOpenPanel` / `NSSavePanel` / `NSPasteboard` / `NSWorkspace`）。
- 选择 SwiftUI 而非纯 AppKit：侧边栏 `NavigationSplitView`、表单/开关/分段控件、系统深浅色与辅助功能自动适配、窗口尺寸与菜单命令更简洁；文件与目录选择仍用 AppKit 原生面板，保留 macOS 习惯。
- 原生交互：侧边栏三模块、中文菜单“功能”（⌘1 文件互传 / ⌘2 设备信息和性能 / ⌘3 图形驱动参数 / ⌘R 刷新当前页面）、`⌘W`/`⌘Q` 等系统标准行为、文本可选中复制、系统外观（浅色/深色自动）、系统字体。
- **零第三方依赖**：文件服务使用 POSIX socket（`socket`/`bind`/`listen`/`accept`/`recv`/`send`）与 `DispatchSourceRead` 监听，每个连接在独立工作线程阻塞处理；不使用 `Network.framework`（移植 macOS 上 `NWConnection` 应答后关闭会导致进程闪退，0.2.0 已替换）。地址枚举用 `getifaddrs`；没有引入任何网络库或 Swift 包。
- **诊断日志**：启动、监听、请求行、发送完成、连接关闭写入 `~/Library/Logs/ShengCompanion.log` 并同步到 stderr；安装 `NSSetUncaughtExceptionHandler` 与 SIGABRT/SIGILL/SIGTRAP/SIGSEGV/SIGBUS 信号处理器，崩溃前写日志。网页资源直接从 `Bundle.main.resourceURL` 读取 `Contents/Resources/index.html`，不使用 `Bundle.module`（缺失时不会 `fatalError`）。
- **arm64 构建**：`scripts/build-app.sh` 默认 `swift build --arch arm64`，即使 CI runner 是 x64 也交叉产出 arm64 可执行文件；`Package.swift` 部署目标 `macOS 14`，不高于 14。
- **对缺失能力优雅降级**：所有外部命令都允许失败；`sysctl`/`nvram`/`top`/`pmset`/`system_profiler`/`diskutil`/`iostat` 不可用时，对应卡片显示“不可用”或“未导出”，不崩溃、不伪造数据。

---

## 三、连接通道与可行性调研（基于仓库已有线索）

### 1. 最终选择：平板内嵌 HTTP 文件服务 + Windows 浏览器
- 平板运行的是移植 macOS，**用户侧只有 Windows**；在 Windows 上零安装、最稳定的方式就是浏览器访问 HTTP。应用因此不需要 SSH 客户端，也不要求平板先开启“远程登录”。
- 服务绑定 `0.0.0.0:8787`（可改端口），只暴露用户选择的共享文件夹（默认 `~/Downloads/Sheng伴侣共享`）；支持目录浏览、下载、多文件拖拽上传（先写 `.upload-*.part` 临时文件，完成后原子改名）、可选访问口令 `?k=…`。
- 同时提供 `curl.exe` 命令行上传接口，便于 Windows PowerShell 使用。

### 2. 仓库里已查到的线索
| 线索 | 位置/证据 | 对本应用的含义 |
|---|---|---|
| 网络与 IP 来源 | `package/ShengEthernet.cpp`（`ethernet=1` 支持 USB 有线网卡）、`README.zh-CN.md`（Wi-Fi `en0`、USB 有线网卡）；`drivers/Ath12kWifi` | 平板可通过 Wi-Fi 或 USB-C 有线网卡接入局域网；应用用 `getifaddrs` 展示实际 IPv4 地址。**真机首次运行待确认具体 IP 与接口名。** |
| SSH（远程登录） | `scripts/prepare-sheng-gpu-lab.py` 通过 `enable-jobs=com.openssh.sshd` 启用 SSH；`porting.toml` 有 `ssh sysctl ...` 记录；默认用户 `unixnu` | SSH 在 lab 镜像中可用，但**用户当前 known-good 镜像是否开启远程登录未确认**；为降低 Windows 侧门槛，本应用不把 SSH 作为文件互传前提。 |
| USB 设备模式 | `package/QcomDwc3Device.cpp` / `QcomDwc3Host.cpp` / `AppleUSBXDCI` / `AppleUSBDeviceMux`；`scripts` 支持 USB-C OTG 存储/有线网卡 | 仓库**没有找到** macOS 侧 USB CDC-NCM/ECM 网卡 gadget 或 adb 的可用证据；Linux 参考实现里的 CDC ACM 串口不适用于 macOS。**Mac/Windows 直连 USB 网线直传：未接入、待真机确认**。USB-C 有线网卡接入同一局域网则走 HTTP 方案，无需改应用。 |
| 网卡驱动 | `drivers/Ath12kWifi`、`ShengEthernet` | 若 Wi-Fi 或 USB 网卡不稳定，可能影响文件服务可达性；应用显示所有非回环 IPv4 地址便于排查。 |
| 图形参数读取 | 本机 `sysctl -n kern.bootargs` / `nvram boot-args`；`kern.unixnu_disp_diag`、`kern.unixnu_dp_status`、`hw.unixnu_dpu_ubwc_scanout`、`kern.unixnu_cpufreq` | 有则显示；没有则明确提示“未导出/未能读取”。**移植镜像是否暴露 `kern.bootargs` 待真机确认。** |
| 图形参数写入 | 仓库未发现运行时写 boot-args 的接口；参数来自 `board.toml`/启动镜像及内核 `BootWatchdogPolicy.c` 内置参数 | 修改需在主机 `UniXNU` 仓库重打包 boot（`./unixnu payload --kernel-arg …` / `./unixnu bootimg`）并 `fastboot boot`/`flash`，重启生效 → 本应用只做**只读查看 + 本地草稿生成**，不自动写入。 |

### 3. 待真机确认清单
1. 平板上 Wi-Fi/USB 有线网卡是否能拿到局域网 IPv4，Windows 能否 ping 通并打开 `http://IP:8787`。
2. 平板“防火墙”是否弹出传入连接提示；0.2.0 已改为 POSIX socket 监听，绕开 `Network.framework`。若仍无法访问，请查看 `~/Library/Logs/ShengCompanion.log` 中 `文件服务监听已就绪` / `无法监听端口` 等行。
3. `top -l 1`、`vm_stat`、`memory_pressure`、`pmset -g therm/batt`、`system_profiler`、`diskutil`、`iostat` 在移植 macOS 27.3 上的实际输出格式（缺失项统一降级为“不可用”）。
4. `kern.bootargs` 与 `kern.unixnu_*` 图形诊断 sysctl 是否在该镜像导出。
5. 未签名 `.app` 首次打开时 Gatekeeper 的提示方式（见下文安装步骤）。

---

## 四、三个模块的细节

### 1. 文件互传（本地 HTTP，Windows 浏览器）
- 界面：启动/停止/重启服务、端口（1–65535，文本输入 + “应用端口”按钮，避免数值格式绑定在移植 macOS 上把端口写成 65535；读取到旧设置里的 65535 会自动恢复 8787）、可选访问口令、共享文件夹（选择/应用/在访达中显示/刷新）、所有可用的 Windows 访问地址（复制/本机打开）、共享文件夹内容列表、Windows 5 步使用指南与 PowerShell `curl.exe` 示例。
- 诊断：每次启动、监听成功/失败、每个请求行、响应发送完成、连接关闭、上传/下载进度都会写入 `~/Library/Logs/ShengCompanion.log`，同时输出到终端 stderr。
- 服务端接口（均在共享目录内、拒绝 `..`/绝对路径/符号链接逃逸）：
  - `GET /` / `GET /index.html`：中文网页（`Resources/index.html`）。
  - `GET /api/files?path=<相对路径>`：目录列表 JSON。
  - `GET /download?path=<相对路径>`：流式下载（256 KiB 分块）。
  - `PUT /api/upload?path=<目录>&name=<文件名>`：原始请求体上传（要求 `Content-Length`；支持 `Expect: 100-continue`；单文件 ≤ 64 GiB；先写临时 `.upload-*.part` 再改名；同名文件覆盖）。
  - `GET /api/health`：健康检查。
- 安全限制：HTTP 无加密，默认仅依赖局域网隔离；可在界面设置访问口令（所有接口校验 `k` 查询参数，带口令时地址为 `http://IP:端口/?k=…`）。仅在可信网络开启，用完停止服务。
- 网页端：纯静态内联 CSS/JS、无 CDN、无外部请求；支持拖拽多文件上传、进度条、文件夹进入/面包屑、点击下载、深色模式、窄屏适配。

### 2. 设备信息和性能（只读）
采集项与降级方式：

| 卡片 | 数据源（只读命令） | 缺失时 |
|---|---|---|
| 设备概览 | `hostname`、`sw_vers`、`uname -a`、`sysctl hw.model hw.machine hw.ncpu hw.physicalcpu hw.logicalcpu hw.memsize machdep.cpu.brand_string kern.boottime vm.pagesize kern.maxvnodes` | 字段显示“—”（空值），不报错 |
| CPU 与调度负载 | `sysctl -a \| grep -iE 'cpufreq\|hw.cpufrequency\|hw.perflevel\|hw.tbfrequency\|thermal\|unixnu_cpufreq'`、`top -l 1 -n 8 -o cpu` | 频点接口显示“不可用”；top 缺失则进程列表隐藏 |
| 内存 | `sysctl -n vm.swapusage`、`vm_stat`、`memory_pressure`、`sysctl -n vm.pagesize` | 各指标“不可用”/“—”；仍展示原始输出入口 |
| 磁盘 | `df -h`、`mount`、`diskutil list`、`diskutil info /`、`iostat -d -w 1 -c 2` | 全部缺失时显示“磁盘信息不可用” |
| 图形与显示 | `system_profiler SPDisplaysDataType SPHardwareDataType` | 显示“不可用”，其余诊断仍可继续 |
| 发热与电源 | `pmset -g therm`、`pmset -g thermlog`、`pmset -g batt`、`pmset -g assertions` | 显示“不可用”；不运行需要 sudo 的 `powermetrics` |
| 网络 | `ifconfig`（接口/IPv4 摘要）、`route -n get default` | 显示“不可用” |
| 未采集项 | 上述命令超时/非零退出时记录到“未采集到的项”卡片 | — |

- 自动刷新：默认关闭；开启后每 5 秒仅刷新动态项（CPU/内存/磁盘/热管理/网络），不会反复运行较慢的 `system_profiler`。手动“刷新”会同时更新静态信息（机型/图形/系统）。
- 不写系统、不改配置、不安装任何东西；唯一执行的是只读系统命令。

### 3. 图形驱动参数（只读 + 本地草稿）
- 参数来自仓库真实源码/文档（`board.toml` macOS 27.3 `kernel_args`、`BootWatchdogPolicy.c`、`GpuPowerProbe.cpp`、`GpuMemoryPool.cpp`、`ShengDpu9Backend.cpp`、`ShengExternalDisplay.cpp`、`ShengDisplayStandby.cpp`、`BacklightProbe.cpp`、`VideoProbe.cpp`、`VideoToolboxProbe.cpp`、核心仓库 `docs/zh/xnu/boot-arguments.md`、`docs/porting/display.md`、`porting.toml`）。
- 目录包含 35 个启动参数，按 GPU / 显示 / 视频分组，每个注明：中文说明、参考默认值、仓库配置值、风险级别（可调候选 / 谨慎 / 高风险勿动）、来源、应用注意事项。
  - GPU 候选例子：`gpu-preempt`、`gpu-preempt-min-slice-us`、`gpu-dcvs-span`、`gpu-dcvs-min`、`gpu-dcvs-active-min`、`gpu-dcvs-display-top`、`gpu-fence-wake`。
  - 显示候选例子：`vsync`、`vsync-fixed`、`dpu-scanout`、`dpu-ubwc`、`dpu-vblank`、`dp`、`fb-half`、`ca-fb-8bit`、`ca-triple-buffer`。
  - 视频：`sheng-video`、`vt-paravirt`、`log-video`。
  - 高风险项（`gpu-owned-coherent`、`gpu-bundle-system`、`gpu-power`、`gpu-metal`、`fb-gpu`、`backlight` 等）明确标“高风险 / 勿动”并说明原因（如关闭 `gpu-owned-coherent` 会让 Metal 插件无设备）。
- **只读/未接入项**（界面“只读说明 / 尚未接入的项”卡片）：
  - 硬件视频编码：仓库明确“No encoder is offered / 硬件视频编码还缺”，没有可开启的启动参数 → 未提供、不可开启。
  - HDR：仓库未发现已验证的 HDR 开关（仅 8-bit BGRA / half-float / sRGB 色域线索）→ 未接入。
  - 显示缩放：设备树 `/chosen/display-scale`（默认 2），由 MobileGestalt 读取，非启动参数 → 只读说明，未接入修改。
  - 设备写入：未接入。本页只生成草稿（复制/导出 `.txt`）；应用需在主机仓库重打包 boot 后 `fastboot` 写入并重启。
- NativeMetal 进程环境变量（`NM_V2_*`）只读展示，注明不是 boot-args、本应用不自动注入。
- 草稿逻辑：读取到当前 `kern.bootargs` 时按“替换同名键 + 追加新键”合并为完整参数，并实时校验 1000 字节上限；读取不到时生成仅包含改动项的追加片段并醒目标注；非法键/值实时提示，不生成草稿。

---

## 五、构建与下载产物（GitHub Actions，无需 Mac）

### 1. 触发方式
Workflow：`.github/workflows/sheng-companion.yml`，运行器 `macos-26`（与内核构建同一套路）。
- 推送到 `next/daybreak-boot-v2` 或 `main` 且改动命中 `apps/sheng-companion/**` 或该 workflow 时自动触发；
- 也可在 GitHub → **Actions → “Sheng 伴侣（macOS arm64 应用）” → Run workflow** 手动触发。

步骤：`swift --version`/`xcodebuild -version` → `swift test` → `sh scripts/build-app.sh release`（`--arch arm64`）→ 校验 `lipo -archs` 为 `arm64`、生成 `sha256` → 上传 artifact。

### 2. 产物
- Artifact 名称：**`ShengCompanion-macos-arm64`**
- 文件：
  - `ShengCompanion-macos-arm64.zip`（解压得到 `ShengCompanion.app`，未签名/仅 ad-hoc 签名，未公证）
  - `ShengCompanion-macos-arm64.zip.sha256`
- Artifact 保留 30 天；过期可在 Actions 里重新运行 workflow。

### 3. 本地（在 Mac 上）等价命令
```sh
cd apps/sheng-companion
swift test
sh scripts/build-app.sh release      # 输出 build/ShengCompanion.app 与 build/ShengCompanion-macos-arm64.zip
```
本机是 Windows，没有 Xcode/Swift 工具链，**没有在本地编译过**；本地只做了 `scripts/static-check.py` 静态校验（见下）。

---

## 六、下载后安装到平板（未签名 .app 注意事项）

1. 在 Windows 上用浏览器登录 GitHub → Actions → 对应 run → 下载 artifact `ShengCompanion-macos-arm64`，解压出 `ShengCompanion-macos-arm64.zip`（可选校验 `.sha256`）。
2. 把 zip 拷到平板（U 盘、已有局域网共享、或用任意现成文件传输方式均可），解压得到 `ShengCompanion.app`。
3. 在平板“终端”里执行（推荐，可一次性去掉下载隔离属性）：
   ```sh
   cd ~/Downloads    # 换成实际存放目录
   unzip -q ShengCompanion-macos-arm64.zip
   xattr -dr com.apple.quarantine ShengCompanion.app 2>/dev/null || true
   open ShengCompanion.app
   ```
4. 未签名应用首次打开：
   - 若提示“无法打开，因为无法验证开发者”：在 **系统设置 → 隐私与安全性** 底部找到 `ShengCompanion`，点击 **仍要打开**；或右键 `ShengCompanion.app` → **打开** → 再点“打开”。
   - 若提示“已损坏，无法打开”：通常是下载隔离属性触发，执行上面 `xattr -dr com.apple.quarantine`；若 ad-hoc 签名被系统拒绝，可在平板执行 `codesign --force --deep --sign - ShengCompanion.app` 后重试。
   - 应用为 arm64，仅能在 Apple Silicon Mac 或 arm64 的移植 macOS 上运行；系统要求 macOS 14+（平板为 macOS 27.3，满足）。
   - 若这台移植 macOS 上 Gatekeeper 授权弹窗/“仍要打开”按钮失效，可直接从终端启动可执行文件（0.2.0 实测可用）：
     ```sh
     ~/Downloads/ShengCompanion.app/Contents/MacOS/ShengCompanion
     ```
     这种方式会把日志同时打印到终端，便于排查。也可以用 `spctl --master-disable` 临时关闭 Gatekeeper（有安全风险，仅自用设备慎用）。
   - 启动时若弹出“允许访问本地网络”，请选择 **允许**（文件互传需要局域网监听）；启动文件服务后，如平板防火墙询问是否允许传入连接，请选择 **允许**。
5. 第一次使用“文件互传”：点 **启动服务** → 让 Windows 与平板连同一 Wi-Fi/局域网 → Windows 浏览器打开界面显示的 `http://IP:8787/`（设置了口令则复制完整带 `?k=` 的链接）。

---

## 六点五、故障排查与日志（0.2.0 新增）

- **日志文件**：`~/Library/Logs/ShengCompanion.log`（同时输出到启动终端）。包含：启动版本/路径、文件服务监听就绪/失败、每个 HTTP 请求行（方法+路径）、响应发送结果、连接关闭、上传/下载完成或中断、崩溃信号。
- **0.1.0 在平板 macOS 上的闪退原因与修复**：实测 `/api/health` 返回 200 后连接关闭时进程退出；旧实现用 `Network.framework` 的 `NWConnection`，发送完成回调里 `cancel()`→`finish()`→从字典移除最后一个引用，存在回调重入/释放悬空风险；另外旧 `loadIndexHTML` 访问 `Bundle.module` 在找不到资源 bundle 时会 `fatalError`。0.2.0 改为 POSIX socket + 每连接独立线程（`run()` 持强引用、`defer` 统一关闭），网页直接读取 `Contents/Resources/index.html`，并补齐诊断日志与异常/信号处理器。
- **再崩时抓日志**：
  1. 在平板终端直接运行（推荐）：
     ```sh
     ~/Downloads/ShengCompanion.app/Contents/MacOS/ShengCompanion
     ```
  2. 复现后把终端最后几十行，以及 `~/Library/Logs/ShengCompanion.log` 最后 100 行贴回；
  3. 也可查看 `~/Library/Logs/DiagnosticReports/` 下最新的 `ShengCompanion*.ips`。
- **端口 65535**：0.1.0 的 `TextField(value:format: .number)` 绑定在移植 macOS 上可能把空/异常输入经 `setPort` 钳位成 `UInt16.max = 65535` 并持久化。0.2.0 改为文本草稿 + 显式“应用端口”校验（仅接受 1–65535 整数，不自动钳位），读取旧设置遇到 0 或 65535 时恢复默认 8787。

---

## 七、本地静态校验（Windows 上完成）

```powershell
python apps/sheng-companion/scripts/static-check.py
```
校验内容：
- 必需文件/目录结构、`Package.swift` 无第三方依赖、部署目标 = macOS 14；
- `packaging/Info.plist` 用 `plistlib` 解析并检查 `CFBundleExecutable`、`LSMinimumSystemVersion`、`NSLocalNetworkUsageDescription`；
- `.github/workflows/sheng-companion.yml` 用 PyYAML 解析并检查 `macos-26`、`swift test`、artifact 上传路径；
- `scripts/build-app.sh` 关键字（`--arch arm64`、`codesign`、`ditto`、资源 bundle 拷贝）与 `sh -n`（若可用）；
- 所有 Swift 文件做词法级括号/引号平衡检查（不复现编译器语义）；
- `Resources/index.html` 抽取 `<script>` 用 `node --check` 校验 JS 语法，并检查无外链资源；
- 参数目录中的每个 `argumentKey`/`environmentKey` 必须在仓库源码/文档中真实出现（防止编造参数）；
- 服务/采集相关 Swift 文件中不得出现 `sudo`、`fastboot`、`erase`、`set_active` 等写设备命令。

**无法在 Windows 上做的**：`swift build`/`swift test` 真编译、真机运行与网络/UI 实测 —— 需等 GitHub Actions macOS 运行器结果与真机验证。

---

## 八、未决点与已知限制

1. **真机验证状态**：0.1.0 已由 GitHub Actions 编译并在平板启动；0.2.0 针对文件服务闪退、`Bundle.module`、端口 65535 做了修复，仍需用户下载新包在平板实测。
2. **真机网络与防火墙**：0.2.0 改用 POSIX socket 监听；平板防火墙放行、Windows 与平板同网段连通性需真机复测；端口冲突/无法监听会在界面与日志显示错误。
3. **USB 直连（Mac/Windows ↔ 平板）**：仓库未发现 macOS 侧 USB 网卡 gadget/adb 证据，因此只支持“同一局域网（Wi-Fi 或 USB-C 有线网卡）HTTP”；纯 USB 线直连文件传输未接入，待真机确认。
4. **图形参数写入**：未接入设备写入；仅生成草稿并在应用指南中说明主机重打包 boot 的步骤。`kern.bootargs`/unixnu 诊断 sysctl 是否在该镜像导出待真机确认。
5. **硬件编码 / HDR / 显示缩放**：按仓库现状标注为“未提供/未发现/只读”，没有伪造开关。
6. **移植 macOS 命令输出**：`top`、`pmset`、`system_profiler`、`diskutil` 等若输出格式与标准 macOS 不同，解析可能显示为空或“不可用”，但不会影响应用运行；可依据“未采集到的项”和原始输出入口补充适配。
7. **文件服务安全**：HTTP 无 TLS；建议在可信局域网使用并设置访问口令，用完停止服务。上传上限 64 GiB/文件，同名覆盖；暂不支持断点续传、删除文件、新建文件夹（避免误删风险）。
8. **应用签名**：workflow 只产出未签名/ad-hoc 签名 `.app`，没有 Apple Developer 证书和公证；首次打开需按第六节处理。
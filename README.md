# UniXNU sheng 私有开发仓库（中文说明）

这是小米平板 6S Pro 12.4 英寸（代号 `sheng`，高通 SM8550）运行 macOS 27.3 的
**私有开发副本**。本仓库由 `chang0922143` 维护，用于保存自己的修复和构建配置；
它不是 UniXNU 官方仓库，也不是 GitHub 意义上与上游关联的公开 fork。

设备配置是 **12GB 内存 + 512GB 存储**，当前目标是 **macOS 27.3（26C5035r）、
16 KiB CPU 页 / 4 KiB GPU 页、NativeMetal GPU 后端**。

> 重要：这是一套仍处于开发中的硬件移植，能进桌面不代表所有功能已经稳定。
> 代码修复提交、云端编译成功、真机验证通过是三件不同的事，下面会分别标明。

## 1. 两个分支分别是什么

| 分支 | 用途 |
| --- | --- |
| `main` | 干净的同步基线：跟随上游 `UniXNU/UniXNU-sheng` 的 `main`，再加上本仓库的中文说明。这里不放我们自己的功能补丁。 |
| `fix/macos-12gb` | **我们实际用来修 bug、跑云端编译的分支**。它基于最新的 `main`，目前额外包含 4 个从上游已定位修复中移植的提交，以及后续验证记录和说明修订。 |

同步上游时先更新 `main`，再把 `fix/macos-12gb` 变基到新的 `main`。
这样私有仓库既有上游的新修复，也保留我们自己的提交。

GitHub 上查看我们的改动：

- 切到 `fix/macos-12gb` 分支看代码。
- 打开 `main ← fix/macos-12gb` 的 Compare 页面，可以查看四个修复提交和后续验证记录；这些文档提交也会计入领先提交数，因此数量以页面实时显示为准，核心代码改动仍只涉及 5 个文件。
- 页面上的绿色 **Create pull request** 只是在私有仓库内部合并，不会提交给官方。

## 2. 目前我们自己修了什么

以下 4 个提交都来自上游已经给出明确原因和补丁的开放 PR。我们只挑选改动小、范围清楚、
能直接验证的修复，保留原作者提交；每个提交在新分支上的哈希会随变基变化，通过提交标题和
PR 编号对应即可。

| 提交标题 | 原作者 | 上游 PR | 改的文件 | 修复什么问题 |
| --- | --- | --- | --- | --- |
| `fix(audio): default to 2 ms on macOS when microphone capture is enabled` | YF-97 | [#273](https://github.com/UniXNU/UniXNU-sheng/pull/273) | `package/AudioProbe.cpp`、`porting.toml` | 启用麦克风时默认 1ms 槽长不对齐导致录音无声 |
| `fix(power): clear PMIC bootloader reboot reason on clean restart/shutdown` | meqinxi-hub | [#200](https://github.com/UniXNU/UniXNU-sheng/pull/200) | `package/BootReset.c` | 正常重启/关机后旧的 Fastboot 标志残留，正常重启却掉进 Fastboot |
| `fix(bluetooth): answer power requests while sleep-quiesced` | withered | [#260](https://github.com/UniXNU/UniXNU-sheng/pull/260) | `package/BluetoothProbe.cpp` | 合盖启动/睡眠时蓝牙工作线程不回应电源请求，`bluetoothd` 一直等待 |
| `fix(dp): retry dpWorker wake while display standby holds clocks gated` | huanmeng | [#247](https://github.com/UniXNU/UniXNU-sheng/pull/247) | `package/ShengDp.cpp` | 显示待机时钟门控期间唤醒等待失败被忽略，仍继续访问外部显示 DP 硬件；现在会重新唤醒并延时重试 |

四个修复合计只改 5 个文件、`+66 / -12` 行，没有改内核主体、没有改 GPU 固件、
没有引入新的驱动模块，也没有调整 Wi-Fi、亮度或超频等硬件工作参数。

### 修复 1：12GB sheng 麦克风默认无声

- 提交标题：`fix(audio): default to 2 ms on macOS when microphone capture is enabled`
- 作者：YF-97（移植自上游开放 PR
  [#273](https://github.com/UniXNU/UniXNU-sheng/pull/273)，保留了原作者）。
- 修改文件：`package/AudioProbe.cpp`、`porting.toml`。
- 问题原因：macOS 上启用麦克风（`audio=4`）时，默认 1ms 周期在 48kHz 单声道
  S16 下每槽是 96 字节，奇数槽相对 64 字节 Hexagon 缓存行边界偏移 32 字节，
  采集端点返回参数错误，电平一直为零。
- 修复方式：macOS 上当 `audio` 模式包含麦克风时默认改用 **2ms（192 字节）周期**；
  纯播放仍是 1ms；显式传入 `audio-period-ms` 时仍以用户参数为准；增加编译期对齐检查。

**验证状态：**

| 检查 | 状态 |
| --- | --- |
| 补丁已进入 `fix/macos-12gb` 并推到私有 GitHub | 已完成 |
| 代码差异检查、与上游 PR 的 patch 标识一致 | 已完成 |
| 私有仓库运行 `package` 编出带修复的新镜像 | **尚未运行** |
| 新镜像上机测试麦克风录音和扬声器播放 | **尚未验证** |

上游的真机证据是：原内核只增加 `audio-period-ms=2` 启动参数后，12GB sheng 的
麦克风输入恢复；PR 的新二进制当时尚未上机。因此我们的提交属于**已提交修复、待构建验证**。
只刷旧包不会获得这项修复。

### 修复 2：正常重启/关机却掉进 Fastboot

- 启用 `uefi-watchdog=1` 时，引导程序会预先在 PMIC `SDAM48` 写入“要求回 Fastboot”的原因，
  便于真死机/看门狗复位时回到 Fastboot 救机。
- 原代码在系统主动“重启”或“关机”时没有清除这个原因，所以正常重启也被当成故障，
  直接回到 Fastboot 或双系统菜单，进不了正常启动路径。
- 修复在 macOS 的 `platform_halt_restart()` 中，仅当请求是正常重启（`kPERestartCPU`）
  或正常关机（`kPEHaltCPU`）时，用内核已映射的 SPMI 通道清除该启动原因；真挂起时
  仍保留看门狗回 Fastboot 的救机路径。
- 上游 PR 报告在 16GB/1TB sheng、macOS 27.3 上做过整机测试：正常重启可回正常启动路径，
  人为挂起仍能回 Fastboot。我们的 12GB 镜像尚未上机确认。

### 修复 3：合盖或睡眠时蓝牙电源请求卡住

- 蓝牙工作线程进入 `sleep_requested` 后会先静默传输并停等在 `waitUntil(..., UINT64_MAX)`。
- 原代码不再处理 `bt.power_request`，此时 `bluetoothd` 若同步请求开/关电源就会一直阻塞到唤醒。
- 修复让线程在睡眠停等前取出并回应挂起的请求：硬件仍供电时回复成功但仍不打开 UART14；
  请求关闭时执行下电并清除“睡眠时由我们门控”的状态；硬件未供电时不贸然唤醒 Wi-Fi/蓝牙电源轨。
- 上游 PR 报告在 sheng macOS 27.3 真机合盖启动和睡眠/唤醒测试中不再卡住。我们仍需新版镜像复验。

### 修复 4：显示待机时外部显示线程忽略唤醒失败

- `dpWorker` 原先丢弃 `sheng_display_standby_wait_awake()` 的布尔返回值，即使显示子系统仍在
  待机、时钟被门控，也会继续睡 150ms 后访问 DP 硬件。
- 现在返回 `false` 时会重新置位 `wakePending`、等待 50ms 后重试；确认可访问且系统未睡眠后
  才继续原来的外部显示探测/配置。
- 这条主要影响插入 USB-C 外接显示器以及睡眠唤醒；上游只有主机测试和合并试验配置的经验，
  独立提交没有单独上机报告，因此它属于四项里验证强度最低的一项，保留为待真机观察。

## 3. 怎么用 GitHub 云端 Mac 编译

不需要本机 Mac，也不需要把私有仓库改成公开。构建使用你账号下这个私有仓库的
GitHub Actions，由 GitHub 提供的 macOS runner 执行，消耗你账号的配额。

1. 登录 GitHub 账号 `chang0922143`，打开本仓库。
2. 点顶部 **Actions**（工作流）。
3. 左侧点 **package**（打包固件的工作流，不是只检查文档的 `Device documentation`）。
4. 点右侧 **Run workflow**。
5. **Use workflow from** 选择 `fix/macos-12gb`，不要选 `main`，否则编出的还是没修麦克风的基线。
6. 按下表填写参数，然后点绿色 **Run workflow** 开始。

| 英文输入项 | 填什么 | 含义 |
| --- | --- | --- |
| `os` | `macos` | 编译 macOS 27.3，不是 iPadOS |
| `page_size` | `16k` | 16 KiB CPU 页 + 4 KiB GPU 页 |
| `ram` | `12gb`（或 `all`） | 12GB 内存版本；`all` 会同时编 8/12/16GB 三套 |
| `init_data` | 首次保持 `true` | 没有旧 Data 种子时创建新的安装种子 |
| `data_size_gib` | 首次留空 | 默认 210 GiB；只在新建 Data 时改变大小 |
| `unique_chip_id` | 可留空或填 8 位十六进制 | 留空使用仓库 Secret，再没有则用公开默认 `00000001` |
| `unixnu_ref` | 留空 | 使用上游最新的 UniXNU 核心；需要固定版本时填提交 SHA |

建议进入 **Settings → Secrets and variables → Actions**，添加仓库 Secret
`UNIXNU_LAB_PASSWORD` 作为管理员账号 `unixnu` 的初始密码。未设置时上游会使用
公开默认密码 `password`、自动登录并跳过首次设置；首次进入系统后应马上改密码。

构建完成后，在本次运行的页面底部 **Artifacts**（构建产物）区域下载。
产物统一使用中文标识：`xiaomipad6sproMac-os修复麦克风无声等4个bug版-启动更新包-macos-16k-12gb`；
选 `all` 时末尾是 `-all`，解压后选 **`boot-12gb.img`**。完整系统包由 `sheng macOS lab` 生成，名称是
`xiaomipad6sproMac-os修复麦克风无声等4个bug版-完整包-16k-12gb`。本工作流上传的是启动镜像、
payload、内核和构建清单；`installation-seed-*` 是 Data 种子备份，不是完整的
`userdata-root.img`。上游默认产物只保留 1 天，下载后请自己保存。

私有仓库免费额度的存储空间有限，完整镜像可能很大。若上传阶段因配额失败，
先看本次运行的日志和账号 Actions 用量，不要盲目重复触发。

## 4. 仓库里每个目录是干什么的

| 路径 | 中文说明 |
| --- | --- |
| `board.toml` | 平板总配置：内存、屏幕、外设、内核启动参数、各系统覆盖项 |
| `configs/` | 内核配置文件；`sheng_macos_defconfig` 是 macOS 16K 配置 |
| `dts/sheng.dts` | 设备树：内存布局、CPU、屏幕和外围硬件描述 |
| `patches/` | 内核补丁，让非 Apple 硬件能跑 macOS |
| `package/` | 我们最常改的板级驱动：音频、电池、屏幕、触控、相机等源码 |
| `package/AudioProbe.cpp` | 本次修复涉及的声音硬件初始化和录音/播放服务 |
| `porting.toml` | 各硬件模块的实现状态、已知限制和验证记录 |
| `drivers/` | 独立驱动子模块：存储、触控、Wi-Fi、蓝牙、USB、视频解码、相机 |
| `hal/` | macOS 用户态声音驱动插件 |
| `scripts/` | 打包、提取固件、生成镜像和主机测试脚本 |
| `.github/workflows/` | 云端自动构建和检查流程 |
| `docs/` | 由 `porting.toml` 生成的设备记录文档，主要是英文 |
| `README.en.md` | 保留的上游英文 README，方便对照原文 |

源码里的函数名、文件名、Git 提交标题和大部分注释是英文，这是为了能和上游同步。
阅读代码时看本文件的中文导览即可；报错和日志保留原文，方便搜索和提 issue。

## 5. 当前已知问题（挑选会影响日常使用的）

| 方面 | 目前的问题或未完成项 |
| --- | --- |
| 启动 | 对 HyperOS 厂商固件版本敏感；有 12GB 机型报告菜单找不到启动项、冷启动回到 Fastboot、OS4 固件启动前黑屏。 |
| 麦克风 | 默认 1ms 周期无声；我们的分支已改为 2ms，等待新镜像上机确认。 |
| 声音 | 部分场景偏刺耳，缺少完整扬声器均衡和保护。 |
| Wi-Fi / 稳定性 | 有人报告 `als=2` 与 Wi-Fi 冲突、`dpu-ubwc=2` 掉帧、AirDrop/AWDL 卡顿和偶发冻结；吞吐、抖动、发热仍待验收。 |
| 键盘盖 / 触控板 | 指针约每秒卡一次；控制器睡眠恢复、静音灯、动态背光还不完整。 |
| 蓝牙 | 通话/HFP 麦克风、睡眠唤醒、功耗和恢复未完整验证。 |
| USB | 持续大文件传输、Mac 安装 App、Host 外设枚举未验收。 |
| 电源 / 充电 | 部分固件属性 ID 不同会导致电量读错或键盘盖阻断充电；无认证时可能限制到约 2A；低电量关机曾有 panic 记录。 |
| 视频 / 相机 | 硬件解码已有，硬件视频编码还缺；相机前后摄切换仍要复验。 |
| 安全 | AKS/SecureToken、锁屏认证仍不完整；部分实验环境自动登录。 |

更细的实时状态看 `porting.toml` 和上游
[Issues](https://github.com/UniXNU/UniXNU-sheng/issues)。开放 issue 是有人报告的问题，
不等于是每台 12+512 都会发生的必然结果。

## 6. 本地源码与本仓库的关系

本机副本位于 `D:\归档\小米pad6spro刷mac\UniXNU-sheng-private`。

- `private` 远程指向这个私有 GitHub 仓库。
- `upstream` 远程指向官方 `UniXNU/UniXNU-sheng`，只用于拉取更新。
- `baseline` 远程指向原来的公开 fork，保留作对照，不用来发布私有改动。
- 本地备份标签 `backup/main-before-sync` 和 `backup/fix-before-sync` 保存了
  同步上游前的提交，仅用于回滚。

同步步骤：先切到 `main`，从 `upstream/main` 快进拉取并推到 `private/main`；
再切到 `fix/macos-12gb` 执行 `git rebase main`，检查补丁后用
`git push --force-with-lease private fix/macos-12gb` 更新私有修复分支。

如果要改上游公共核心仓库 `UniXNU/UniXNU` 或某个驱动子模块，需要另外 fork
对应仓库，并修改本仓库 workflow 的检出地址；只改本仓库的 `package/`、
`board.toml`、`scripts/package.sh` 等板级文件时，现有 workflow 会直接使用这里的代码。

## 7. 上游与许可

- 上游板级仓库：<https://github.com/UniXNU/UniXNU-sheng>
- 上游核心仓库：<https://github.com/UniXNU/UniXNU>
- 上游 UEFI 仓库：<https://github.com/UniXNU/uefi-sheng>
- 项目资料与设备支持表：<https://unixnu.com>

苹果 IPSW、厂商固件不存放在 Git 仓库中，由构建流程按清单获取或从本机提取。
代码遵循各上游仓库的许可；本文件只增加中文使用说明，不改变第三方源码的版权归属。

#!/usr/bin/env python3
"""Sheng 伴侣（ShengCompanion）静态校验：在 Windows / Linux 上无需 Xcode 即可运行。"""
from __future__ import annotations

import json
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

APP_DIR = Path(__file__).resolve().parents[1]
REPO_ROOT = APP_DIR.parents[1]
CORE_REPO = REPO_ROOT.parent / "UniXNU-core-next"
SOURCES = APP_DIR / "Sources"
KIT = SOURCES / "ShengCompanionKit"

failures: list[str] = []
warnings: list[str] = []
passes: list[str] = []


def ok(message: str) -> None:
    passes.append(message)
    print(f"[OK] {message}")


def fail(message: str) -> None:
    failures.append(message)
    print(f"[FAIL] {message}")


def warn(message: str) -> None:
    warnings.append(message)
    print(f"[WARN] {message}")


def check_required_files() -> None:
    required = [
        "Package.swift",
        "README.md",
        "packaging/Info.plist",
        "scripts/build-app.sh",
        "Sources/ShengCompanion/ShengCompanionApp.swift",
        "Sources/ShengCompanionKit/RootView.swift",
        "Sources/ShengCompanionKit/AppLog.swift",
        "Sources/ShengCompanionKit/FileShareServer.swift",
        "Sources/ShengCompanionKit/Resources/index.html",
        "Tests/ShengCompanionTests/ShengCompanionTests.swift",
    ]
    missing = [item for item in required if not (APP_DIR / item).is_file()]
    if not (REPO_ROOT / ".github/workflows/sheng-companion.yml").is_file():
        missing.append("../../.github/workflows/sheng-companion.yml")
    if missing:
        fail(f"缺少文件：{missing}")
    else:
        ok(f"必需文件齐全（{len(required)} 项 + 仓库根 workflow）")

    swift_files = sorted(SOURCES.rglob("*.swift")) + sorted((APP_DIR / "Tests").rglob("*.swift"))
    if len(swift_files) < 12:
        fail(f"Swift 源文件数量异常：{len(swift_files)}")
    else:
        ok(f"Swift 源文件数量：{len(swift_files)}")


def strip_swift_literals_and_comments(source: str) -> tuple[str, str | None]:
    """粗略词法扫描：去掉注释与字符串（含原始字符串/多行字符串），返回仅含结构字符的文本。"""
    out: list[str] = []
    i = 0
    n = len(source)
    state = "normal"
    block_depth = 0
    raw_hashes = 0
    triple = False
    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""
        if state == "normal":
            if ch == "/" and nxt == "/":
                state = "line_comment"
                i += 2
                continue
            if ch == "/" and nxt == "*":
                state = "block_comment"
                block_depth = 1
                i += 2
                continue
            if ch == "#":
                j = i
                while j < n and source[j] == "#":
                    j += 1
                if j < n and source[j] == '"':
                    raw_hashes = j - i
                    triple = source.startswith('"""', j)
                    state = "string"
                    i = j + (3 if triple else 1)
                    continue
            if ch == '"':
                raw_hashes = 0
                triple = source.startswith('"""', i)
                state = "string"
                i += 3 if triple else 1
                continue
            out.append(ch)
            i += 1
        elif state == "line_comment":
            if ch == "\n":
                state = "normal"
                out.append("\n")
            i += 1
        elif state == "block_comment":
            if ch == "/" and nxt == "*":
                block_depth += 1
                i += 2
            elif ch == "*" and nxt == "/":
                block_depth -= 1
                i += 2
                if block_depth == 0:
                    state = "normal"
            else:
                if ch == "\n":
                    out.append("\n")
                i += 1
        elif state == "string":
            if raw_hashes > 0 and ch == '"' and source.startswith("#" * raw_hashes, i + 1 + (2 if triple else 0)):
                # 近似处理：原始字符串结束
                state = "normal"
                i += 1 + (2 if triple else 0) + raw_hashes
                continue
            if raw_hashes == 0 and ch == "\\":
                i += 2
                continue
            if triple:
                if source.startswith('"""', i):
                    state = "normal"
                    i += 3
                    continue
                if ch == "\n":
                    out.append("\n")
                i += 1
            else:
                if ch == '"':
                    state = "normal"
                elif ch == "\n":
                    # 未闭合字符串：按语法错误处理
                    return "".join(out), "字符串未闭合"
                i += 1
    if state == "block_comment":
        return "".join(out), "块注释未闭合"
    if state == "string":
        return "".join(out), "字符串未闭合"
    return "".join(out), None


def check_swift_balance() -> None:
    pairs = {"}": "{", ")": "(", "]": "["}
    errors: list[str] = []
    files = sorted(SOURCES.rglob("*.swift")) + sorted((APP_DIR / "Tests").rglob("*.swift"))
    for path in files:
        text = path.read_text(encoding="utf-8")
        cleaned, err = strip_swift_literals_and_comments(text)
        if err:
            errors.append(f"{path.relative_to(APP_DIR)}: {err}")
            continue
        stack: list[tuple[str, int]] = []
        line = 1
        for ch in cleaned:
            if ch == "\n":
                line += 1
            elif ch in "{([":
                stack.append((ch, line))
            elif ch in "})]":
                if not stack or stack[-1][0] != pairs[ch]:
                    errors.append(f"{path.relative_to(APP_DIR)}:{line}: 多余的 {ch}")
                    break
                stack.pop()
        if stack:
            ch, line = stack[-1]
            errors.append(f"{path.relative_to(APP_DIR)}:{line}: 未闭合的 {ch}")
    if errors:
        fail("Swift 括号/引号平衡检查失败：\n  " + "\n  ".join(errors))
    else:
        ok(f"Swift 括号/引号平衡检查通过（{len(files)} 个文件）")


def check_package_and_plist() -> None:
    package = (APP_DIR / "Package.swift").read_text(encoding="utf-8")
    if ".package(" in package:
        fail("Package.swift 引入了外部依赖（应为零第三方依赖）")
    else:
        ok("Package.swift 无第三方依赖")
    if ".macOS(.v14)" in package:
        ok("Package.swift 部署目标为 macOS 14")
    else:
        fail("Package.swift 部署目标不是 .macOS(.v14)")
    for required in ["ShengCompanionKit", "Resources", "ShengCompanionTests"]:
        if required not in package:
            fail(f"Package.swift 缺少 {required} 配置")

    plist_path = APP_DIR / "packaging/Info.plist"
    try:
        with plist_path.open("rb") as fh:
            info = plistlib.load(fh)
    except Exception as exc:  # noqa: BLE001
        fail(f"Info.plist 解析失败：{exc}")
        return
    expect = {
        "CFBundleExecutable": "ShengCompanion",
        "CFBundleIdentifier": "com.unixnu.sheng-companion",
        "LSMinimumSystemVersion": "14.0",
        "CFBundlePackageType": "APPL",
    }
    for key, value in expect.items():
        if info.get(key) != value:
            fail(f"Info.plist {key} 应为 {value!r}，实际为 {info.get(key)!r}")
    if not info.get("NSLocalNetworkUsageDescription"):
        fail("Info.plist 缺少 NSLocalNetworkUsageDescription")
    if "LSArchitecturePriority" not in info or "arm64" not in info.get("LSArchitecturePriority", []):
        fail("Info.plist 缺少 arm64 架构优先级声明")
    if not failures or all("Info.plist" not in f for f in failures):
        ok("Info.plist 解析及关键字段检查通过")


def check_workflow() -> None:
    workflow_path = REPO_ROOT / ".github/workflows/sheng-companion.yml"
    text = workflow_path.read_text(encoding="utf-8")
    try:
        import yaml  # type: ignore

        data = yaml.safe_load(text)
    except Exception as exc:  # noqa: BLE001
        fail(f"workflow YAML 解析失败：{exc}")
        return
    if not isinstance(data, dict):
        fail("workflow YAML 顶层不是映射")
        return
    on_block = data.get("on", data.get(True))
    if not isinstance(on_block, dict):
        fail("workflow 缺少 on 触发器")
    else:
        push = on_block.get("push") or {}
        paths = push.get("paths") or []
        if "apps/sheng-companion/**" not in paths:
            fail("workflow push.paths 未包含 apps/sheng-companion/**")
        if "workflow_dispatch" not in on_block and not on_block.get("workflow_dispatch"):
            warn("workflow 未配置 workflow_dispatch")
    job = (data.get("jobs") or {}).get("build") or {}
    if job.get("runs-on") != "macos-26":
        fail(f"workflow runs-on 应为 macos-26，实际为 {job.get('runs-on')!r}")
    defaults = job.get("defaults") or {}
    run_defaults = defaults.get("run") or {}
    if run_defaults.get("working-directory") != "apps/sheng-companion":
        fail("workflow defaults.run.working-directory 应为 apps/sheng-companion")
    steps = job.get("steps") or []
    runs = "\n".join(str(step.get("run", "")) for step in steps)
    if "swift test" not in runs:
        fail("workflow 未运行 swift test")
    if "scripts/build-app.sh" not in runs:
        fail("workflow 未调用 scripts/build-app.sh")
    uploads = [step for step in steps if str(step.get("uses", "")).startswith("actions/upload-artifact")]
    if not uploads:
        fail("workflow 缺少 actions/upload-artifact")
    else:
        upload_path = str((uploads[0].get("with") or {}).get("path", ""))
        if "ShengCompanion-macos-arm64.zip" not in upload_path:
            fail("workflow 上传路径未包含 ShengCompanion-macos-arm64.zip")
    if not [f for f in failures if "workflow" in f or "swift test" in f or "upload" in f or "runs-on" in f]:
        ok("workflow YAML 可解析，macos-26 / swift test / artifact 路径检查通过")


def check_build_script() -> None:
    script = (APP_DIR / "scripts/build-app.sh").read_text(encoding="utf-8")
    for token in ["--arch arm64", "codesign", "ditto", "Contents/Resources", "Info.plist", "swift build", "index.html"]:
        if token not in script:
            fail(f"build-app.sh 缺少关键字：{token}")
    if "arm64" in script and "swift build" in script and "ditto" in script:
        ok("build-app.sh 静态关键字检查通过（arm64 / 资源 bundle / ad-hoc 签名 / zip）")
    sh = shutil.which("sh")
    if sh:
        result = subprocess.run([sh, "-n", str(APP_DIR / "scripts/build-app.sh")], capture_output=True, text=True)
        if result.returncode == 0:
            ok("sh -n scripts/build-app.sh 语法通过")
        else:
            fail(f"sh -n build-app.sh 失败：{result.stderr.strip()}")
    else:
        warn("未找到 sh，跳过 build-app.sh 的 sh -n（可在 WSL/Git Bash 中执行）")


def check_html() -> None:
    html_path = KIT / "Resources/index.html"
    html = html_path.read_text(encoding="utf-8")
    for token in ["/api/files", "/api/upload", "/download", "zh-CN", "Sheng 伴侣"]:
        if token not in html:
            fail(f"index.html 缺少关键内容：{token}")
    external = re.findall(r"(?:src|href)\s*=\s*[\"']https?://", html, flags=re.I)
    if external:
        fail(f"index.html 含外部资源链接（应离线自包含）：{len(external)} 处")
    script_match = re.search(r"<script>(.*?)</script>", html, flags=re.S)
    if not script_match:
        fail("index.html 未找到内联脚本")
        return
    node = shutil.which("node")
    if node:
        with tempfile.NamedTemporaryFile("w", suffix=".js", encoding="utf-8", delete=False) as tmp:
            tmp.write(script_match.group(1))
            tmp_path = Path(tmp.name)
        try:
            result = subprocess.run([node, "--check", str(tmp_path)], capture_output=True, text=True)
            if result.returncode == 0:
                ok("index.html 内联 JS 通过 node --check 语法检查，且无外部链接")
            else:
                fail(f"index.html JS 语法错误：{result.stderr.strip()[:500]}")
        finally:
            tmp_path.unlink(missing_ok=True)
    else:
        warn("未找到 node，跳过 index.html JS 语法检查")
    if re.search(r"(?:src|href)\s*=\s*[\"']https?://", html):
        fail("index.html 仍有外链")


def collect_repo_text() -> str:
    chunks: list[str] = []
    exts = {".toml", ".md", ".cpp", ".c", ".h", ".hpp", ".py", ".sh", ".txt", ".json", ".plist", ".mk", ".yml", ".yaml"}
    roots: list[Path] = []
    for name in ["board.toml", "porting.toml", "README.md", "README.zh-CN.md"]:
        p = REPO_ROOT / name
        if p.is_file():
            roots.append(p)
    for name in ["package", "scripts", "reports", "configs", "drivers"]:
        p = REPO_ROOT / name
        if p.is_dir():
            roots.append(p)
    if CORE_REPO.is_dir():
        for name in ["docs", "package"]:
            p = CORE_REPO / name
            if p.is_dir():
                roots.append(p)
    seen: set[Path] = set()
    for root in roots:
        iterator = [root] if root.is_file() else root.rglob("*")
        for path in iterator:
            if path in seen or not path.is_file():
                continue
            seen.add(path)
            if path.suffix.lower() not in exts:
                continue
            try:
                if path.stat().st_size > 8 * 1024 * 1024:
                    continue
                chunks.append(path.read_text(encoding="utf-8", errors="ignore"))
            except OSError:
                continue
    return "\n".join(chunks)


def check_catalog_against_repo() -> None:
    catalog = (KIT / "GraphicsCatalog.swift").read_text(encoding="utf-8")
    arg_keys = re.findall(r'argumentKey:\s*"([^"]+)"', catalog)
    env_keys = re.findall(r'environmentKey:\s*"([^"]+)"', catalog)
    if len(arg_keys) < 20:
        fail(f"参数目录数量异常：{len(arg_keys)}")
        return
    if len(set(arg_keys)) != len(arg_keys):
        fail("参数目录存在重复 argumentKey")
    corpus = collect_repo_text()
    if not corpus:
        warn("未找到仓库文本语料，跳过参数证据校验")
        return
    missing: list[str] = []
    for key in arg_keys + env_keys:
        pattern = rf"(?<![A-Za-z0-9_-]){re.escape(key)}(?![A-Za-z0-9_-])"
        if not re.search(pattern, corpus):
            missing.append(key)
    if missing:
        fail(f"以下参数在仓库中找不到证据（可能编造或拼写错误）：{missing}")
    else:
        ok(f"参数目录的 {len(arg_keys)} 个启动参数 + {len(env_keys)} 个环境变量均能在仓库源码/文档中找到证据")
    readme = (APP_DIR / "README.md").read_text(encoding="utf-8")
    match = re.search(r"目录包含\s*(\d+)\s*个启动参数", readme)
    if match and int(match.group(1)) != len(arg_keys):
        fail(f"README 写的启动参数数量（{match.group(1)}）与代码（{len(arg_keys)}）不一致")
    else:
        ok(f"README 启动参数数量与代码一致：{len(arg_keys)} 个")


def check_safety() -> None:
    service_files = [
        "ProcessRunner.swift",
        "AppLog.swift",
        "FileShareServer.swift",
        "MetricsCollector.swift",
        "GraphicsService.swift",
        "SharedPath.swift",
    ]
    bad_patterns = [r"\bsudo\b", r"\bfastboot\b", r"\bset_active\b", r"\berase\b", r"rm\s+-rf"]
    problems: list[str] = []
    for name in service_files:
        text = (KIT / name).read_text(encoding="utf-8")
        for pattern in bad_patterns:
            if re.search(pattern, text):
                problems.append(f"{name}: 命中 {pattern}")
    if problems:
        fail("服务/采集代码中出现高风险命令：\n  " + "\n  ".join(problems))
    else:
        ok("服务/采集代码未发现 sudo / fastboot / erase / set_active / rm -rf")

    app_main = (SOURCES / "ShengCompanion/ShengCompanionApp.swift").read_text(encoding="utf-8")
    for token in ["keyboardShortcut", "CommandMenu", "WindowGroup"]:
        if token not in app_main:
            fail(f"ShengCompanionApp.swift 缺少原生交互配置：{token}")
    if all(token in app_main for token in ["keyboardShortcut", "CommandMenu", "WindowGroup"]):
        ok("原生菜单/快捷键/窗口配置存在（CommandMenu + ⌘1/2/3/⌘R）")

    server_text = (KIT / "FileShareServer.swift").read_text(encoding="utf-8")
    server_problems: list[str] = []
    if "Bundle.module" in server_text:
        server_problems.append("仍引用 Bundle.module（资源缺失会 fatalError）")
    if "import Network" in server_text or "NWListener" in server_text or "NWConnection(" in server_text:
        server_problems.append("仍使用 Network.framework（0.2.0 应改为 POSIX socket）")
    posix_tokens = ["Darwin.socket", "Darwin.bind", "Darwin.listen", "Darwin.accept", "DispatchSource.makeReadSource"]
    missing_posix = [token for token in posix_tokens if token not in server_text]
    if missing_posix:
        server_problems.append(f"缺少 POSIX socket 关键调用：{missing_posix}")
    if server_problems:
        fail("FileShareServer.swift 检查失败：" + "；".join(server_problems))
    else:
        ok("FileShareServer 使用 POSIX socket，且不再引用 Bundle.module / Network.framework")


def check_readme() -> None:
    readme = (APP_DIR / "README.md").read_text(encoding="utf-8")
    required = [
        "文件互传", "设备信息和性能", "图形驱动参数", "GitHub Actions",
        "macos-26", "未签名", "Windows", "NSLocalNetworkUsageDescription",
        "xattr -dr com.apple.quarantine", "待真机确认", "只读",
    ]
    missing = [item for item in required if item not in readme]
    if missing:
        fail(f"README 缺少必要说明：{missing}")
    else:
        ok("README 包含模块、构建、安装、未决点与中文使用说明")
    if "ShengCompanion-macos-arm64.zip" not in readme:
        fail("README 未说明下载产物名称")


def main() -> int:
    print(f"应用目录：{APP_DIR}")
    print(f"目标仓库：{REPO_ROOT}（核心仓库：{CORE_REPO}）\n")
    check_required_files()
    check_swift_balance()
    check_package_and_plist()
    check_workflow()
    check_build_script()
    check_html()
    check_catalog_against_repo()
    check_safety()
    check_readme()
    print("\n================ 结果 ================")
    print(f"通过：{len(passes)} 项，警告：{len(warnings)} 项，失败：{len(failures)} 项")
    for item in warnings:
        print(f"  WARN: {item}")
    for item in failures:
        print(f"  FAIL: {item}")
    print("说明：本脚本只做静态检查；Swift 编译与 XCTest 需由 GitHub Actions 的 macos-26 运行器执行。")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
import SwiftUI
import AppKit

@MainActor
struct FileShareView: View {
    @ObservedObject var model: FileShareViewModel
    @State private var folderDraft: String = ""
    @State private var portDraft: String = "8787"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let message = failedMessage {
                    ErrorBanner(message: message)
                }
                serverCard
                addressesCard
                sharedFolderCard
                windowsGuideCard
            }
            .padding(20)
        }
        .onAppear {
            folderDraft = model.settings.sharedFolderPath
            portDraft = String(model.settings.port)
            model.refreshAddresses()
            model.reloadSharedEntries()
        }
        .onChange(of: model.settings.sharedFolderPath) { _, newValue in
            folderDraft = newValue
        }
        .onChange(of: model.settings.port) { _, newValue in
            let trimmed = portDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if Int(trimmed) != Int(newValue) {
                portDraft = String(newValue)
            }
        }
        .onReceive(Timer.publish(every: 4, on: .main, in: .common).autoconnect()) { _ in
            model.refreshAddresses()
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("文件互传")
                    .font(.system(size: 24, weight: .semibold))
                Text("在平板上启动局域网文件服务，Windows 电脑直接用浏览器上传、下载文件。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            PillBadge(text: statusText, color: statusColor)
        }
    }

    private var statusColor: Color {
        switch model.serverState {
        case .running: return .green
        case .starting: return .orange
        case .failed: return .red
        case .stopped: return .secondary
        }
    }

    private var statusText: String {
        switch model.serverState {
        case .running(let port): return "运行中 · 端口 \(port)"
        case .starting: return "启动中…"
        case .failed: return "启动失败"
        case .stopped: return "未开启"
        }
    }

    private var failedMessage: String? {
        if case .failed(let message) = model.serverState {
            return message
        }
        return nil
    }

    private var runningPort: UInt16? {
        if case .running(let port) = model.serverState {
            return port
        }
        return nil
    }

    private var serverCard: some View {
        Card(title: "文件服务", systemImage: "network") {
            HStack(spacing: 10) {
                Button {
                    if applyPort() {
                        model.toggleServer()
                    }
                } label: {
                    Label(model.isRunning || model.isStarting ? "停止服务" : "启动服务",
                          systemImage: model.isRunning || model.isStarting ? "stop.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    if applyPort() {
                        model.restartServer()
                    }
                } label: {
                    Label("重启服务", systemImage: "arrow.clockwise")
                }
                .controlSize(.large)
                .disabled(!model.isRunning && !model.isStarting)

                Spacer()

                if model.isStarting {
                    ProgressView().controlSize(.small)
                }
            }

            Divider()

            HStack(spacing: 14) {
                Text("监听端口")
                    .foregroundStyle(.secondary)
                TextField("端口", text: $portDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 84)
                    .onSubmit { _ = applyPort() }
                Button("应用端口") { _ = applyPort() }
                    .controlSize(.small)

                Text("访问口令（可选）")
                    .foregroundStyle(.secondary)
                TextField("留空表示局域网内免口令", text: $model.settings.accessCode)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
            }
            .font(.callout)

            if let runningPort, let draftPort = Int(portDraft.trimmingCharacters(in: .whitespacesAndNewlines)), draftPort != Int(runningPort) {
                Label("端口输入为 \(draftPort)，当前仍在监听 \(runningPort)；点击“应用端口”并重启服务后生效。",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if !model.settings.accessCode.isEmpty {
                Text("已启用访问口令：请把下方带 ?k=… 的完整链接发给 Windows 浏览器；修改口令后立即生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: 8) {
                Text("共享文件夹")
                    .foregroundStyle(.secondary)
                TextField("共享文件夹路径", text: $folderDraft)
                    .textFieldStyle(.roundedBorder)
                Button("应用") {
                    let trimmed = folderDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        folderDraft = model.settings.sharedFolderPath
                    } else {
                        model.settings.sharedFolderPath = (trimmed as NSString).expandingTildeInPath
                    }
                }
                Button("选择…") { chooseFolder() }
                Button("在访达中显示") { model.revealSharedFolder() }
            }
            .font(.callout)

            Label("安全提示：服务为局域网 HTTP，默认无加密；仅在可信网络开启，不用时请停止服务。", systemImage: "lock.shield")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if !model.notice.isEmpty {
                Text(model.notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    @discardableResult
    private func applyPort() -> Bool {
        let trimmed = portDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed), (1...65535).contains(value) else {
            model.reportInvalidPort(trimmed)
            return false
        }
        model.setPort(value)
        portDraft = String(model.settings.port)
        return true
    }

    private var localPreviewURL: String {
        let code = model.settings.accessCode.trimmingCharacters(in: .whitespacesAndNewlines)
        var url = "http://127.0.0.1:\(model.settings.port)/"
        if !code.isEmpty {
            let encoded = code.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics) ?? code
            url += "?k=\(encoded)"
        }
        return url
    }

    private var addressesCard: some View {
        Card(title: "Windows 访问地址", systemImage: "link") {
            if model.addresses.isEmpty {
                Label("未发现局域网 IPv4 地址。请确认平板已连接 Wi-Fi 或 USB 有线网卡。", systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                    .font(.callout)
            } else {
                ForEach(model.addresses) { address in
                    HStack(alignment: .center, spacing: 10) {
                        Text(address.interface)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .leading)
                        Text(model.browserURL(for: address))
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(2)
                        Spacer(minLength: 8)
                        Button("复制") {
                            model.copy(model.browserURL(for: address))
                        }
                        .controlSize(.small)
                        Button("本机打开") {
                            model.openInBrowser(model.browserURL(for: address))
                        }
                        .controlSize(.small)
                    }
                }
            }
            Divider()
            HStack {
                Text("本机预览")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(localPreviewURL)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                Spacer()
                Button("复制") { model.copy(localPreviewURL) }.controlSize(.small)
                Button("在 Safari 打开") { model.openInBrowser(localPreviewURL) }.controlSize(.small)
            }
            Text("同一局域网内的 Windows 电脑请使用上面带 IP 的地址；127.0.0.1 只能在这台平板本机打开。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var sharedFolderCard: some View {
        Card(title: "共享文件夹内容", systemImage: "folder") {
            HStack {
                Text(model.sharedFolderURL.path)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("刷新") { model.reloadSharedEntries() }.controlSize(.small)
            }
            if model.sharedEntries.isEmpty {
                Text("共享文件夹目前为空。Windows 浏览器上传的文件会出现在这里，也可以在访达里直接放入文件供 Windows 下载。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.sharedEntries.prefix(60)) { entry in
                        HStack(spacing: 8) {
                            Image(systemName: entry.isDirectory ? "folder.fill" : "doc.fill")
                                .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                                .frame(width: 18)
                            Text(entry.name)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if !entry.isDirectory {
                                Text(Formatters.formatBytes(UInt64(max(0, entry.size))))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("文件夹")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if model.sharedEntries.count > 60 {
                        Text("另有 \(model.sharedEntries.count - 60) 项，完整列表请在访达或 Windows 网页中查看。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var windowsGuideCard: some View {
        Card(title: "Windows 端怎么用（不需要安装软件）", systemImage: "desktopcomputer") {
            VStack(alignment: .leading, spacing: 6) {
                guideLine("1", "让 Windows 电脑与平板连接同一个 Wi-Fi / 路由器（或通过 USB-C 有线网卡接入同一局域网）。")
                guideLine("2", "在平板保持本页“文件服务”为“运行中”，并复制上方 Windows 访问地址。")
                guideLine("3", "在 Windows 打开 Edge 或 Chrome，地址栏粘贴该地址并回车，即可看到共享文件夹。")
                guideLine("4", "上传：把文件拖到网页的虚线区域，或点“选择文件上传”（可多选）。下载：直接点击网页里的文件名。")
                guideLine("5", "网页打不开时：确认 IP 在同一网段；在平板“系统设置 → 网络 → 防火墙”允许“Sheng 伴侣”接受传入连接；或换一个端口（如 8788）重启服务。")
            }
            .font(.callout)
            Text("PowerShell 命令行上传示例：")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            Text("curl.exe -T \"D:\\要传的文件.zip\" \"http://平板IP:端口/api/upload?path=&name=file.zip\"")
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
        }
    }

    private func guideLine(_ index: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(index)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tint)
                .frame(width: 14)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择共享文件夹"
        panel.message = "Windows 浏览器将可以上传、下载这个文件夹里的文件。"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = model.sharedFolderURL
        if panel.runModal() == .OK, let url = panel.url {
            model.chooseSharedFolder(url)
        }
    }
}
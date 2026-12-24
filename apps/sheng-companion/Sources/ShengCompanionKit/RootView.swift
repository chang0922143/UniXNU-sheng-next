import SwiftUI

@MainActor
public struct RootView: View {
    @StateObject private var fileShare = FileShareViewModel()
    @StateObject private var device = DeviceViewModel()
    @StateObject private var graphics = GraphicsViewModel()
    @State private var selectedModule: AppModule = .transfer

    public init() {}

    public var body: some View {
        NavigationSplitView {
            List(selection: Binding<AppModule?>(
                get: { selectedModule },
                set: { if let value = $0 { selectedModule = value } }
            )) {
                Section("功能") {
                    ForEach(AppModule.allCases) { module in
                        HStack(alignment: .center, spacing: 10) {
                            Image(systemName: module.symbol)
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.tint)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(module.title).font(.body)
                                Text(module.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 3)
                        .tag(module)
                    }
                }

                Section("运行方式") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("本机运行 · 局域网互传")
                            .font(.caption.weight(.medium))
                        Text("应用运行在 sheng 平板的 macOS 上；Windows 电脑用浏览器连接本应用即可互传文件。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 210, ideal: 235, max: 260)
            .safeAreaInset(edge: .bottom) {
                sidebarFooter
            }
        } detail: {
            Group {
                switch selectedModule {
                case .transfer:
                    FileShareView(model: fileShare)
                case .device:
                    DeviceView(model: device)
                case .graphics:
                    GraphicsView(model: graphics)
                }
            }
            .frame(minWidth: 760, minHeight: 560)
        }
        .frame(minWidth: 1000, minHeight: 640)
        .onReceive(NotificationCenter.default.publisher(for: .shengSelectModule)) { note in
            if let raw = note.object as? String, let module = AppModule(rawValue: raw) {
                selectedModule = module
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .shengRefresh)) { _ in
            switch selectedModule {
            case .transfer:
                fileShare.refreshAddresses()
                fileShare.reloadSharedEntries()
            case .device:
                device.refresh(includeStatic: true)
            case .graphics:
                graphics.refresh()
            }
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 5) {
            Divider()
            HStack(spacing: 6) {
                Circle()
                    .fill(serverStatusColor)
                    .frame(width: 7, height: 7)
                Text(serverStatusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text("Sheng 伴侣 0.2.0 · arm64")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .padding(.top, 4)
    }

    private var serverStatusColor: Color {
        switch fileShare.serverState {
        case .running: return .green
        case .starting: return .orange
        case .failed: return .red
        case .stopped: return .secondary
        }
    }

    private var serverStatusText: String {
        switch fileShare.serverState {
        case .running(let port): return "文件服务运行中 :\(port)"
        case .starting: return "文件服务启动中…"
        case .failed: return "文件服务启动失败"
        case .stopped: return "文件服务未开启"
        }
    }
}
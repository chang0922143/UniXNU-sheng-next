import SwiftUI
import AppKit

@MainActor
struct GraphicsView: View {
    @ObservedObject var model: GraphicsViewModel
    @State private var query: String = ""
    @State private var categoryFilter: GraphicsCategory?
    @State private var showDraftSheet = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let errorMessage = model.errorMessage {
                    ErrorBanner(message: errorMessage)
                }
                currentStateCard
                catalogSection
                environmentCard
                readOnlyFactsCard
                applyGuideCard
            }
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            draftBar
        }
        .onAppear {
            if model.inspection == nil && !model.isLoading {
                model.refresh()
            }
        }
        .sheet(isPresented: $showDraftSheet) {
            DraftSheet(model: model)
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("图形驱动参数")
                    .font(.system(size: 24, weight: .semibold))
                Text("查看 GPU / 显示 / 视频相关的真实内核启动参数与只读诊断，并在本机生成修改草稿。本页不会直接写入设备。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            HStack(spacing: 10) {
                if model.isLoading {
                    ProgressView().controlSize(.small)
                }
                Button {
                    model.refresh()
                } label: {
                    Label("刷新读取", systemImage: "arrow.clockwise")
                }
                .disabled(model.isLoading)
            }
        }
    }

    private var currentStateCard: some View {
        Card(title: "当前启动参数与图形诊断（只读）", systemImage: "waveform.path.ecg") {
            if model.isLoading && model.inspection == nil {
                ProgressView("正在读取当前启动参数…")
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let inspection = model.inspection {
                if let bootArgs = inspection.bootArgs, !bootArgs.isEmpty {
                    ScrollView {
                        Text(bootArgs)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(maxHeight: 90)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                    Text("来源：\(inspection.bootArgsSource) · \(BootArgsEditor.parseTokens(bootArgs).count) 项 · \(bootArgs.utf8.count) 字节")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label("未能读取当前启动参数", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                    Text("仍可编辑下方参数；此时生成的只是“仅包含改动项”的追加片段，需要追加到现有启动参数后生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ForEach(inspection.notes, id: \.self) { note in
                    Text("· \(note)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                if inspection.diagnostics.isEmpty {
                    Text("未导出 unixnu 图形诊断 sysctl（kern.unixnu_disp_diag / kern.unixnu_dp_status / hw.unixnu_dpu_ubwc_scanout / kern.unixnu_cpufreq 当前均为空）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("unixnu 图形诊断（只读 sysctl）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    ForEach(inspection.diagnostics) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(item.title)
                                    .font(.caption.weight(.medium))
                                Spacer()
                                Text(item.source)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .textSelection(.enabled)
                            }
                            Text(item.value)
                                .font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                    }
                }
                Text("读取时间：\(Formatters.formatTime(inspection.timestamp))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                Text("尚未读取。点击右上角“刷新读取”查看当前启动参数与诊断。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var filteredParameters: [GraphicsParameter] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return GraphicsCatalog.bootParameters.filter { parameter in
            let categoryOK = categoryFilter == nil || parameter.category == categoryFilter
            let searchOK = keyword.isEmpty ||
                parameter.title.lowercased().contains(keyword) ||
                parameter.argumentKey.lowercased().contains(keyword) ||
                parameter.summary.lowercased().contains(keyword)
            return categoryOK && searchOK
        }
    }

    private var catalogSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("参数目录")
                    .font(.title3.weight(.semibold))
                Text("共 \(GraphicsCatalog.bootParameters.count) 项 · 当前显示 \(filteredParameters.count) 项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            HStack(spacing: 10) {
                TextField("搜索参数名、键名或说明", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)
                Picker("分类", selection: $categoryFilter) {
                    Text("全部").tag(GraphicsCategory?.none)
                    ForEach(GraphicsCategory.allCases) { category in
                        Text(category.rawValue).tag(Optional(category))
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 300)
                Spacer()
            }
            if filteredParameters.isEmpty {
                Text("没有匹配的参数，请清空搜索或切换分类。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(filteredParameters) { parameter in
                        GraphicsParameterRow(model: model, parameter: parameter)
                    }
                }
            }
        }
    }

    private var environmentCard: some View {
        Card(title: "NativeMetal 进程环境变量（只读，未接入自动设置）", systemImage: "terminal") {
            Text("这些是进程环境变量，不是 boot-args；只能在启动对应 App 时手动注入（例如终端里临时 export）。本应用仅展示仓库记录的默认值与含义。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(GraphicsCatalog.environmentParameters) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.environmentKey)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                            PillBadge(text: "默认 \(item.defaultValue)", color: .secondary)
                        }
                        Text(item.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("来源：\(item.source)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }

    private var readOnlyFactsCard: some View {
        Card(title: "只读说明 / 尚未接入的项", systemImage: "info.circle") {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(GraphicsCatalog.readOnlyFacts) { fact in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(fact.title)
                                .font(.callout.weight(.semibold))
                            Text(fact.value)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        Text(fact.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        Text("来源：\(fact.source)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    if fact.id != GraphicsCatalog.readOnlyFacts.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    private var applyGuideCard: some View {
        Card(title: "如何应用草稿（当前未接入自动写入）", systemImage: "hammer") {
            VStack(alignment: .leading, spacing: 6) {
                guideLine("1", "本页只读取参数并生成草稿；不会修改设备、NVRAM 或 boot.img，也不会自动重启。")
                guideLine("2", "在主机 UniXNU 仓库用 ./unixnu payload --kernel-arg … 与 ./unixnu bootimg 重新打包 boot；或修改 board.toml 对应 OS profile 的 kernel_args 后重新构建。")
                guideLine("3", "通过 fastboot boot / fastboot flash 写入新 boot，重启后生效；启动参数总长度约 1000 字节上限（本页会实时检查）。")
                guideLine("4", "一次只改一项并记录基线；如出现黑屏/无 GPU/Metal 不可用，回退到上一个 known-good boot。")
            }
            .font(.callout)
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

    private var draftBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "pencil.and.list.clipboard")
                .foregroundStyle(.secondary)
            if let draft = model.draft {
                Text("已修改 \(model.draftValues.count) 项 · \(draft.byteCount) 字节\(draft.isPartial ? "（追加片段）" : "（完整参数）")")
                    .font(.callout)
            } else if let draftError = model.draftError {
                Text(draftError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else {
                Text("草稿：在下方参数列表中选择或填写需要改动的项")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if !model.notice.isEmpty {
                Text(model.notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Button("预览草稿") { showDraftSheet = true }
                .disabled(model.draft == nil)
            Button("复制") { model.copyDraft() }
                .disabled(model.draft == nil)
            Button("导出…") { exportDraft() }
                .disabled(model.draft == nil)
            Button("清空修改") { model.clearAll() }
                .disabled(model.draftValues.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func exportDraft() {
        let panel = NSSavePanel()
        panel.title = "导出启动参数草稿"
        panel.message = "仅导出文本文件；不会写入设备或 boot.img。"
        panel.nameFieldStringValue = "sheng-boot-args.txt"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            model.exportDraft(to: url)
        }
    }
}

@MainActor
private struct GraphicsParameterRow: View {
    @ObservedObject var model: GraphicsViewModel
    let parameter: GraphicsParameter

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(parameter.title)
                    .font(.headline)
                Text(parameter.argumentKey)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Spacer()
                if model.draftValues[parameter.argumentKey] != nil {
                    PillBadge(text: "已修改", color: .accentColor)
                }
                SafetyBadge(safety: parameter.safety)
            }
            Text(parameter.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .top, spacing: 14) {
                Text("默认：\(parameter.referenceDefault)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("仓库配置：\(parameter.profileValue)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                control
                if let error = model.valueError(for: parameter) {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Spacer(minLength: 8)
                if model.draftValues[parameter.argumentKey] != nil {
                    Button("还原") { model.reset(parameter) }
                        .controlSize(.small)
                }
            }

            Text(parameter.applyNote)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("来源：\(parameter.source)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(strokeColor, lineWidth: 1)
        )
    }

    private var strokeColor: Color {
        if model.draftValues[parameter.argumentKey] != nil {
            return Color.accentColor.opacity(0.6)
        }
        return Color(nsColor: .separatorColor).opacity(0.35)
    }

    @ViewBuilder
    private var control: some View {
        if let options = parameter.options {
            Picker("", selection: Binding<String>(
                get: { model.draftValues[parameter.argumentKey] ?? "" },
                set: { model.setValue($0, for: parameter) }
            )) {
                Text("不改动（参考 \(parameter.referenceDefault)）").tag("")
                ForEach(options, id: \.self) { option in
                    Text(option).tag(option)
                }
            }
            .labelsHidden()
            .frame(width: 230)
        } else {
            TextField(parameter.placeholder, text: Binding<String>(
                get: { model.draftValues[parameter.argumentKey] ?? "" },
                set: { model.setValue($0, for: parameter) }
            ))
            .textFieldStyle(.roundedBorder)
            .frame(width: 230)
        }
    }
}

@MainActor
private struct DraftSheet: View {
    @ObservedObject var model: GraphicsViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启动参数草稿")
                        .font(.headline)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if let draft = model.draft, draft.isPartial {
                Label("当前无法读取完整启动参数：以下只是追加片段，请把它追加到现有 boot-args 后面。", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            ScrollView {
                Text(model.draft?.text ?? "")
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor).opacity(0.4)))

            HStack {
                Text("仅草稿：不会修改设备、NVRAM 或 boot.img。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if !model.notice.isEmpty {
                    Text(model.notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Button("复制") { model.copyDraft() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
            }
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 380)
    }

    private var subtitle: String {
        guard let draft = model.draft else { return "尚未修改任何参数" }
        let mode = draft.isPartial ? "追加片段" : "完整启动参数"
        return "\(mode) · \(draft.overrideKeys.count) 项修改 · \(draft.byteCount) / \(BootArgsEditor.maxBytes) 字节"
    }
}
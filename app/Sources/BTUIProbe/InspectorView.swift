import SwiftUI
import Charts

private enum PropertyTab: String, CaseIterable, Identifiable {
    case general = "普通"
    case trackers = "Tracker"
    case peers = "用户"
    case httpSources = "HTTP 源"
    case content = "内容"
    case speed = "速度"

    var id: String { rawValue }
}

struct InspectorView: View {
    @Environment(Store.self) private var store
    @State private var tab: PropertyTab = ProcessInfo.processInfo.environment["TORRENT_TAB"] == "content" ? .content : .general

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            Picker("属性", selection: $tab) {
                ForEach(PropertyTab.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(store.selectedSnapshot == nil)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.bar)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let t = store.selectedSnapshot {
            switch tab {
            case .general:
                generalTab(t)
            case .trackers:
                ContentUnavailableView(
                    "Tracker",
                    systemImage: "network",
                    description: Text("当前引擎接口暂未提供 Tracker 明细。")
                )
            case .peers:
                peersTab(t)
            case .httpSources:
                ContentUnavailableView(
                    "HTTP 源",
                    systemImage: "globe",
                    description: Text("当前引擎接口暂未提供 HTTP 源列表。")
                )
            case .content:
                ContentTabView(torrent: t)
            case .speed:
                SpeedTabView()
            }
        } else {
            ContentUnavailableView(
                "未选择任务",
                systemImage: "doc.text.magnifyingglass",
                description: Text("在传输列表中选中一个任务查看属性")
            )
        }
    }

    // MARK: 普通

    private func generalTab(_ t: Torrent) -> some View {
        VStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(t.name)
                        .font(.headline)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(t.status.tint)
                            .frame(width: 6, height: 6)
                        Text(t.status.title)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 10) {
                    ProgressView(value: min(max(t.progress, 0), 1))
                        .progressViewStyle(.linear)
                        .tint(t.progress >= 1 || t.status == .seeding ? .green : t.status.tint)
                    Text(Fmt.percent(t.progress))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            HStack(alignment: .top, spacing: 0) {
                Form {
                    Section("传输") {
                        compactField("有效时间", elapsedText(since: t.addedAt))
                        compactField("剩余时间", t.status == .seeding ? "∞" : (t.eta.map(Fmt.eta) ?? "—"))
                        compactField("连接", "\(t.seeds + t.peers)")
                        compactField("下载速度", Fmt.rate(t.downRate))
                        compactField("上传速度", Fmt.rate(t.upRate))
                        compactField("已下载", Fmt.size(Int64(Double(t.size) * t.progress)))
                        compactField("已上传", Fmt.size(Int64(t.uploaded)))
                        compactField("做种数", "\(t.seeds)")
                        compactField("用户", "\(t.peers)")
                        compactField("下载限制", "∞")
                        compactField("上传限制", "∞")
                        compactField("比率", Fmt.ratio(t.ratio))
                    }
                }
                .formStyle(.grouped)
                .font(.callout)
                .environment(\.defaultMinListRowHeight, 18)

                Form {
                    Section("信息") {
                        compactField("总大小", Fmt.size(t.size))
                        compactField("添加于", t.addedAt.formatted(date: .abbreviated, time: .shortened))
                        compactField("信息哈希 v1", t.infoHash.isEmpty ? "—" : t.infoHash)
                        compactField("信息哈希 v2", "—")
                        compactField("保存路径", t.savePath.isEmpty ? "—" : t.savePath)
                        compactField("分类", t.category)
                        compactField("标签", t.tags.isEmpty ? "—" : t.tags.joined(separator: ", "))
                        compactField("私密", "—")
                    }
                }
                .formStyle(.grouped)
                .font(.callout)
                .environment(\.defaultMinListRowHeight, 18)
            }
        }
    }

    private func compactField(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value)
                .monospacedDigit()
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .truncationMode(.middle)
        }
        .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8))
    }

    private func peersTab(_ t: Torrent) -> some View {
        VStack(spacing: 0) {
            Form {
                Section("用户概况") {
                    LabeledContent("做种数") { Text("\(t.seeds)").monospacedDigit() }
                    LabeledContent("用户") { Text("\(t.peers)").monospacedDigit() }
                    LabeledContent("连接数") { Text("\(t.seeds + t.peers)").monospacedDigit() }
                }
            }
            .formStyle(.grouped)
            .frame(maxHeight: 150)

            ContentUnavailableView(
                "用户列表",
                systemImage: "person.2",
                description: Text("当前引擎接口仅提供数量，暂未提供用户明细。")
            )
        }
    }

    private func elapsedText(since date: Date) -> String {
        let s = max(0, Int(-date.timeIntervalSinceNow))
        let d = s / 86_400
        let h = (s % 86_400) / 3600
        let m = (s % 3600) / 60
        if d > 0 { return "\(d) 天 \(h) 小时" }
        if h > 0 { return "\(h) 小时 \(m) 分" }
        return "\(m) 分"
    }
}

// MARK: - 内容页

private struct ContentTabView: View {
    @Environment(Store.self) private var store
    let torrent: Torrent

    @State private var files: [EngineFile] = []
    @State private var included: Set<Int> = []
    @State private var loading = false
    @State private var applying = false
    @State private var filterText = ""
    @State private var errorText: String?

    private var visibleFiles: [EngineFile] {
        guard !filterText.isEmpty else { return files }
        return files.filter { $0.path.localizedCaseInsensitiveContains(filterText) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.mode == .engine {
                HStack(spacing: 8) {
                    Button("选择所有") {
                        apply(included: Set(files.map(\.index)))
                    }
                    .controlSize(.small)
                    .disabled(files.isEmpty || applying)

                    Button("全不选") {
                        apply(included: [])
                    }
                    .controlSize(.small)
                    .disabled(files.isEmpty || applying)

                    Spacer()

                    TextField("过滤文件…", text: $filterText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                        .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.bar)

                if let errorText {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("关闭") { self.errorText = nil }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.08))
                }
                Divider()
            }

            if store.mode != .engine {
                ContentUnavailableView("文件列表", systemImage: "doc",
                                       description: Text("演示数据不包含文件列表"))
            } else if loading {
                ProgressView("正在读取文件列表…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if files.isEmpty {
                ContentUnavailableView("文件列表", systemImage: "doc",
                                       description: Text(errorText ?? "正在解析种子元数据，稍后会显示文件列表"))
            } else {
                Table(visibleFiles) {
                    TableColumn("名称") { file in
                        HStack(spacing: 6) {
                            if files.count > 1 { Spacer().frame(width: 4) }
                            Button {
                                var next = included
                                if included.contains(file.index) { next.remove(file.index) } else { next.insert(file.index) }
                                if next.isEmpty {
                                    errorText = "至少要保留一个文件"
                                    return
                                }
                                apply(included: next)
                            } label: {
                                Image(systemName: included.contains(file.index) ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(included.contains(file.index) ? Color.accentColor : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(applying)
                            Image(systemName: "doc.fill")
                                .foregroundStyle(Color(nsColor: .systemBlue))
                            Text(file.path)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(file.path)
                        }
                    }
                    .width(min: 160, ideal: 260)

                    TableColumn("剩余") { _ in
                        Text("—").foregroundStyle(.secondary)
                    }
                    .width(56)

                    TableColumn("总大小") { file in
                        Text(Fmt.size(Int64(file.length))).monospacedDigit()
                    }
                    .width(76)

                    TableColumn("下载优先级") { _ in
                        Text("正常")
                    }
                    .width(76)

                    TableColumn("进度") { _ in
                        Text("—").foregroundStyle(.secondary)
                    }
                    .width(52)

                    TableColumn("可用性") { _ in
                        Text("N/A").foregroundStyle(.secondary)
                    }
                    .width(60)
                }
                .tableStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .task(id: torrent.id) {
            await loadFiles()
        }
    }

    private func apply(included next: Set<Int>) {
        guard !next.isEmpty else {
            errorText = "至少要保留一个文件"
            return
        }
        applying = true
        errorText = nil
        Task {
            let result = await store.setIncludedFiles(id: torrent.id, included: next.sorted())
            applying = false
            if let result {
                errorText = result
            } else {
                included = next
                await loadFiles()
            }
        }
    }

    private func loadFiles() async {
        guard store.mode == .engine else { return }
        loading = true
        files = await store.fetchFiles(id: torrent.id)
        included = Set(files.filter(\.included).map(\.index))
        loading = false
    }
}

// MARK: - 速度页

private struct SpeedTabView: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                legend(title: "下载", value: Fmt.rate(store.totals.downRate), color: .accentColor)
                legend(title: "上传", value: Fmt.rate(store.totals.upRate), color: .green)
            }

            Chart {
                ForEach(Array(store.speedsDown.enumerated()), id: \.offset) { index, value in
                    LineMark(
                        x: .value("采样", index),
                        y: .value("下载", value)
                    )
                    .foregroundStyle(by: .value("方向", "下载"))
                    .interpolationMethod(.monotone)
                }
                ForEach(Array(store.speedsUp.enumerated()), id: \.offset) { index, value in
                    LineMark(
                        x: .value("采样", index),
                        y: .value("上传", value)
                    )
                    .foregroundStyle(by: .value("方向", "上传"))
                    .interpolationMethod(.monotone)
                }
            }
            .chartForegroundStyleScale(["下载": Color.accentColor, "上传": Color.green])
            .chartLegend(position: .top, alignment: .leading)
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(Fmt.rate(v)).font(.caption2)
                        }
                    }
                    AxisGridLine()
                }
            }
            .chartXAxis(.hidden)
            .frame(height: 140)
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text("最近 \(max(store.speedsDown.count, store.speedsUp.count)) 个采样点")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .padding(12)
    }

    private func legend(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: "circle.fill")
                .font(.caption)
                .foregroundStyle(color)
            Text(value)
                .font(.headline.monospacedDigit())
        }
    }
}

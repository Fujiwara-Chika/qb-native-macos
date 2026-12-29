import SwiftUI

/// 「选择要下载的文件」——按 qBittorrent 的内容选择对话框来做的。
///
/// qb 的形态：一棵带三态复选框的树（文件夹可折叠、勾文件夹=勾整棵子树），
/// 表头两列「名称 / 大小」，左下角「全选 / 全不选」，右下角「取消 / 确定」，
/// 顶上还有一个按文件名过滤的输入框。
/// 少掉的只有 qb 的「进度」列——引擎目前不暴露单文件进度，与其编一个 0% 不如不显示。
struct FileSelectionView: View {
    let torrentID: Int64
    let torrentName: String
    @Environment(\.dismiss) private var dismiss

    @State private var files: [EngineFile] = []
    @State private var included: Set<Int> = []
    @State private var collapsed: Set<String> = []
    @State private var filterText = ""
    @State private var loading = true
    @State private var applying = false
    @State private var errorText: String?

    private var client: EngineClient? {
        let raw = ProcessInfo.processInfo.environment["TORRENT_ENGINE_URL"] ?? "http://127.0.0.1:8765"
        guard let base = URL(string: raw) else { return nil }
        return EngineClient(baseURL: base)
    }

    private var selectedBytes: UInt64 {
        files.filter { included.contains($0.index) }.reduce(0) { $0 + $1.length }
    }

    private var roots: [TreeNode] { TreeNode.build(files, rootName: torrentName) }

    private var rows: [TreeRowModel] {
        var out: [TreeRowModel] = []
        let needle = filterText.trimmingCharacters(in: .whitespaces)
        append(roots, depth: 0, needle: needle, forceShow: false, into: &out)
        return out
    }

    private func append(_ nodes: [TreeNode], depth: Int, needle: String,
                        forceShow: Bool, into out: inout [TreeRowModel]) {
        for node in nodes {
            let selfMatch = needle.isEmpty || node.name.localizedCaseInsensitiveContains(needle)
            let subtreeMatch = needle.isEmpty || node.subtreeMatches(needle)
            guard forceShow || subtreeMatch else { continue }

            let expanded = needle.isEmpty ? !collapsed.contains(node.path) : true
            out.append(TreeRowModel(node: node, depth: depth, expanded: expanded, state: state(of: node)))
            guard node.isFolder, expanded else { continue }
            append(node.children, depth: depth + 1, needle: needle,
                   forceShow: forceShow || selfMatch, into: &out)
        }
    }

    private func state(of node: TreeNode) -> Bool? {
        let indices = node.allIndices
        guard !indices.isEmpty else { return false }
        let on = indices.reduce(0) { $0 + (included.contains($1) ? 1 : 0) }
        if on == 0 { return false }
        if on == indices.count { return true }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            columnHeader
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 720, height: 560)
        .task { await load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 2) {
                Text(torrentName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text("选择要下载的文件 · 共 \(files.count) 个")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            // qb 的两个按钮在树的正上方左侧，过滤框在同一行右侧。
            HStack(spacing: 8) {
                Button("选择所有") { included = Set(files.map(\.index)) }
                    .disabled(loading || files.isEmpty)
                Button("全不选") { included = [] }
                    .disabled(loading || included.isEmpty)
                Spacer(minLength: 12)
                filterField
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var filterField: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            TextField("过滤文件…", text: $filterText)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .frame(width: 150)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: .separatorColor)))
    }

    private var columnHeader: some View {
        HStack(spacing: 0) {
            Text("名称")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.leading, 46)
            Spacer()
            Text("总大小")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 84, alignment: .trailing)
                .padding(.trailing, 18)
        }
        .padding(.vertical, 4)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.7))
    }

    private var content: some View {
        Group {
            if loading {
                ProgressView("读取文件列表…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorText {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            TreeRowView(
                                row: row,
                                band: index % 2 == 1,
                                onToggleCheck: { toggleCheck(row.node) },
                                onToggleExpand: { toggleExpand(row.node) }
                            )
                            .frame(height: 22)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Spacer()

            if applying { ProgressView().controlSize(.small) }

            Text("已选 \(included.count) 个 · \(Fmt.size(Int64(selectedBytes)))")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)

            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("确定") { Task { await apply() } }
                .keyboardShortcut(.defaultAction)
                .disabled(included.isEmpty || applying || loading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    // MARK: 动作

    private func toggleCheck(_ node: TreeNode) {
        if node.isFolder {
            let indices = node.allIndices
            if state(of: node) == true {
                indices.forEach { included.remove($0) }
            } else {
                indices.forEach { included.insert($0) }
            }
        } else if let idx = node.fileIndex {
            if included.contains(idx) { included.remove(idx) } else { included.insert(idx) }
        }
    }

    private func toggleExpand(_ node: TreeNode) {
        if collapsed.contains(node.path) {
            collapsed.remove(node.path)
        } else {
            collapsed.insert(node.path)
        }
    }

    private func load() async {
        guard let client else { return }
        do {
            let list = try await client.files(id: torrentID)
            // 引擎给的是种子里的原始顺序（常见是 11,02,03,...,01,12），按自然序排一下，
            // 只影响显示；回传时仍然用 file.index。
            files = list.files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            included = Set(files.filter(\.included).map(\.index))
            if included.isEmpty { included = Set(files.map(\.index)) }
            collapsed = []
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }

    private func apply() async {
        guard let client else { return }
        applying = true
        defer { applying = false }
        do {
            try await client.setFiles(id: torrentID, included: included.sorted())
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - 树模型

final class TreeNode: Identifiable {
    let name: String
    let path: String
    let file: EngineFile?
    var children: [TreeNode] = []

    init(name: String, path: String, file: EngineFile?) {
        self.name = name
        self.path = path
        self.file = file
    }

    var id: String { path }
    var isFolder: Bool { file == nil }
    var fileIndex: Int? { file?.index }
    var size: UInt64 { file?.length ?? children.reduce(0) { $0 + $1.size } }

    var allIndices: [Int] {
        if let file { return [file.index] }
        return children.flatMap(\.allIndices)
    }

    func subtreeMatches(_ needle: String) -> Bool {
        if name.localizedCaseInsensitiveContains(needle) { return true }
        return children.contains { $0.subtreeMatches(needle) }
    }

    static func build(_ files: [EngineFile], rootName: String) -> [TreeNode] {
        let virtual = TreeNode(name: "", path: "", file: nil)
        for file in files {
            let comps = file.components.isEmpty
                ? file.path.split(separator: "/").map(String.init)
                : file.components
            var cursor = virtual
            var walked: [String] = []
            for (i, comp) in comps.enumerated() {
                walked.append(comp)
                if i == comps.count - 1 {
                    cursor.children.append(TreeNode(name: comp, path: file.path, file: file))
                } else if let existing = cursor.children.first(where: {
                    $0.isFolder && $0.name == comp && $0.path == walked.joined(separator: "/")
                }) {
                    cursor = existing
                } else {
                    let folder = TreeNode(name: comp, path: walked.joined(separator: "/"), file: nil)
                    cursor.children.append(folder)
                    cursor = folder
                }
            }
        }
        sortDeep(virtual)
        // qb 的树顶上是种子本身这一行，它同时就是「全选」开关。
        // 但只有一个顶层文件夹时不再套一层，否则种子名会重复出现。
        if virtual.children.count > 1 {
            let root = TreeNode(name: rootName, path: "\u{0}root", file: nil)
            root.children = virtual.children
            return [root]
        }
        return virtual.children
    }

    private static func sortDeep(_ node: TreeNode) {
        node.children.sort { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        node.children.forEach(sortDeep)
    }
}

struct TreeRowModel: Identifiable {
    let node: TreeNode
    let depth: Int
    let expanded: Bool
    let state: Bool?
    var id: String { node.path }
}

// MARK: - 单行

private struct TreeRowView: View {
    let row: TreeRowModel
    let band: Bool
    let onToggleCheck: () -> Void
    let onToggleExpand: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Color.clear.frame(width: CGFloat(row.depth) * 14, height: 1)

            if row.node.isFolder {
                Button(action: onToggleExpand) {
                    Image(systemName: row.expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12, height: 12)
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 12, height: 1)
            }

            TriStateCheckbox(state: row.state, action: onToggleCheck)
                .frame(width: 14, height: 14)

            Image(systemName: icon)
                .font(.system(size: 10))
                .foregroundStyle(row.node.isFolder ? Color.accentColor.opacity(0.8) : .secondary)
                .frame(width: 13)

            Text(row.node.name)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 8)

            Text(Fmt.size(Int64(row.node.size)))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: 84, alignment: .trailing)
                .padding(.trailing, 18)
        }
        .padding(.leading, 12)
        .background(band ? Color(nsColor: .alternatingContentBackgroundColors[1]) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if row.node.isFolder { onToggleExpand() }
        }
    }

    private var icon: String {
        if row.node.isFolder { return row.expanded ? "folder.fill" : "folder" }
        let ext = (row.node.name as NSString).pathExtension.lowercased()
        if ["mkv", "mp4", "avi", "m4v", "ts", "mov", "webm"].contains(ext) { return "film" }
        if ["srt", "ass", "ssa", "sub", "idx"].contains(ext) { return "captions.bubble" }
        if ["flac", "mp3", "m4a", "aac", "wav"].contains(ext) { return "waveform" }
        if ["jpg", "jpeg", "png", "webp"].contains(ext) { return "photo" }
        if ["zip", "rar", "7z"].contains(ext) { return "archivebox" }
        return "doc"
    }
}

/// 真正的三态复选框。SwiftUI 的 Toggle 不支持 mixed，只有 NSButton 支持。
private struct TriStateCheckbox: NSViewRepresentable {
    let state: Bool?
    let action: () -> Void

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(checkboxWithTitle: "", target: context.coordinator,
                              action: #selector(Coordinator.tap))
        button.allowsMixedState = true
        button.controlSize = .small
        button.refusesFirstResponder = true
        button.setButtonType(.switch)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        let desired: NSControl.StateValue = state == nil ? .mixed : (state == true ? .on : .off)
        if button.state != desired { button.state = desired }
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func tap() { action() }
    }
}

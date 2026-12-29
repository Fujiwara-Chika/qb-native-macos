import SwiftUI

/// RSS 订阅面板。
///
/// 设计上照 qbittorrent 的 RSS 走：左边订阅、右边条目、条目可以单条或批量入队。
/// 规则只有「必须包含 / 排除 / 自动下载」三项——qb 那一堆筛选器日常用不上。
struct RssSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    var embedded: Bool = false

    @State private var feeds: [EngineFeed] = []
    @State private var categories: [EngineCategory] = []
    @State private var selectedID: UInt64?
    @State private var items: [EngineItem] = []
    @State private var itemsFeedID: UInt64?
    @State private var selectedItemKey: String?
    @State private var loadingItems = false
    @State private var status = ""
    @State private var errorText: String?
    @State private var filterText = ""
    @State private var locallyRead: Set<String> = []

    @State private var showNewFeed = false
    @State private var newURL = ""
    @State private var newName = ""
    @State private var newMust = ""
    @State private var newNot = ""
    @State private var newRegex = false
    @State private var newCategory = ""
    @State private var newAuto = false

    @State private var showRuleEditor = false
    @State private var editingMust = ""
    @State private var editingNot = ""
    @State private var editingRegex = false
    @State private var editingCategory = ""
    @State private var editingAuto = false

    @State private var showCategories = false
    @State private var categoryName = ""
    @State private var categoryPath = ""

    private var client: EngineClient? {
        guard let base = URL(string: ProcessInfo.processInfo.environment["TORRENT_ENGINE_URL"] ?? "http://127.0.0.1:8765") else { return nil }
        return EngineClient(baseURL: base)
    }

    private var selectedFeed: EngineFeed? { feeds.first { $0.id == selectedID } }

    private var visibleItems: [EngineItem] {
        guard !filterText.isEmpty else { return items }
        return items.filter { $0.title.localizedCaseInsensitiveContains(filterText) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                feedList
                    .frame(width: 240)
                Divider()
                itemList
            }
            Divider()
            footer
        }
        .frame(width: embedded ? nil : 880, height: embedded ? nil : 560)
        .frame(maxWidth: embedded ? .infinity : nil, maxHeight: embedded ? .infinity : nil)
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            await reloadFeeds()
            await reloadCategories()
        }
        .sheet(isPresented: $showNewFeed) { newFeedSheet }
        .sheet(isPresented: $showRuleEditor) { ruleEditorSheet }
        .sheet(isPresented: $showCategories) { categoriesSheet }
    }

    private var header: some View {
        Group {
            if embedded {
                HStack(spacing: 8) {
                    Button("新 RSS 订阅") { showNewFeed = true }
                        .tint(.accentColor)
                    Button("标记为已读") {
                        locallyRead.formUnion(items.map(\.key))
                        status = "已标记为已读"
                    }
                    .disabled(items.isEmpty)
                    Button("更新所有") { Task { await refreshAll() } }
                        .disabled(feeds.isEmpty)
                    Spacer()
                    Button("RSS 下载器…") { showCategories = true }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            } else {
                HStack(spacing: 10) {
                    Label("RSS 订阅", systemImage: "dot.radiowaves.left.and.right")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    TextField("在条目里搜索", text: $filterText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                    Button {
                        showCategories = true
                    } label: {
                        Label("分类…", systemImage: "folder")
                    }
                    Button {
                        showNewFeed = true
                    } label: {
                        Label("新增订阅", systemImage: "plus")
                    }
                    Button("完成") { dismiss() }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private var feedList: some View {
        VStack(spacing: 0) {
            if embedded {
                HStack {
                    Text("RSS 订阅列表")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                Divider()
            }
            List(selection: $selectedID) {
                ForEach(feeds) { feed in
                    FeedRow(feed: feed).tag(feed.id)
                }
            }
            .listStyle(.sidebar)
        }
        .contextMenu(forSelectionType: UInt64.self) { ids in
            if let id = ids.first, let feed = feeds.first(where: { $0.id == id }) {
                Button("立即刷新") { Task { await refresh(feed.id) } }
                Button("删除订阅", role: .destructive) { Task { await deleteFeed(feed.id) } }
            }
        }
        .onChange(of: selectedID) { _, newValue in
            items = []
            itemsFeedID = nil
            selectedItemKey = nil
            locallyRead = []
            Task { await loadItems(newValue) }
        }
        .overlay {
            if feeds.isEmpty {
                ContentUnavailableView("还没有订阅", systemImage: "dot.radiowaves.left.and.right",
                                       description: Text("点右上角「新 RSS 订阅」粘贴一个 RSS 地址"))
            }
        }
    }

    private var itemList: some View {
        VStack(spacing: 0) {
            if let feed = selectedFeed {
                HStack(spacing: 8) {
                    Text(feed.url).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if feed.rule.autoDownload {
                        Label("自动下载", systemImage: "arrow.down.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.green)
                    }
                    if let cat = feed.rule.category, !cat.isEmpty {
                        Label("分类：\(cat)", systemImage: "folder")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Button("规则…") {
                        editingMust = feed.rule.mustContain ?? ""
                        editingNot = feed.rule.mustNotContain ?? ""
                        editingRegex = feed.rule.useRegex
                        editingCategory = feed.rule.category ?? ""
                        editingAuto = feed.rule.autoDownload
                        showRuleEditor = true
                    }
                    Button("刷新") { Task { await refresh(feed.id) } }
                        .disabled(loadingItems)
                    Button("全部下载") { Task { await downloadAll() } }
                        .disabled(loadingItems || items.isEmpty || selectedID == nil || itemsFeedID != selectedID)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                Divider()
            }

            if loadingItems {
                Spacer()
                ProgressView("正在抓取…")
                Spacer()
            } else if items.isEmpty {
                Spacer()
                Text(selectedID == nil ? "选择一个订阅" : "这个订阅没有条目")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List(selection: $selectedItemKey) {
                    ForEach(visibleItems) { item in
                    HStack(spacing: 8) {
                        if item.isNew && !locallyRead.contains(item.key) {
                            Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                        } else {
                            Circle().fill(Color.clear).frame(width: 5, height: 5)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title).font(.system(size: 11.5)).lineLimit(1)
                            HStack(spacing: 8) {
                                if let size = item.sizeBytes {
                                    Text(Fmt.size(Int64(size)))
                                }
                                if let date = item.pubDate {
                                    Text(String(date.prefix(10)))
                                }
                                Text(item.link == nil ? "无可下载链接" : "双击下载")
                            }
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("下载") { Task { await download(item) } }
                            .buttonStyle(.borderless)
                            .disabled(item.link == nil || itemsFeedID != selectedID)
                    }
                    .tag(item.key)
                    .padding(.vertical, 1)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        guard item.link != nil else {
                            errorText = "该条目没有可下载链接"
                            return
                        }
                        Task { await download(item) }
                    }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let errorText {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(errorText).lineLimit(1).foregroundStyle(.secondary)
            } else {
                Text(status).foregroundStyle(.secondary)
            }
            Spacer()
            Text("条目 \(items.count) · 已见 \(selectedFeed?.seenCount ?? 0)")
                .foregroundStyle(.tertiary)
        }
        .font(.system(size: 10.5))
        .padding(.horizontal, 14)
        .frame(height: 26)
    }

    private var newFeedSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新增 RSS 订阅").font(.system(size: 13, weight: .semibold))
            Form {
                TextField("RSS 地址", text: $newURL, prompt: Text("https://…/feed.xml"))
                TextField("名称（可选）", text: $newName)
                TextField("必须包含（可选）", text: $newMust, prompt: Text(newRegex ? "例如 1080p|720p" : "例如 1080p"))
                TextField("必须排除（可选）", text: $newNot, prompt: Text(newRegex ? "例如 (HEVC|x265)" : "例如 720p"))
                Toggle("使用正则表达式匹配", isOn: $newRegex)
                Picker("分类", selection: $newCategory) {
                    Text("不使用分类").tag("")
                    ForEach(categories) { category in
                        Text("\(category.name) → \(category.savePath)").tag(category.name)
                    }
                }
                Toggle("命中规则自动下载", isOn: $newAuto)
            }
            HStack {
                Spacer()
                Button("取消") { showNewFeed = false }
                Button("添加并抓取") {
                    Task { await createFeed() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(newURL.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 460)
    }

    private var ruleEditorSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("订阅规则 · \(selectedFeed?.name ?? "")")
                .font(.system(size: 13, weight: .semibold))
            Form {
                TextField("必须包含（可选）", text: $editingMust, prompt: Text(editingRegex ? "例如 1080p|720p" : "例如 1080p"))
                TextField("必须排除（可选）", text: $editingNot, prompt: Text(editingRegex ? "例如 (HEVC|x265)" : "例如 720p"))
                Toggle("使用正则表达式匹配", isOn: $editingRegex)
                Picker("分类", selection: $editingCategory) {
                    Text("不使用分类").tag("")
                    ForEach(categories) { category in
                        Text("\(category.name) → \(category.savePath)").tag(category.name)
                    }
                }
                Toggle("命中规则自动下载", isOn: $editingAuto)
            }
            HStack {
                Spacer()
                Button("取消") { showRuleEditor = false }
                Button("保存") { Task { await saveRule() } }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 460)
    }

    private var categoriesSheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("下载分类").font(.system(size: 13, weight: .semibold))
            Text("订阅规则选择分类后，自动下载和面板内手动下载都会保存到对应目录。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            if categories.isEmpty {
                Text("还没有分类").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(categories) { category in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(category.name).font(.system(size: 12, weight: .medium))
                            Text(category.savePath).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("删除", role: .destructive) {
                            Task { await deleteCategory(category.name) }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .listStyle(.inset)
            }
            Divider()
            TextField("分类名", text: $categoryName, prompt: Text("例如 番剧"))
            TextField("保存路径", text: $categoryPath, prompt: Text("/Users/me/Downloads/Anime"))
            HStack {
                Button("添加分类") {
                    Task { await addCategory() }
                }
                .disabled(categoryName.trimmingCharacters(in: .whitespaces).isEmpty || categoryPath.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer()
                Button("完成") { showCategories = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 540, height: 380)
    }

    // MARK: 动作

    private func reloadFeeds() async {
        guard let client else { return }
        do {
            let list = try await client.feeds()
            feeds = list
            if selectedID == nil { selectedID = list.first?.id }
        } catch {
            errorText = "读取订阅失败：\(error.localizedDescription)"
        }
    }

    private func reloadCategories() async {
        guard let client else { return }
        do {
            categories = try await client.categories()
        } catch {
            errorText = "读取分类失败：\(error.localizedDescription)"
        }
    }

    private func loadItems(_ id: UInt64?) async {
        guard let client, let id else {
            items = []; itemsFeedID = nil; loadingItems = false
            selectedItemKey = nil
            return
        }
        loadingItems = true
        errorText = nil
        defer { if selectedID == id { loadingItems = false } }
        do {
            let loaded = try await client.feedItems(id: id)
            guard selectedID == id else { return }
            items = loaded
            itemsFeedID = id
            if let key = selectedItemKey, !loaded.contains(where: { $0.key == key }) {
                selectedItemKey = nil
            }
            status = "已抓取 \(loaded.count) 条"
        } catch {
            guard selectedID == id else { return }
            items = []
            itemsFeedID = nil
            errorText = error.localizedDescription
        }
    }

    private func refresh(_ id: UInt64) async {
        guard let client else { return }
        errorText = nil
        do {
            let queued = try await client.refreshFeed(id: id)
            status = queued > 0 ? "已自动入队 \(queued) 个" : "已刷新"
            await reloadFeeds()
            if selectedID == id {
                await loadItems(id)
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func refreshAll() async {
        guard let client else { return }
        errorText = nil
        var updated = 0
        var queued = 0
        for feed in feeds {
            do {
                queued += try await client.refreshFeed(id: feed.id)
                updated += 1
            } catch {
                errorText = error.localizedDescription
            }
        }
        await reloadFeeds()
        if let id = selectedID {
            await loadItems(id)
        }
        status = queued > 0 ? "已更新 \(updated) 个订阅，自动入队 \(queued) 个" : "已更新 \(updated) 个订阅"
    }

    private func createFeed() async {
        guard let client else { return }
        errorText = nil
        do {
            let feed = try await client.createFeed(
                url: newURL.trimmingCharacters(in: .whitespaces),
                name: newName,
                mustContain: newMust,
                mustNotContain: newNot,
                useRegex: newRegex,
                category: newCategory.isEmpty ? nil : newCategory,
                autoDownload: newAuto
            )
            showNewFeed = false
            newURL = ""; newName = ""; newMust = ""; newNot = ""
            newRegex = false; newCategory = ""; newAuto = false
            feeds = try await client.feeds()
            selectedID = feed.id
            status = "订阅已添加"
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func deleteFeed(_ id: UInt64) async {
        guard let client else { return }
        do {
            try await client.deleteFeed(id: id)
            feeds = try await client.feeds()
            if selectedID == id { selectedID = feeds.first?.id }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func saveRule() async {
        guard let client, let feed = selectedFeed else { return }
        errorText = nil
        do {
            try await client.setFeedRule(
                id: feed.id,
                mustContain: editingMust.trimmingCharacters(in: .whitespaces),
                mustNotContain: editingNot.trimmingCharacters(in: .whitespaces),
                useRegex: editingRegex,
                category: editingCategory.isEmpty ? nil : editingCategory,
                autoDownload: editingAuto
            )
            showRuleEditor = false
            await reloadFeeds()
            await loadItems(feed.id)
            status = "规则已保存"
        } catch {
            errorText = "保存失败：\(error.localizedDescription)"
        }
    }

    private func addCategory() async {
        guard let client else { return }
        errorText = nil
        do {
            _ = try await client.createCategory(
                name: categoryName.trimmingCharacters(in: .whitespaces),
                savePath: categoryPath.trimmingCharacters(in: .whitespaces)
            )
            categoryName = ""; categoryPath = ""
            await reloadCategories()
            status = "分类已添加"
        } catch {
            errorText = "添加分类失败：\(error.localizedDescription)"
        }
    }

    private func deleteCategory(_ name: String) async {
        guard let client else { return }
        errorText = nil
        do {
            try await client.deleteCategory(name: name)
            await reloadCategories()
            await reloadFeeds()
            status = "分类已删除"
        } catch {
            errorText = "删除分类失败：\(error.localizedDescription)"
        }
    }

    private func download(_ item: EngineItem) async {
        guard let client, let feedID = selectedID, itemsFeedID == feedID else {
            errorText = "条目列表与当前订阅不一致，请等待加载完成"
            return
        }
        guard let link = item.link else {
            errorText = "该条目没有可下载链接"
            return
        }
        errorText = nil
        do {
            try await client.download(feedId: feedID, link: link)
            status = "已加入下载：\(item.title.prefix(28))…"
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func downloadAll() async {
        guard let client, let feedID = selectedID, itemsFeedID == feedID else {
            errorText = "条目列表与当前订阅不一致，请等待加载完成"
            return
        }
        errorText = nil
        var n = 0
        for item in visibleItems {
            guard let link = item.link else { continue }
            do {
                try await client.download(feedId: feedID, link: link)
                n += 1
            } catch {
                errorText = error.localizedDescription
            }
        }
        status = "已加入 \(n) 个任务"
    }
}

/// 单独抽出来，避免整块 body 的类型检查超时。
private struct FeedRow: View {
    let feed: EngineFeed

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(feed.name)
                .font(.system(size: 12, weight: .medium))
            secondary
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var secondary: some View {
        if let err = feed.lastError {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
                Text(err).lineLimit(1)
            }
        } else {
            Text("\(feed.rule.autoDownload ? "自动" : "手动") · \(feed.lastCheckedText)")
        }
    }
}

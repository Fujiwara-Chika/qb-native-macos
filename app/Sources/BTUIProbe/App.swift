import SwiftUI
import AppKit

@main
struct BTUIProbeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = Store()

    var body: some Scene {
        WindowGroup("qBittorrent") {
            RootView()
                .environment(store)
                .frame(minWidth: 940, minHeight: 540)
        }
        .defaultSize(width: 1400, height: 840)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("添加种子文件…") {
                    NotificationCenter.default.post(name: .openTorrentFile, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
                Button("添加种子链接…") {
                    NotificationCenter.default.post(name: .showAddTorrent, object: nil)
                }
                .keyboardShortcut("u", modifiers: .command)
            }
            CommandGroup(after: .pasteboard) {
                Button("继续") {
                    if let id = store.selectedID { _ = store.resumeTasks(ids: [id]) }
                }
                .disabled(store.selectedID == nil)
                Button("暂停") {
                    if let id = store.selectedID { _ = store.pauseTasks(ids: [id]) }
                }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(store.selectedID == nil)
                Button("删除") {
                    if let id = store.selectedID { store.removeTasks(ids: [id]) }
                }
                .disabled(store.selectedID == nil)
                Divider()
                Button("打开保存文件夹") {
                    if let id = store.selectedID { store.openDestinationFolder(ids: [id]) }
                }
                .disabled(store.selectedID == nil)
            }
            CommandGroup(after: .toolbar) {
                Button("RSS 订阅…") {
                    NotificationCenter.default.post(name: .showRss, object: nil)
                }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(store.mode != .engine)
                Divider()
                Button("显示 / 隐藏属性面板") {
                    NotificationCenter.default.post(name: .toggleInspector, object: nil)
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
                Button("显示 / 隐藏筛选栏") {
                    NotificationCenter.default.post(name: .toggleFilters, object: nil)
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

extension Notification.Name {
    static let showAddTorrent = Notification.Name("showAddTorrent")
    static let openTorrentFile = Notification.Name("openTorrentFile")
    static let showRss = Notification.Name("showRss")
    static let toggleInspector = Notification.Name("toggleInspector")
    static let toggleFilters = Notification.Name("toggleFilters")
    static let debugLoadCount = Notification.Name("debugLoadCount")
    static let debugResetPerf = Notification.Name("debugResetPerf")
}

enum MainTab: String, CaseIterable, Identifiable {
    case transfers
    case search
    case rss

    var id: String { rawValue }
    var title: String {
        switch self {
        case .transfers: return "传输"
        case .search: return "搜索"
        case .rss: return "RSS"
        }
    }
}

struct RootView: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var filter: SidebarFilter = .all
    @State private var search = ""
    @State private var showFilters = false
    @State private var showInspector = true
    @State private var datasetSize = 3000
    @State private var tab: MainTab = .transfers

    @State private var showRss = false
    @State private var fileTarget: FileTarget?
    @State private var showAddMagnet = false
    @State private var magnetText = ""
    @State private var addMessage = ""
    @State private var showAddResult = false

    @ViewBuilder
    private var mainTabs: some View {
        switch tab {
        case .transfers:
            transferContent
        case .search:
            SearchTabView()
        case .rss:
            rssTab
        }
    }

    @ViewBuilder
    private var rssTab: some View {
        if store.mode == .engine {
            RssSheet(embedded: true)
        } else {
            ContentUnavailableView("RSS", systemImage: "dot.radiowaves.left.and.right",
                                   description: Text("需要先启动 btengined"))
        }
    }

    var body: some View {
        notifiedView
            .alert("添加磁力链接", isPresented: $showAddMagnet) {
                TextField("magnet:?xt=urn:btih:…", text: $magnetText)
                Button("取消", role: .cancel) {}
                Button("添加") { addMagnetFromAlert() }
            } message: {
                Text("支持 magnet 链接，也支持 http(s) 上的 .torrent 地址。")
            }
            .alert("提示", isPresented: $showAddResult) {
                Button("好", role: .cancel) {}
            } message: {
                Text(addMessage)
            }
    }

    private var chromeView: some View {
        mainTabs
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(windowTitle)
            .toolbar { toolbarContent }
    }

    private var observedView: some View {
        chromeView
            .onChange(of: filter) { _, newValue in
                store.applyFilter(newValue, search: search)
            }
            .onChange(of: search) { _, newValue in
                store.applyFilter(filter, search: newValue)
            }
            .onChange(of: datasetSize) { _, newValue in
                store.resetPerf()
                store.load(count: newValue)
            }
            .task { await bootstrap() }
    }

    private var notifiedView: some View {
        observedView
            .sheet(item: $fileTarget) { target in
                FileSelectionView(torrentID: target.id, torrentName: target.name)
            }
            .sheet(isPresented: $showRss) { RssSheet() }
            .onReceive(NotificationCenter.default.publisher(for: .showAddTorrent)) { _ in
                handleAddTorrentLink()
            }
            .onReceive(NotificationCenter.default.publisher(for: .openTorrentFile)) { _ in
                handleOpenTorrentFile()
            }
            .onReceive(NotificationCenter.default.publisher(for: .showRss)) { _ in
                handleShowRss()
            }
            .onReceive(NotificationCenter.default.publisher(for: .debugLoadCount)) { note in
                if let count = note.object as? Int { loadDebugCount(count) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .debugResetPerf)) { _ in
                store.resetPerf()
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleInspector)) { _ in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showInspector.toggle() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleFilters)) { _ in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showFilters.toggle() }
            }
    }

    @MainActor
    private func bootstrap() async {
        store.onRequestFiles = { id, name in
            fileTarget = FileTarget(id: id, name: name)
        }
        store.onRequestInspector = {
            guard !showInspector else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showInspector = true }
        }

        let envURL = ProcessInfo.processInfo.environment["TORRENT_ENGINE_URL"]
        let base = URL(string: envURL ?? "http://127.0.0.1:8765")!
        let forceDemo = ProcessInfo.processInfo.environment["TORRENT_DEMO"] == "1"
        if !forceDemo, await EngineClient(baseURL: base).health() {
            store.useEngine(baseURL: base)
        } else {
            let envCount = Int(ProcessInfo.processInfo.environment["TORRENT_COUNT"] ?? "") ?? datasetSize
            datasetSize = envCount
            store.load(count: envCount)
            store.engineHint = "演示数据 · 引擎未启动"
        }
        if let idText = ProcessInfo.processInfo.environment["TORRENT_OPEN_FILES"],
           let tid = Int64(idText) {
            Task {
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                let name = store.torrent(id: tid)?.name ?? "种子 \(tid)"
                fileTarget = FileTarget(id: tid, name: name)
            }
        }
        if ProcessInfo.processInfo.environment["TORRENT_OPEN_RSS"] == "1",
           store.mode == .engine {
            showRss = true
        }
        SelfTest.schedule(store: store)
    }

    private func handleAddTorrentLink() {
        guard store.mode == .engine else {
            addMessage = "演示模式下不能添加。先启动 btengined。"
            showAddResult = true
            return
        }
        magnetText = ""
        showAddMagnet = true
    }

    private func handleOpenTorrentFile() {
        guard store.mode == .engine else {
            addMessage = "演示模式下不能添加。先启动 btengined。"
            showAddResult = true
            return
        }
        openTorrentFile()
    }

    private func handleShowRss() {
        guard store.mode == .engine else {
            addMessage = "演示模式下不能打开 RSS。先启动 btengined。"
            showAddResult = true
            return
        }
        showRss = true
    }

    private func loadDebugCount(_ count: Int) {
        if datasetSize == count {
            store.resetPerf()
            store.load(count: count)
        } else {
            datasetSize = count
        }
    }

    private func addMagnetFromAlert() {
        let text = magnetText
        Task {
            let msg = await store.addMagnet(text)
            addMessage = msg == "已添加" ? "已交给引擎，种子列表会在 1 秒内出现。" : msg
            showAddResult = true
        }
    }

    private func tabTitle(_ item: MainTab) -> String {
        switch item {
        case .transfers: return "传输 (\(store.totals.totalCount))"
        case .search: return "搜索"
        case .rss: return "RSS"
        }
    }

    private var transferContent: some View {
        HStack(spacing: 0) {
            if showFilters {
                SidebarView(selection: $filter)
                    .frame(width: 212)
                Divider()
            }
            VSplitView {
                TorrentTable(store: store)
                    .frame(minHeight: 220, idealHeight: 430)

                if showInspector {
                    InspectorView()
                        .frame(minHeight: 180, idealHeight: 320)
                }
            }
        }
    }

    private var windowTitle: String {
        "[D: \(Fmt.rate(store.totals.downRate)), U: \(Fmt.rate(store.totals.upRate))] qBittorrent v4.6.7"
    }

    private func openTorrentFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "torrent") ?? .data]
        panel.allowsMultipleSelection = false
        panel.message = "选择 .torrent 文件"
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url) else { return }
        Task {
            let msg = await store.addTorrentFile(data)
            addMessage = msg == "已添加" ? "已添加 \(url.lastPathComponent)" : msg
            showAddResult = true
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("主视图", selection: $tab) {
                ForEach(MainTab.allCases) { item in
                    Text(tabTitle(item)).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 280)
        }

        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button {
                    openTorrentFile()
                } label: {
                    Label("添加种子文件…", systemImage: "doc.badge.plus")
                }
                Button {
                    NotificationCenter.default.post(name: .showAddTorrent, object: nil)
                } label: {
                    Label("添加种子链接…", systemImage: "link.badge.plus")
                }
                Divider()
                Button {
                    NotificationCenter.default.post(name: .showRss, object: nil)
                } label: {
                    Label("RSS 订阅…", systemImage: "dot.radiowaves.left.and.right")
                }
                .disabled(store.mode != .engine)
            } label: {
                Label("添加", systemImage: "plus")
            }
            .help("添加种子文件、链接或 RSS 订阅")
        }

        ToolbarItem(placement: .primaryAction) {
            ControlGroup {
                Button {
                    if let id = store.selectedID { store.removeTasks(ids: [id]) }
                } label: {
                    Label("删除", systemImage: "trash")
                }
                .disabled(store.selectedID == nil)

                Button {
                    if let id = store.selectedID { _ = store.resumeTasks(ids: [id]) }
                } label: {
                    Label("继续", systemImage: "play.fill")
                }
                .disabled(store.selectedID == nil)

                Button {
                    if let id = store.selectedID { _ = store.pauseTasks(ids: [id]) }
                } label: {
                    Label("暂停", systemImage: "pause.fill")
                }
                .disabled(store.selectedID == nil)

                Button {
                    if let id = store.selectedID { store.openDestinationFolder(ids: [id]) }
                } label: {
                    Label("打开保存文件夹", systemImage: "folder")
                }
                .disabled(store.selectedID == nil)
            }
            .help("传输控制：删除、继续、暂停、打开保存文件夹")
        }

        ToolbarItem(placement: .primaryAction) {
            TextField("筛选种子", text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(width: 170)
                .controlSize(.regular)
        }
    }
}

enum SelfTest {
    static func schedule(store: Store) {
        guard ProcessInfo.processInfo.environment["TORRENT_UI_SELFTEST"] == "1" else { return }

        // 先让 tick 跑两秒，再以 60Hz 连续滚动 3 秒：
        // 用「相邻两帧的间隔」当作掉帧判据（主线程被渲染阻塞时这个间隔会拉长）。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            guard let scroll = findTableScrollView(), let table = scroll.documentView as? NSTableView else {
                print("[selftest] 找不到表格")
                exit(1)
            }
            var last = CACurrentMediaTime()
            var maxGap = 0.0
            var frames = 0
            var slowFrames = 0
            var maxCost = 0.0
            var totalCost = 0.0
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { t in
                let now = CACurrentMediaTime()
                let gap = now - last
                last = now
                frames += 1
                maxGap = max(maxGap, gap)
                if gap > 1.0 / 45.0 { slowFrames += 1 }

                // 真正量「这一帧为了滚 14px 花了多少主线程时间」
                let costStart = CACurrentMediaTime()
                if ProcessInfo.processInfo.environment["TORRENT_NO_SCROLL"] != "1" {
                    var p = scroll.contentView.bounds.origin
                    p.y += 14
                    let maxY = max(0, table.frame.height - scroll.contentSize.height)
                    if p.y > maxY { p.y = 0 }
                    scroll.contentView.scroll(to: p)
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
                let cost = (CACurrentMediaTime() - costStart) * 1000
                maxCost = max(maxCost, cost)
                totalCost += cost
            }
            RunLoop.main.add(timer, forMode: .common)

            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                timer.invalidate()
                print("[selftest] torrents=\(store.torrentCount()) rows=\(store.rowCount)")
                print(String(format: "[selftest] refresh last=%.2fms max=%.2fms ticks=%d",
                             store.perfLastMs, store.perfMaxMs, store.tickCount))
                print(String(format: "[selftest] scroll frames=%d maxGap=%.1fms slow(>22ms)=%d",
                             frames, maxGap * 1000, slowFrames))
                print(String(format: "[selftest] scroll work avg=%.2fms max=%.2fms per frame",
                             totalCost / Double(max(frames, 1)), maxCost))
                print(String(format: "[selftest] tick cost last=%.2fms max=%.2fms",
                             store.perfTickLastMs, store.perfTickMaxMs))
                print("[selftest] totals down=\(Int(store.totals.downRate)) up=\(Int(store.totals.upRate)) active=\(store.totals.activeCount)")
                print("[selftest] OK")
                exit(0)
            }
        }
    }

    /// 在视图树里找到承载种子列表的 NSScrollView。
    private static func findTableScrollView() -> NSScrollView? {
        guard let root = NSApp.windows.first(where: { $0.isVisible })?.contentView else { return nil }
        var found: NSScrollView?
        func walk(_ v: NSView) {
            if found != nil { return }
            if let s = v as? NSScrollView, s.documentView is NSTableView {
                found = s
                return
            }
            v.subviews.forEach(walk)
        }
        walk(root)
        return found
    }
}

/// sheet(item:) 需要一个 Identifiable。
struct FileTarget: Identifiable {
    let id: Int64
    let name: String
}

/// 搜索页：按 qBittorrent 未安装搜索插件时的布局。
private struct SearchTabView: View {
    @State private var query = ""
    @State private var showPluginsAlert = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("搜索种子、标题或关键字", text: $query)
                    .textFieldStyle(.roundedBorder)

                Picker("", selection: .constant(0)) {
                    Text("所有分类").tag(0)
                }
                .labelsHidden()
                .frame(width: 110)
                .disabled(true)

                Picker("", selection: .constant(0)) {
                    Text("仅启用的").tag(0)
                }
                .labelsHidden()
                .frame(width: 110)
                .disabled(true)

                Button("搜索") {}
                    .buttonStyle(.borderedProminent)
                    .disabled(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            ContentUnavailableView(
                "您未安装任何搜索插件",
                systemImage: "magnifyingglass.circle",
                description: Text("点击窗口右下角的“搜索插件…”按钮来安装一些插件。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                Spacer()
                Button("搜索插件…") {
                    showPluginsAlert = true
                }
                .controlSize(.small)
            }
            .padding(12)
        }
        .alert("搜索插件", isPresented: $showPluginsAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text("搜索插件管理尚未接入。")
        }
    }
}

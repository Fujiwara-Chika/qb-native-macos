import Foundation
import SwiftUI
import AppKit
import Observation

enum SortKey: String, CaseIterable {
    case name, size, totalSize, seeds, peers, down, up, status, progress, eta, availability

    var title: String {
        switch self {
        case .name: return "名称"
        case .size: return "选定大小"
        case .totalSize: return "总大小"
        case .seeds: return "做种数"
        case .peers: return "用户"
        case .down: return "下载速度"
        case .up: return "上传速度"
        case .status: return "状态"
        case .progress: return "进度"
        case .eta: return "剩余时间"
        case .availability: return "可用性"
        }
    }
}

struct Totals {
    var downRate: Double = 0
    var upRate: Double = 0
    var activeCount: Int = 0
    var totalCount: Int = 0
    var downloadingCount: Int = 0
    var seedingCount: Int = 0
}

@Observable
final class Store {
    // 3000 条数据只放在这个 plain 数组里，绝不进 @Observable 追踪，
    // 否则 SwiftUI 每 tick 都会做一次全量 diff。
    @ObservationIgnored private(set) var torrents: [Torrent] = []
    @ObservationIgnored private(set) var rows: [Int64] = []

    private(set) var counts: [String: Int] = [:]
    private(set) var totals = Totals()
    private(set) var speedsDown: [Double] = []
    private(set) var speedsUp: [Double] = []
    /// 侧栏动态分类/标签；演示模式用 Fixtures，引擎模式来自 /categories。
    private(set) var sidebarCategories: [String] = Fixtures.categories
    private(set) var sidebarTags: [String] = Fixtures.tags

    var selectedID: Int64? {
        didSet { refreshSelectedSnapshot() }
    }
    private(set) var selectedSnapshot: Torrent?

    /// 表格刷新耗时，用于证明「高频刷新不掉帧」。
    private(set) var perfLastMs: Double = 0
    private(set) var perfMaxMs: Double = 0
    private(set) var tickCount: Int = 0
    /// 一次 tick（含重算聚合 + 触发可见行刷新）在主线程上花的时间。
    @ObservationIgnored private(set) var perfTickLastMs: Double = 0
    @ObservationIgnored private(set) var perfTickMaxMs: Double = 0
    private(set) var lastAction: String = ""

    var onRowsReset: (() -> Void)?
    var onRowsValueChanged: ((IndexSet) -> Void)?
    var onRequestInspector: (() -> Void)?
    /// 右键「选择要下载的文件…」：把 (torrentID, 名称) 交给界面去开 sheet。
    var onRequestFiles: ((Int64, String) -> Void)?

    private var rowIndex: [Int64: Int] = [:]
    private var tickTimer: Timer?
    private var rng = SeededRandom(seed: 2026)
    private var currentFilter: SidebarFilter = .all
    private var currentSearch: String = ""
    private var sortKey: SortKey = .name
    private var sortAscending = true
    private var actionClearWork: DispatchWorkItem?

    // MARK: 真实引擎模式
    //
    // 演示模式（假数据）保持原样：200ms 假心跳、本地抖动。
    // 引擎模式把 tick 换成「每秒轮询 btengined」，数据只有 pollOnce 一个来源，
    // 表格的刷新路径完全复用，UI 层不需要知道数据从哪来。

    enum Mode { case demo, engine }

    private(set) var mode: Mode = .demo
    private(set) var engineConnected = false
    /// 状态栏那一行：引擎是否在线、最近一次操作结果。
    var engineHint = ""

    private var engine: EngineClient?
    private var pollTask: Task<Void, Never>?
    private var categoryOverrides: [Int64: String] = [:]
    private var tagOverrides: [Int64: [String]] = [:]
    private var engineCategoryPaths: [(name: String, savePath: String)] = []

    // MARK: 生命周期

    func load(count: Int) {
        torrents = Fixtures.torrents(count: count)
        applyFilter(currentFilter, search: currentSearch)
        if tickTimer == nil { startTicking() }
    }

    private func startTicking() {
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.tick()
        }
        // .common 模式：拖动表格、按住滚动条时也继续刷新。
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    deinit { tickTimer?.invalidate() }

    // MARK: 过滤 / 排序

    func applyFilter(_ filter: SidebarFilter, search: String = "") {
        currentFilter = filter
        currentSearch = search.trimmingCharacters(in: .whitespaces)
        rebuildRows()
    }

    func setSort(_ key: SortKey, ascending: Bool) {
        guard key != sortKey || ascending != sortAscending else { return }
        sortKey = key
        sortAscending = ascending
        rebuildRows()
    }

    private func matches(_ t: Torrent) -> Bool {
        switch currentFilter {
        case .all: break
        case .downloading: if t.status != .downloading && t.status != .stalled { return false }
        case .seeding: if t.status != .seeding { return false }
        case .completed: if t.progress < 0.999 { return false }
        case .running: if t.status == .paused || t.status == .error { return false }
        case .stopped: if t.status != .paused { return false }
        case .active:
            let transferring = (t.status == .downloading || t.status == .seeding)
                && (t.downRate > 0 || t.upRate > 0)
            if !transferring { return false }
        case .inactive:
            let transferring = (t.status == .downloading || t.status == .seeding)
                && (t.downRate > 0 || t.upRate > 0)
            if transferring || t.status == .error { return false }
        case .stalled: if t.status != .stalled { return false }
        case .stalledUploading:
            if !(t.status == .seeding && t.upRate <= 0) { return false }
        case .stalledDownloading:
            if !(t.status == .downloading && t.downRate <= 0) { return false }
        case .checking: if t.status != .checking { return false }
        case .moving: return false
        case .error: if t.status != .error { return false }
        case .category(let c): if t.category != c { return false }
        case .tag(let g): if !t.tags.contains(g) { return false }
        }
        if !currentSearch.isEmpty {
            if !t.name.localizedCaseInsensitiveContains(currentSearch) { return false }
        }
        return true
    }

    private func rebuildRows() {
        var filtered = torrents.filter(matches)

        let asc = sortAscending
        // 注意：不能用 `asc ? less : !less`——相等时两项都返回 true，
        // 违反严格弱序，Swift 的不稳定排序会让行在一次 tick 内乱跳。
        filtered.sort { a, b in
            let cmp: Int
            switch sortKey {
            case .name:
                cmp = a.name.localizedStandardCompare(b.name).rawValue
            case .size, .totalSize:
                cmp = a.size < b.size ? -1 : (a.size > b.size ? 1 : 0)
            case .progress:
                cmp = a.progress < b.progress ? -1 : (a.progress > b.progress ? 1 : 0)
            case .status:
                cmp = a.status.rawValue < b.status.rawValue ? -1 : (a.status.rawValue > b.status.rawValue ? 1 : 0)
            case .seeds:
                cmp = a.seeds < b.seeds ? -1 : (a.seeds > b.seeds ? 1 : 0)
            case .peers:
                cmp = a.peers < b.peers ? -1 : (a.peers > b.peers ? 1 : 0)
            case .down:
                cmp = a.downRate < b.downRate ? -1 : (a.downRate > b.downRate ? 1 : 0)
            case .up:
                cmp = a.upRate < b.upRate ? -1 : (a.upRate > b.upRate ? 1 : 0)
            case .eta:
                let x = a.eta ?? .infinity, y = b.eta ?? .infinity
                cmp = x < y ? -1 : (x > y ? 1 : 0)
            case .availability:
                let x = a.availability ?? -1, y = b.availability ?? -1
                cmp = x < y ? -1 : (x > y ? 1 : 0)
            }
            if cmp == 0 { return a.id < b.id }
            return asc ? cmp < 0 : cmp > 0
        }

        rows = filtered.map(\.id)
        rowIndex.removeAll(keepingCapacity: true)
        rowIndex.reserveCapacity(rows.count)
        for (i, id) in rows.enumerated() { rowIndex[id] = i }

        recomputeAggregates()
        onRowsReset?()
    }

    // MARK: 每 200ms 一次的数据心跳

    private func tick() {
        let tickStart = CACurrentMediaTime()
        defer {
            let ms = (CACurrentMediaTime() - tickStart) * 1000
            perfTickLastMs = ms
            perfTickMaxMs = max(perfTickMaxMs, ms)
        }
        tickCount += 1
        guard !torrents.isEmpty else { return }

        var changed = IndexSet()
        // 每帧只改动一部分种子，模拟真实的「几十个任务在动、其余静止」。
        let movingBudget = min(torrents.count, 160)
        var budget = movingBudget
        var attempts = 0

        while budget > 0 && attempts < movingBudget * 4 {
            attempts += 1
            let i = rng.int(0..<torrents.count)
            var t = torrents[i]
            guard t.status == .downloading || t.status == .seeding || t.status == .stalled else { continue }

            if t.status == .downloading {
                let add = Double(rng.int(1..<26)) / 100_000.0
                t.progress = min(1.0, t.progress + add)

                // 关键：在「自己的基准速率」上下浮动，而不是每帧重新掷一个大数。
                // 3000 条数据里每帧动 160 条，若每帧都给 0–9MB/s 的新随机值，
                // 聚合速度会瞬间飙到几 GB/s，看起来就像假数据。
                if t.downRate > 0 {
                    t.downRate = max(24 * 1024, t.downRate * (0.78 + rng.double() * 0.44))
                } else if rng.int(0..<30) == 0 {
                    t.downRate = Double(rng.int(60..<900)) * 1024
                }
                if t.upRate > 0 {
                    t.upRate = max(8 * 1024, t.upRate * (0.82 + rng.double() * 0.36))
                }

                t.seeds = max(0, t.seeds + rng.int(-2..<3))
                t.peers = max(0, t.peers + rng.int(-2..<3))
                if t.progress >= 1.0 {
                    t.progress = 1.0
                    t.status = .seeding
                    t.downRate = 0
                }
            } else if t.status == .seeding {
                if t.upRate > 0 {
                    t.upRate = max(8 * 1024, t.upRate * (0.78 + rng.double() * 0.44))
                }
            } else {
                // 等待中的任务偶尔恢复连接
                if rng.int(0..<6) == 0 {
                    t.status = .downloading
                }
            }

            torrents[i] = t
            if let row = rowIndex[t.id] { changed.insert(row) }
            budget -= 1
        }

        pushSpeedHistory()
        recomputeAggregates()
        refreshSelectedSnapshot()

        if let row = rowIndex[selectedID ?? -1] { _ = row }
        if !changed.isEmpty { onRowsValueChanged?(changed) }
    }

    private func pushSpeedHistory() {
        var d = speedsDown
        var u = speedsUp
        d.append(totals.downRate)
        u.append(totals.upRate)
        if d.count > 72 { d.removeFirst(d.count - 72) }
        if u.count > 72 { u.removeFirst(u.count - 72) }
        speedsDown = d
        speedsUp = u
    }

    private func recomputeAggregates() {
        var t = Totals()
        var newCounts: [String: Int] = [:]
        let allKeys: [SidebarFilter] = SidebarFilter.statusFilters
            + sidebarCategories.map { .category($0) } + sidebarTags.map { .tag($0) }
        for k in allKeys { newCounts[k.key] = 0 }

        for item in torrents {
            t.totalCount += 1
            t.downRate += item.downRate
            t.upRate += item.upRate
            let activeTransfer = (item.status == .downloading || item.status == .seeding)
                && (item.downRate > 0 || item.upRate > 0)
            if activeTransfer { t.activeCount += 1 }
            if item.status == .downloading { t.downloadingCount += 1 }
            if item.status == .seeding { t.seedingCount += 1 }

            newCounts["all", default: 0] += 1
            if item.status == .downloading || item.status == .stalled { newCounts["downloading", default: 0] += 1 }
            if item.status == .seeding { newCounts["seeding", default: 0] += 1 }
            if item.progress >= 0.999 { newCounts["completed", default: 0] += 1 }
            if item.status != .paused && item.status != .error { newCounts["running", default: 0] += 1 }
            if item.status == .paused { newCounts["stopped", default: 0] += 1 }
            if activeTransfer { newCounts["active", default: 0] += 1 }
            if !activeTransfer && item.status != .error { newCounts["inactive", default: 0] += 1 }
            if item.status == .stalled { newCounts["stalled", default: 0] += 1 }
            if item.status == .seeding && item.upRate <= 0 { newCounts["stalled_uploading", default: 0] += 1 }
            if item.status == .downloading && item.downRate <= 0 { newCounts["stalled_downloading", default: 0] += 1 }
            if item.status == .checking { newCounts["checking", default: 0] += 1 }
            if item.status == .error { newCounts["error", default: 0] += 1 }
            newCounts["cat:\(item.category)", default: 0] += 1
            for g in item.tags { newCounts["tag:\(g)", default: 0] += 1 }
        }

        if t.totalCount != totals.totalCount || abs(t.downRate - totals.downRate) > 1
            || abs(t.upRate - totals.upRate) > 1 || t.downloadingCount != totals.downloadingCount
            || t.seedingCount != totals.seedingCount {
            totals = t
        }
        if newCounts != counts { counts = newCounts }
    }

    private func refreshSelectedSnapshot() {
        guard let id = selectedID, let t = torrents.first(where: { $0.id == id }) else {
            if selectedSnapshot != nil { selectedSnapshot = nil }
            return
        }
        if selectedSnapshot != t { selectedSnapshot = t }
    }

    // MARK: 供表格使用

    func torrent(at row: Int) -> Torrent? {
        guard row >= 0, row < rows.count else { return nil }
        let id = rows[row]
        guard let idx = torrents.firstIndex(where: { $0.id == id }) else { return nil }
        return torrents[idx]
    }

    func torrent(id: Int64) -> Torrent? {
        torrents.first(where: { $0.id == id })
    }

    func setLastAction(_ message: String) {
        lastAction = message
        actionClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            if self?.lastAction == message { self?.lastAction = "" }
        }
        actionClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }

    func recordPerf(_ ms: Double) {
        perfLastMs = ms
        if ms > perfMaxMs { perfMaxMs = ms }
    }

    func resetPerf() {
        perfMaxMs = 0
        perfLastMs = 0
    }

    // MARK: 假动作，只为让右键菜单有反馈

    @discardableResult
    func togglePause(ids: [Int64]) -> String {
        if mode == .engine, let engine {
            let targets = ids.compactMap { id in
                torrent(id: id).map { (id: id, resume: $0.status == .paused) }
            }
            guard !targets.isEmpty else { return "没有选中任务" }
            Task { [weak self] in
                for target in targets {
                    if target.resume {
                        try? await engine.resume(id: target.id)
                    } else {
                        try? await engine.pause(id: target.id)
                    }
                }
                await self?.pollOnce()
            }
            let pausing = targets.contains { !$0.resume }
            return pausing ? "已暂停 \(targets.count) 个任务" : "已继续 \(targets.count) 个任务"
        }
        var n = 0
        for id in ids {
            guard let i = torrents.firstIndex(where: { $0.id == id }) else { continue }
            var t = torrents[i]
            if t.status == .paused {
                t.status = t.progress >= 0.999 ? .seeding : .downloading
            } else {
                t.status = .paused
                t.downRate = 0
                t.upRate = 0
            }
            torrents[i] = t
            n += 1
        }
        rebuildRows()
        return "已切换 \(n) 个任务的状态"
    }

    @discardableResult
    func pauseTasks(ids: [Int64]) -> String {
        guard !ids.isEmpty else { return "没有选中任务" }
        if mode == .engine, let engine {
            Task { [weak self] in
                for id in ids { try? await engine.pause(id: id) }
                await self?.pollOnce()
            }
            return "已暂停 \(ids.count) 个任务"
        }
        for id in ids {
            guard let i = torrents.firstIndex(where: { $0.id == id }) else { continue }
            torrents[i].status = .paused
            torrents[i].downRate = 0
            torrents[i].upRate = 0
        }
        rebuildRows()
        return "已暂停 \(ids.count) 个任务"
    }

    @discardableResult
    func resumeTasks(ids: [Int64]) -> String {
        guard !ids.isEmpty else { return "没有选中任务" }
        if mode == .engine, let engine {
            Task { [weak self] in
                for id in ids { try? await engine.resume(id: id) }
                await self?.pollOnce()
            }
            return "已继续 \(ids.count) 个任务"
        }
        for id in ids {
            guard let i = torrents.firstIndex(where: { $0.id == id }) else { continue }
            torrents[i].status = torrents[i].progress >= 0.999 ? .seeding : .downloading
        }
        rebuildRows()
        return "已继续 \(ids.count) 个任务"
    }

    func setCategory(_ category: String, ids: [Int64]) {
        for id in ids {
            guard let i = torrents.firstIndex(where: { $0.id == id }) else { continue }
            torrents[i].category = category
        }
        rebuildRows()
    }

    func addTag(_ tag: String, ids: [Int64]) {
        for id in ids {
            guard let i = torrents.firstIndex(where: { $0.id == id }) else { continue }
            if !torrents[i].tags.contains(tag) { torrents[i].tags.append(tag) }
        }
        rebuildRows()
    }

    func openDestinationFolder(ids: [Int64]) {
        guard let id = ids.first, let t = torrent(id: id) else { return }
        if mode == .engine, !t.savePath.isEmpty {
            let url = URL(fileURLWithPath: t.savePath)
            if FileManager.default.fileExists(atPath: url.path) {
                NSWorkspace.shared.open(url)
                setLastAction("已打开保存文件夹")
            } else {
                setLastAction("保存目录不存在：\(t.savePath)")
            }
        } else {
            setLastAction("演示模式：保存位置 \(t.savePath.isEmpty ? "—" : t.savePath)")
        }
    }

    func fetchFiles(id: Int64) async -> [EngineFile] {
        guard let engine else { return [] }
        return (try? await engine.files(id: id))?.files ?? []
    }

    func setIncludedFiles(id: Int64, included: [Int]) async -> String? {
        guard let engine else { return "当前是演示模式" }
        do {
            try await engine.setFiles(id: id, included: included)
            await pollOnce()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func torrentCount() -> Int { torrents.count }

    var rowCount: Int { rows.count }
}

// MARK: - 真实引擎接入

extension Store {
    /// 切到引擎模式：停掉假心跳，开始每秒轮询。
    func useEngine(baseURL: URL) {
        mode = .engine
        engine = EngineClient(baseURL: baseURL)
        engineHint = "正在连接引擎…"
        sidebarCategories = []
        sidebarTags = []
        tickTimer?.invalidate()
        tickTimer = nil
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollOnce()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func pollOnce() async {
        guard let engine else { return }
        do {
            let list = try await engine.list()
            let categories = try? await engine.categories()
            await MainActor.run {
                if let categories {
                    self.engineCategoryPaths = categories.map { ($0.name, $0.savePath) }
                }
                self.applyEngineList(list)
            }
        } catch {
            await MainActor.run {
                if self.engineConnected { self.engineConnected = false }
                self.engineHint = "引擎未响应"
            }
        }
    }

    private func applyEngineList(_ list: [EngineTorrent]) {
        let mapped = list.map { t -> Torrent in
            let cat = categoryOverrides[t.id]
                ?? engineCategoryPaths.first(where: { $0.savePath == t.save_path })?.name
                ?? "未分类"
            return Torrent(
                id: t.id,
                name: t.name,
                size: Int64(t.total_bytes),
                progress: t.total_bytes > 0 ? Double(t.progress_bytes) / Double(t.total_bytes) : 0,
                status: Self.engineStatus(t.state, hasTask: true),
                seeds: t.seeds,
                peers: t.peers,
                downRate: Double(t.down_bps),
                upRate: Double(t.up_bps),
                uploaded: Double(t.uploaded_bytes),
                category: cat,
                tags: tagOverrides[t.id] ?? [],
                addedAt: Date(timeIntervalSince1970: TimeInterval(t.added_at)),
                savePath: t.save_path,
                infoHash: t.info_hash
            )
        }
        var cats = engineCategoryPaths.map(\.name)
        if !cats.contains("未分类") { cats.append("未分类") }
        if sidebarCategories != cats { sidebarCategories = cats }
        if !sidebarTags.isEmpty { sidebarTags = [] }
        torrents = mapped
        if !engineConnected { engineConnected = true }
        if !engineHint.hasPrefix("已") { engineHint = "引擎已连接" }
        applyFilter(currentFilter, search: currentSearch)
        pushSpeedHistory()
        refreshSelectedSnapshot()
    }

    /// 引擎的 state 字符串 → 界面状态。`downloading` 且速度为 0 时按「等待中」显示，
    /// 和 qb 的行为一致（有任务但没在传数据）。
    static func engineStatus(_ state: String, hasTask: Bool) -> TorrentStatus {
        switch state {
        case "downloading": return .downloading
        case "seeding": return .seeding
        case "paused": return .paused
        case "error": return .error
        case "checking": return .checking
        default: return hasTask ? .stalled : .checking
        }
    }

    /// 按文件名猜分类。个人用的客户端没人给你填分类，这个比空着好。
    static func guessCategory(name: String) -> String {
        let n = name.lowercased()
        let videoExt = [".mkv", ".mp4", ".avi", ".ts", ".m2ts", ".mov", ".flac", ".mp3", ".wav"]
        let appExt = [".dmg", ".pkg", ".zip", ".7z", ".tar", ".exe", ".app"]
        let gameExt = [".iso", ".bin", ".cue", ".nes", ".gba", ".switch"]
        let docExt = [".pdf", ".epub", ".mobi", ".azw3", ".txt", ".docx"]
        if videoExt.contains(where: { n.hasSuffix($0) })
            || n.contains("1080p") || n.contains("2160p") || n.contains("web-dl")
            || n.contains("bluray") || n.contains("hdtv") || n.contains("x265") || n.contains("hevc") {
            return "影音"
        }
        if gameExt.contains(where: { n.hasSuffix($0) }) { return "游戏" }
        if appExt.contains(where: { n.hasSuffix($0) }) { return "软件" }
        if docExt.contains(where: { n.hasSuffix($0) }) { return "文档" }
        return "未分类"
    }

    // MARK: 操作（引擎模式下发 HTTP，演示模式改本地）

    func addMagnet(_ text: String) async -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "磁力链接是空的" }
        guard let engine else { return "当前是演示模式" }
        do {
            try await engine.add(magnet: trimmed)
            await pollOnce()
            setLastAction("已添加磁力链接")
            return "已添加"
        } catch {
            setLastAction("添加失败：\(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    func addTorrentFile(_ data: Data) async -> String {
        guard let engine else { return "当前是演示模式" }
        do {
            try await engine.add(torrentFile: data)
            await pollOnce()
            setLastAction("已添加种子文件")
            return "已添加"
        } catch {
            setLastAction("添加失败：\(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    func removeTasks(ids: [Int64]) {
        guard !ids.isEmpty else { return }
        if mode == .engine, let engine {
            Task { [weak self] in
                for id in ids { try? await engine.remove(id: id, deleteFiles: false) }
                await self?.pollOnce()
            }
            setLastAction("已移除 \(ids.count) 个任务")
            return
        }
        torrents.removeAll { ids.contains($0.id) }
        rebuildRows()
        setLastAction("已移除 \(ids.count) 个任务")
    }
}

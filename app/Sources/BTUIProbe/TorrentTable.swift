import SwiftUI
import AppKit

// MARK: - 表头列定义（对应 qb 的列，但默认只开 9 列）

private struct ColumnSpec {
    let key: SortKey
    let identifier: NSUserInterfaceItemIdentifier
    let width: CGFloat
    let align: NSTextAlignment
}

private let columnSpecs: [ColumnSpec] = [
    .init(key: .name, identifier: .init("name"), width: 480, align: .left),
    .init(key: .size, identifier: .init("size"), width: 78, align: .center),
    .init(key: .totalSize, identifier: .init("totalSize"), width: 78, align: .center),
    .init(key: .seeds, identifier: .init("seeds"), width: 72, align: .center),
    .init(key: .peers, identifier: .init("peers"), width: 66, align: .center),
    .init(key: .down, identifier: .init("down"), width: 82, align: .center),
    .init(key: .up, identifier: .init("up"), width: 82, align: .center),
    .init(key: .status, identifier: .init("status"), width: 64, align: .center),
    .init(key: .progress, identifier: .init("progress"), width: 88, align: .center),
    .init(key: .eta, identifier: .init("eta"), width: 78, align: .center),
    .init(key: .availability, identifier: .init("availability"), width: 78, align: .center),
]

// MARK: - 进度条单元格

final class ProgressCellView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private var value: Double = 0
    private var barColor: NSColor = .controlAccentColor

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .labelColor
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ v: Double, color: NSColor) {
        value = v
        barColor = color
        label.stringValue = Fmt.percent(v)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let barRect = NSRect(x: 6, y: (bounds.height - 18) / 2, width: max(0, bounds.width - 12), height: 18)
        let border = NSBezierPath(roundedRect: barRect, xRadius: 4, yRadius: 4)
        NSColor.controlBackgroundColor.withAlphaComponent(0.85).setFill()
        border.fill()
        NSColor.separatorColor.setStroke()
        border.lineWidth = 1
        border.stroke()

        if value > 0 {
            NSGraphicsContext.saveGraphicsState()
            border.addClip()
            let fillRect = NSRect(x: barRect.minX, y: barRect.minY, width: barRect.width * min(max(value, 0), 1), height: barRect.height)
            NSColor.systemBlue.withAlphaComponent(0.85).setFill()
            fillRect.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        super.draw(dirtyRect)
    }
}

// MARK: - 可拉伸的滚动视图

final class StretchScrollView: NSScrollView {
    var onLayout: (() -> Void)?
    private(set) var isLayingOut = false

    override func layout() {
        isLayingOut = true
        super.layout()
        onLayout?()
        isLayingOut = false
    }
}

// MARK: - SwiftUI 桥

struct TorrentTable: NSViewRepresentable {
    let store: Store

    func makeCoordinator() -> TorrentTableController {
        TorrentTableController(store: store)
    }

    func makeNSView(context: Context) -> StretchScrollView {
        context.coordinator.container
    }

    func updateNSView(_ nsView: StretchScrollView, context: Context) {
        // 故意什么都不做：表格的重绘完全由 Store 的 tick 驱动，
        // 不经过 SwiftUI 的 diff，这正是要验证的隔离方式。
    }
}

// MARK: - 表格控制器

final class TorrentTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let store: Store
    let container = StretchScrollView()
    private let tableView = TorrentTableView()
    private var selectedIDs: [Int64] = []
    private var menuTargetIDs: [Int64] = []

    init(store: Store) {
        self.store = store
        super.init()
        setup()
        // 刷新一律排到下一个 runloop：tick 的 timer 可能正好在表格 layout /
        // 选中回调内部触发，直接 reload 会撞 "reentrant operation in delegate"。
        store.onRowsReset = { [weak self] in self?.scheduleReload(full: true) }
        store.onRowsValueChanged = { [weak self] changed in self?.scheduleReload(full: false, changed: changed) }
        reloadAll()
    }

    private func setup() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 24
        tableView.intercellSpacing = NSSize(width: 5, height: 0)
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.style = .fullWidth
        tableView.selectionHighlightStyle = .regular
        tableView.gridStyleMask = [.solidHorizontalGridLineMask]
        tableView.gridColor = NSColor.separatorColor.withAlphaComponent(0.12)
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        // 让 AppKit 自己把唯一的自适应列（名称）撑满剩余宽度——
        // 手动算列宽会在「侧栏/详情栏先布局、表格后布局」时拿到过期的 contentSize。
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.target = self
        tableView.doubleAction = #selector(handleDoubleClick)
        tableView.menuBuilder = { [weak self] in self?.buildMenu() }

        for spec in columnSpecs {
            let column = NSTableColumn(identifier: spec.identifier)
            column.title = spec.key.title
            column.width = spec.width
            column.minWidth = spec.key == .name ? 200 : 40
            column.resizingMask = spec.key == .name ? .autoresizingMask : .userResizingMask
            column.headerCell.alignment = spec.align
            column.sortDescriptorPrototype = NSSortDescriptor(key: spec.identifier.rawValue, ascending: true)
            tableView.addTableColumn(column)
        }

        tableView.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]

        container.documentView = tableView
        container.hasVerticalScroller = true
        container.hasHorizontalScroller = true
        container.drawsBackground = true
        container.autohidesScrollers = true
        // 列宽交给 columnAutoresizingStyle，无需在 layout 里手改（手改会撞布局递归）

        // 首次布局后选中第一行
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tableView.numberOfRows > 0 else { return }
            self.tableView.selectRowIndexes([0], byExtendingSelection: false)
            self.store.selectedID = self.store.rows.first
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, let window = self.tableView.window else { return }
            window.makeFirstResponder(self.tableView)
        }
    }

    private var stretchScheduled = false

    private func stretchNameColumn() {
        guard let nameColumn = tableView.tableColumns.first else { return }
        let fixed = tableView.tableColumns.dropFirst().reduce(CGFloat(0)) { $0 + $1.width }
        let target = max(190, container.contentSize.width - fixed)
        guard abs(nameColumn.width - target) > 0.5 else { return }

        if container.isLayingOut {
            // 改列宽会让 NSTableView 重新 tile，在 layout 内部直接改会撞
            // _NSDetectedLayoutRecursion，所以推迟到本轮布局结束之后。
            guard !stretchScheduled else { return }
            stretchScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.stretchScheduled = false
                self?.stretchNameColumn()
            }
        } else {
            nameColumn.width = target
        }
    }

    // MARK: 刷新

    private var pendingValueChanges = IndexSet()
    private var pendingFullReload = false
    private var reloadScheduled = false

    private func scheduleReload(full: Bool, changed: IndexSet = []) {
        if full { pendingFullReload = true } else { pendingValueChanges.formUnion(changed) }
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reloadScheduled = false
            let full = self.pendingFullReload
            let changed = self.pendingValueChanges
            self.pendingFullReload = false
            self.pendingValueChanges = []
            if full {
                self.reloadAll()
            } else {
                self.reloadVisible(changed)
            }
        }
    }

    private func reloadAll() {
        let start = CACurrentMediaTime()
        let keep = selectedIDs
        tableView.reloadData()
        if !keep.isEmpty {
            var indexes = IndexSet()
            for id in keep {
                if let row = store.rows.firstIndex(of: id) { indexes.insert(row) }
            }
            if !indexes.isEmpty {
                tableView.selectRowIndexes(indexes, byExtendingSelection: false)
            }
        }
        if tableView.selectedRow < 0, tableView.numberOfRows > 0 {
            let env = ProcessInfo.processInfo.environment["TORRENT_SELECT_ROW"].flatMap(Int.init)
            let row = min(max(env ?? 0, 0), tableView.numberOfRows - 1)
            tableView.selectRowIndexes([row], byExtendingSelection: false)
            store.selectedID = store.rows[row]
        }
        let ms = (CACurrentMediaTime() - start) * 1000
        store.recordPerf(ms)
        if ProcessInfo.processInfo.environment["TORRENT_UI_SELFTEST"] == "1" {
            print(String(format: "[perf] reloadAll rows=%d %.2fms", tableView.numberOfRows, ms))
        }
    }

    private func reloadVisible(_ changed: IndexSet) {
        guard !changed.isEmpty, tableView.numberOfRows > 0 else { return }
        let visible = tableView.rows(in: tableView.visibleRect)
        guard visible.length > 0 else { return }

        // 只刷新「视野内」的变更行——离线行的脏数据等滚回来再刷。
        let lower = max(0, visible.location)
        let upper = min(tableView.numberOfRows, visible.location + visible.length)
        let visibleRange = IndexSet(integersIn: lower..<max(lower, upper))
        let target = changed.intersection(visibleRange)
        guard !target.isEmpty else { return }

        let start = CACurrentMediaTime()
        let allColumns = IndexSet(integersIn: 0..<tableView.numberOfColumns)
        tableView.reloadData(forRowIndexes: target, columnIndexes: allColumns)
        store.recordPerf((CACurrentMediaTime() - start) * 1000)
    }

    // MARK: NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        store.rows.count
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let desc = tableView.sortDescriptors.first,
              let raw = desc.key,
              let spec = columnSpecs.first(where: { $0.identifier.rawValue == raw }) else { return }
        store.resetPerf()
        store.setSort(spec.key, ascending: desc.ascending)
    }

    // MARK: NSTableViewDelegate

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let t = store.torrent(at: row) else { return nil }

        switch tableColumn.identifier.rawValue {
        case "name":
            let cell = textCell(.init("cell.name"), mono: false, weight: .regular, size: 12.5, align: .left)
            let attr = NSMutableAttributedString()
            if let icon = statusIcon(t.status) {
                let attachment = NSTextAttachment()
                attachment.image = icon
                attachment.bounds = CGRect(x: 0, y: -2, width: 14, height: 13)
                attr.append(NSAttributedString(attachment: attachment))
                attr.append(NSAttributedString(string: "  "))
            }
            attr.append(NSAttributedString(string: t.name, attributes: [
                .foregroundColor: NSColor.labelColor,
                .font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
            ]))
            cell.textField?.attributedStringValue = attr
            cell.textField?.lineBreakMode = .byTruncatingTail
            return cell

        case "size", "totalSize":
            let cell = textCell(.init("cell.num"), mono: true, align: .right)
            cell.textField?.stringValue = Fmt.size(t.size)
            cell.textField?.textColor = .labelColor
            return cell

        case "progress":
            let id = NSUserInterfaceItemIdentifier("cell.progress")
            let cell: ProgressCellView
            if let reused = tableView.makeView(withIdentifier: id, owner: self) as? ProgressCellView {
                cell = reused
            } else {
                cell = ProgressCellView(frame: .zero)
                cell.identifier = id
            }
            cell.configure(t.progress, color: .systemBlue)
            return cell

        case "status":
            let cell = textCell(.init("cell.status"), mono: false, size: 12, align: .left)
            cell.textField?.stringValue = t.status.title
            cell.textField?.textColor = .labelColor
            return cell

        case "seeds":
            let cell = textCell(.init("cell.num"), mono: true, align: .right)
            let total = t.totalSeeds ?? t.seeds
            cell.textField?.stringValue = total > t.seeds ? "\(t.seeds) (\(total))" : "\(t.seeds)"
            cell.textField?.textColor = .labelColor
            return cell

        case "peers":
            let cell = textCell(.init("cell.num"), mono: true, align: .right)
            let total = t.totalPeers ?? t.peers
            cell.textField?.stringValue = total > t.peers ? "\(t.peers) (\(total))" : "\(t.peers)"
            cell.textField?.textColor = .labelColor
            return cell

        case "down":
            let cell = textCell(.init("cell.num"), mono: true, align: .right)
            cell.textField?.stringValue = Fmt.rate(t.downRate)
            cell.textField?.textColor = .labelColor
            return cell

        case "up":
            let cell = textCell(.init("cell.num"), mono: true, align: .right)
            cell.textField?.stringValue = Fmt.rate(t.upRate)
            cell.textField?.textColor = .labelColor
            return cell

        case "eta":
            let cell = textCell(.init("cell.num"), mono: true, align: .right)
            cell.textField?.stringValue = t.status == .seeding ? "∞" : (t.eta.map(Fmt.eta) ?? "—")
            cell.textField?.textColor = .labelColor
            return cell

        case "availability":
            let cell = textCell(.init("cell.num"), mono: true, align: .right)
            cell.textField?.stringValue = t.availability.map { String(format: "%.3f", $0) } ?? "N/A"
            cell.textField?.textColor = .labelColor
            return cell

        default:
            return nil
        }
    }

    private func statusIcon(_ status: TorrentStatus) -> NSImage? {
        let symbol: String
        let color: NSColor
        switch status {
        case .downloading:
            symbol = "arrow.down"; color = .systemGreen
        case .seeding:
            symbol = "arrow.up"; color = .systemGreen
        case .stalled:
            symbol = "hourglass"; color = .secondaryLabelColor
        case .paused:
            symbol = "pause.fill"; color = .secondaryLabelColor
        case .checking:
            symbol = "checkmark.circle.fill"; color = .systemOrange
        case .error:
            symbol = "exclamationmark.triangle.fill"; color = .systemRed
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
    }

    private func textCell(_ id: NSUserInterfaceItemIdentifier, mono: Bool, weight: NSFont.Weight = .regular, size: CGFloat = 12, align: NSTextAlignment = .left) -> NSTableCellView {
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            reused.textField?.alignment = align
            return reused
        }
        let cell = NSTableCellView()
        cell.identifier = id
        let field = NSTextField(labelWithString: "")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.lineBreakMode = .byTruncatingTail
        field.alignment = align
        field.font = mono
            ? .monospacedDigitSystemFont(ofSize: size, weight: weight)
            : .systemFont(ofSize: size, weight: weight)
        field.textColor = .labelColor
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let indexes = tableView.selectedRowIndexes
        selectedIDs = indexes.compactMap { $0 < store.rows.count ? store.rows[$0] : nil }
        store.selectedID = selectedIDs.first
    }

    @objc private func handleDoubleClick() {
        guard tableView.clickedRow >= 0 else { return }
        store.onRequestInspector?()
    }

    // MARK: 右键菜单（qb 的 UX 内核，但按 macOS 分组）

    @objc private func menuTogglePause() {
        let msg = store.togglePause(ids: menuTargetIDs)
        store.setLastAction(msg)
    }

    @objc private func menuForceAnnounce() {
        store.setLastAction("已强制汇报 \(menuTargetIDs.count) 个任务")
    }

    @objc private func menuRecheck() {
        store.setLastAction("已强制校验 \(menuTargetIDs.count) 个任务")
    }

    @objc private func menuCopyMagnet() {
        let lines = menuTargetIDs.compactMap { store.torrent(id: $0) }
            .map { "magnet:?xt=urn:btih:" + String(format: "%040llx", UInt64($0.id * 7919)) + "&dn=" + ($0.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "") }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        store.setLastAction("已复制 \(lines.count) 条磁力链接")
    }

    @objc private func menuReveal() {
        store.openDestinationFolder(ids: menuTargetIDs)
    }

    @objc private func menuSelectFiles() {
        guard let id = menuTargetIDs.first else { return }
        let name = store.torrent(id: id)?.name ?? "种子"
        store.onRequestFiles?(id, name)
    }

    @objc private func menuProperties() {
        store.onRequestInspector?()
    }

    @objc private func menuSetCategory(_ sender: NSMenuItem) {
        guard let category = sender.representedObject as? String else { return }
        store.setCategory(category, ids: menuTargetIDs)
        store.setLastAction("已设为分类「\(category)」")
    }

    @objc private func menuAddTag(_ sender: NSMenuItem) {
        guard let tag = sender.representedObject as? String else { return }
        store.addTag(tag, ids: menuTargetIDs)
        store.setLastAction("已加标签「\(tag)」")
    }

    private func buildMenu() -> NSMenu {
        menuTargetIDs = selectedIDs
        let ids = selectedIDs
        let anyPaused = ids.contains { store.torrent(id: $0)?.status == .paused }
        let menu = NSMenu()

        let pause = NSMenuItem(title: anyPaused ? "继续" : "暂停", action: #selector(menuTogglePause), keyEquivalent: "")
        pause.target = self
        menu.addItem(pause)

        let announce = NSMenuItem(title: "强制汇报", action: #selector(menuForceAnnounce), keyEquivalent: "")
        announce.target = self
        menu.addItem(announce)

        menu.addItem(.separator())

        let categoryMenu = NSMenuItem(title: "分类", action: nil, keyEquivalent: "")
        let categorySub = NSMenu()
        for c in store.sidebarCategories {
            let item = NSMenuItem(title: c, action: #selector(menuSetCategory(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = c
            categorySub.addItem(item)
        }
        categoryMenu.submenu = categorySub
        menu.addItem(categoryMenu)

        if !store.sidebarTags.isEmpty {
            let tagMenu = NSMenuItem(title: "标签", action: nil, keyEquivalent: "")
            let tagSub = NSMenu()
            for t in store.sidebarTags {
                let item = NSMenuItem(title: t, action: #selector(menuAddTag(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = t
                tagSub.addItem(item)
            }
            tagMenu.submenu = tagSub
            menu.addItem(tagMenu)
        }

        let files = NSMenuItem(title: "内容…", action: #selector(menuSelectFiles), keyEquivalent: "")
        files.target = self
        files.isEnabled = store.mode == .engine
        files.toolTip = store.mode == .engine ? "文件夹种子可以只下其中一部分" : "需要先启动 btengined"
        menu.addItem(files)

        let location = NSMenuItem(title: "打开保存文件夹", action: #selector(menuReveal), keyEquivalent: "")
        location.target = self
        menu.addItem(location)

        menu.addItem(.separator())

        let recheck = NSMenuItem(title: "强制校验", action: #selector(menuRecheck), keyEquivalent: "")
        recheck.target = self
        menu.addItem(recheck)

        menu.addItem(.separator())

        let copy = NSMenuItem(title: "复制磁力链接", action: #selector(menuCopyMagnet), keyEquivalent: "")
        copy.target = self
        menu.addItem(copy)

        menu.addItem(.separator())

        let props = NSMenuItem(title: "属性…", action: #selector(menuProperties), keyEquivalent: "")
        props.target = self
        menu.addItem(props)

        return menu
    }
}

// 让 NSTableView 的右键走自定义菜单
final class TorrentTableView: NSTableView {
    var menuBuilder: (() -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row >= 0 && !selectedRowIndexes.contains(row) {
            selectRowIndexes([row], byExtendingSelection: false)
        }
        if row < 0 { return nil }
        return menuBuilder?()
    }
}

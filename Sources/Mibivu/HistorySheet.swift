import AppKit
import RecorderCore

@MainActor
final class HistorySheet: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let history: RecordingHistory
    private let open: (Recording, UUID) -> Bool
    private let didRemove: (Set<UUID>) -> Void
    private let retry: () -> Void
    private let table = NSTableView()
    private let summary = label("正在读取录制历史…", size: 12, color: .secondaryLabelColor)
    private let notice = label("", size: 11, color: .secondaryLabelColor)
    private let openButton = NSButton(title: "打开录制", target: nil, action: nil)
    private let removeButton = NSButton(title: "删除选中", target: nil, action: nil)
    private let clearButton = NSButton(title: "清空历史…", target: nil, action: nil)
    private let retryButton = NSButton(title: "重试保存", target: nil, action: nil)
    private let dates = DateFormatter()
    private var snapshot: HistorySnapshot?
    private var entries: [HistoryEntry] = []
    private var busy = false
    private var refreshPending = false
    private var canOpen = false

    init(history: RecordingHistory, open: @escaping (Recording, UUID) -> Bool,
         didRemove: @escaping (Set<UUID>) -> Void, retry: @escaping () -> Void) {
        self.history = history
        self.open = open
        self.didRemove = didRemove
        self.retry = retry
        let sheet = NSWindow(contentRect: .init(x: 0, y: 0, width: 740, height: 438),
                             styleMask: [.titled], backing: .buffered, defer: false)
        super.init(window: sheet)
        sheet.title = "录制历史"
        sheet.isReleasedWhenClosed = false
        dates.dateStyle = .medium
        dates.timeStyle = .medium
        sheet.contentView = makeContent()
        updateButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func present(in parent: NSWindow) {
        guard let window, window.sheetParent == nil else { return }
        notice.stringValue = ""
        parent.beginSheet(window)
        refresh()
    }

    func setActions(canOpen: Bool, canRetry: Bool) {
        self.canOpen = canOpen
        retryButton.isHidden = !canRetry
        updateButtons()
    }

    func refresh() {
        guard window?.sheetParent != nil else { return }
        guard !busy else { refreshPending = true; return }
        startWork()
        Task {
            do { apply(try await history.list()) }
            catch {
                snapshot = nil
                summary.stringValue = "无法读取录制历史"
                notice.stringValue = error.localizedDescription
            }
            endWork()
        }
    }

    private func makeContent() -> NSView {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let title = label("录制历史", size: 23, weight: .semibold)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(openSelected)
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.rowHeight = 28
        table.style = .inset

        for (key, name, width) in [("app", "应用", 220.0), ("date", "录制时间", 176.0),
                                   ("duration", "时长", 64.0), ("peak", "内存峰值", 94.0),
                                   ("size", "数据大小", 102.0)] {
            let column = NSTableColumn(identifier: .init(key))
            column.title = name
            column.width = width
            column.minWidth = key == "app" ? 128 : width
            column.resizingMask = key == "app" ? [.autoresizingMask] : []
            table.addTableColumn(column)
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 255).isActive = true

        button(openButton, action: #selector(openSelected))
        button(removeButton, action: #selector(removeSelected))
        button(clearButton, action: #selector(clearAll))
        button(retryButton, action: #selector(retrySave))
        retryButton.isHidden = true
        openButton.keyEquivalent = "\r"
        let close = NSButton(title: "关闭", target: nil, action: nil)
        button(close, action: #selector(closeSheet))
        close.keyEquivalent = "\u{1b}"

        let buttons = horizontal([removeButton, clearButton, retryButton, spacer(), close, openButton], spacing: 8)
        let body = stack([title, summary, scroll, notice, buttons], spacing: 8)
        body.detachesHiddenViews = true
        stretchHorizontally(body)
        root.pin(body, inset: 17)
        return root
    }

    private func button(_ button: NSButton, action: Selector) {
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
    }

    private func apply(_ value: HistorySnapshot) {
        let selected = selectedIDs
        snapshot = value
        entries = value.entries
        table.reloadData()
        let indexes = IndexSet(entries.indices.filter { selected.contains(entries[$0].id) })
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        let bytes = entries.reduce(0.0) { $0 + Double($1.storedBytes) }
        if entries.isEmpty {
            summary.stringValue = value.unreadable.isEmpty ? "暂无已保存的录制" : "没有可打开的录制"
        } else {
            summary.stringValue = "\(entries.count) 条录制  ·  \(storageSize(UInt64(min(bytes, Double(Int64.max)))))"
        }
        if !value.unreadable.isEmpty {
            summary.stringValue += "  ·  \(value.unreadable.count) 条文件不可读"
        }
        updateButtons()
    }

    private var selectedIDs: Set<UUID> {
        Set(table.selectedRowIndexes.compactMap { entries.indices.contains($0) ? entries[$0].id : nil })
    }

    private func startWork() {
        busy = true
        updateButtons()
    }

    private func endWork() {
        busy = false
        updateButtons()
        if refreshPending {
            refreshPending = false
            refresh()
        }
    }

    private func updateButtons() {
        let selectedCount = selectedIDs.count
        openButton.isEnabled = !busy && canOpen && selectedCount == 1
        removeButton.isEnabled = !busy && selectedCount > 0
        clearButton.isEnabled = !busy && (snapshot?.identifiers.isEmpty == false)
        retryButton.isEnabled = !busy
    }

    @objc private func openSelected() {
        let selected = selectedIDs
        guard !busy, canOpen, selected.count == 1, let id = selected.first else { return }
        startWork()
        notice.stringValue = "正在打开录制…"
        Task {
            do {
                let value = try await history.load(id)
                if open(value, id) { closeSheet() }
                else { notice.stringValue = "请先结束当前录制，或处理尚未保存的录制。" }
            } catch {
                notice.stringValue = "无法打开录制 · \(error.localizedDescription)"
            }
            endWork()
        }
    }

    @objc private func removeSelected() { confirmDeletion(selectedIDs) }
    @objc private func clearAll() { confirmDeletion(snapshot?.identifiers ?? []) }
    @objc private func retrySave() { retry() }

    @objc private func closeSheet() {
        if let window, let parent = window.sheetParent { parent.endSheet(window) }
    }

    private func confirmDeletion(_ ids: Set<UUID>) {
        guard !busy, !ids.isEmpty, let window else { return }
        startWork()
        let alert = NSAlert()
        alert.messageText = "永久删除 \(ids.count) 条录制？"
        alert.informativeText = "这会清理本机保存的历史文件。已导出的 JSON 和 CSV 会保留。"
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "永久删除").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] reply in
            if reply == .alertSecondButtonReturn { self?.performDeletion(ids) }
            else { self?.endWork() }
        }
    }

    private func performDeletion(_ ids: Set<UUID>) {
        notice.stringValue = "正在清理历史…"
        Task {
            do {
                let result = try await history.remove(ids)
                didRemove(result.removed)
                apply(try await history.list())
                notice.stringValue = "已删除 \(result.removed.count) 条录制"
                if !result.failed.isEmpty { notice.stringValue += "  ·  \(result.failed.count) 条删除失败" }
            } catch {
                notice.stringValue = "清理历史失败 · \(error.localizedDescription)"
            }
            endWork()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = entries[row]
        let key = tableColumn?.identifier.rawValue
        let title: String
        switch key {
        case "date": title = dates.string(from: entry.startedAt)
        case "duration": title = Format.time(entry.duration)
        case "peak": title = Format.memory(entry.peakFootprint)
        case "size": title = storageSize(entry.storedBytes)
        default: title = entry.appName
        }
        let cell = label(title, size: 12, weight: key == "app" ? .medium : .regular, monospaced: key != "app")
        cell.lineBreakMode = .byTruncatingTail
        cell.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return centeredCell(cell)
    }

    private func storageSize(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }
}

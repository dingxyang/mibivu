import AppKit
import DiskCore

@MainActor
final class DiskCleanerView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var initialFocus: NSView { categoryTable }

    var onDiskChanged: (() -> Void)?

    private let cleaner = DiskCleaner()
    private let snapshotStore = ScanSnapshotStore.shared
    private let snapshotKey = "disk-cleaner"
    private var categories: [CleanupCategoryResult] = []
    private var selectedCategoryIndex: Int = 0
    private var lastScannedAt: Date?
    private var hasScannedOnce = false
    private var isShowingCachedSnapshot = false
    private var isBusy = false
    private var activeTask: Task<Void, Never>?

    private var canEditSelection: Bool {
        !isBusy && !isShowingCachedSnapshot
    }

    private let scanButton = NSButton()
    private let cleanButton = NSButton()
    private let selectSafeButton = NSButton()
    private let clearChecksButton = NSButton()
    private let progressBar = NSProgressIndicator()
    private let statusLabel = label("点击「开始扫描」检测可清理的缓存、日志与废纸篓空间", size: 12, color: .secondaryLabelColor)

    private let totalCard = MetricCard("扫描可清理总量", detail: "所有分类合计")
    private let selectedCard = MetricCard("已选清理大小", detail: "勾选项目合计")
    private let itemCountCard = MetricCard("已选清理项", detail: "默认仅移至废纸篓")
    private let availableCard = MetricCard("磁盘可用空间", detail: "当前主卷可用容量")

    private let categoryTable = NSTableView()
    private let itemTable = NSTableView()
    private let detailTitle = label("分类明细", size: 14, weight: .semibold)
    private let detailSubtitle = label("选择左侧分类查看具体文件与路径", size: 11, color: .secondaryLabelColor)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildUI()
        refreshDiskCard()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func activateIfNeeded() {
        refreshDiskCard()
        if !hasScannedOnce && !isBusy {
            if !loadCachedSnapshot() {
                startScan()
            }
        }
    }

    func triggerRescan() {
        refreshDiskCard()
        guard !isBusy else { return }
        startScan()
    }

    func cancelTasks() {
        activeTask?.cancel()
        activeTask = nil
    }

    private func buildUI() {
        let pane = NSScrollView()
        pane.drawsBackground = false
        pane.hasVerticalScroller = true
        pane.autohidesScrollers = true
        let doc = ScrollDocumentView()
        pane.documentView = doc
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.widthAnchor.constraint(equalTo: pane.contentView.widthAnchor).isActive = true
        let minDocHeight = doc.heightAnchor.constraint(greaterThanOrEqualTo: pane.contentView.heightAnchor)
        let idealDocHeight = doc.heightAnchor.constraint(equalTo: pane.contentView.heightAnchor)
        idealDocHeight.priority = NSLayoutConstraint.Priority(200)
        NSLayoutConstraint.activate([minDocHeight, idealDocHeight])

        let icon = NSImageView(image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = MibivuTheme.accentBright
        icon.symbolConfiguration = .init(pointSize: 28, weight: .semibold)
        icon.widthAnchor.constraint(equalToConstant: 42).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 42).isActive = true

        let title = label("磁盘清理", size: MibivuTheme.pageTitleSize, weight: .semibold)
        let subtitle = label("扫描应用缓存、日志、浏览器缓存、构建产物与废纸篓，安全释放磁盘空间。", size: 12, color: .secondaryLabelColor)
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let ident = horizontal([icon, stack([title, subtitle], spacing: 4)], spacing: 11)

        configureButton(scanButton, title: "开始扫描", symbol: "magnifyingglass", primary: false, action: #selector(handleScan))
        configureButton(cleanButton, title: "一键清理", symbol: "trash", primary: true, action: #selector(handleClean))
        cleanButton.isEnabled = false
        let header = horizontal([ident, spacer(), scanButton, cleanButton], spacing: 8)
        header.setHuggingPriority(.init(700), for: .vertical)
        header.setContentHuggingPriority(.init(700), for: .vertical)

        progressBar.style = .bar
        progressBar.isIndeterminate = true
        progressBar.controlSize = .small
        progressBar.isHidden = true
        progressBar.widthAnchor.constraint(equalToConstant: 140).isActive = true

        configureInline(selectSafeButton, title: "仅选安全项", action: #selector(selectSafeOnly))
        configureInline(clearChecksButton, title: "全部取消", action: #selector(clearAllChecks))
        let statusRow = horizontal([progressBar, statusLabel, spacer(), selectSafeButton, clearChecksButton], spacing: 8)
        statusRow.setHuggingPriority(.init(700), for: .vertical)
        statusRow.setContentHuggingPriority(.init(700), for: .vertical)

        let statsRow = horizontal([totalCard, selectedCard, itemCountCard, availableCard], spacing: 11)
        statsRow.distribution = .fillEqually
        statsRow.alignment = .height
        statsRow.heightAnchor.constraint(equalToConstant: 86).isActive = true

        configureDataTable(
            categoryTable,
            delegate: self,
            dataSource: self,
            columns: [
                ("check", "", 22, false),
                ("category", "清理分类", 140, true),
                ("count", "项数", 40, false),
                ("size", "体积", 74, false)
            ],
            rowHeight: 32
        )
        categoryTable.intercellSpacing = NSSize(width: 6, height: 0)
        categoryTable.usesAlternatingRowBackgroundColors = false
        categoryTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("count"))?.headerCell.alignment = .right
        categoryTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("size"))?.headerCell.alignment = .right

        configureDataTable(
            itemTable,
            delegate: self,
            dataSource: self,
            columns: [
                ("check", "", 22, false),
                ("name", "名称", 130, true),
                ("path", "路径", 150, true),
                ("modified", "修改日期", 82, false),
                ("size", "占用空间", 78, false),
                ("action", "操作", 42, false)
            ],
            rowHeight: 30
        )
        itemTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("size"))?.headerCell.alignment = .right
        itemTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("action"))?.headerCell.alignment = .center

        let catHeader = horizontal([label("扫描分类", size: 14, weight: .semibold), spacer()], spacing: 6)
        catHeader.setHuggingPriority(.init(700), for: .vertical)
        catHeader.setContentHuggingPriority(.init(700), for: .vertical)
        let catScroll = makeScrollableTable(categoryTable, minHeight: 360)
        catScroll.setContentHuggingPriority(.init(1), for: .vertical)
        let catContent = stack([catHeader, catScroll], spacing: 8)
        catContent.setHuggingPriority(.init(1), for: .vertical)
        stretchHorizontally(catContent)
        let catPanel = panelBox(catContent, inset: 10)
        catPanel.widthAnchor.constraint(equalToConstant: 348).isActive = true
        catPanel.setContentHuggingPriority(.init(1), for: .vertical)

        let itemHeader = stack([detailTitle, detailSubtitle], spacing: 2)
        itemHeader.setHuggingPriority(.init(700), for: .vertical)
        itemHeader.setContentHuggingPriority(.init(700), for: .vertical)
        let itemScroll = makeScrollableTable(itemTable, minHeight: 340)
        itemScroll.setContentHuggingPriority(.init(1), for: .vertical)
        let itemContent = stack([itemHeader, itemScroll], spacing: 8)
        itemContent.setHuggingPriority(.init(1), for: .vertical)
        stretchHorizontally(itemContent)
        let itemPanel = panelBox(itemContent, inset: 10)
        itemPanel.setContentHuggingPriority(.init(1), for: .vertical)

        let splitRow = horizontal([catPanel, itemPanel], spacing: 12)
        splitRow.alignment = .height
        splitRow.setHuggingPriority(.init(1), for: .vertical)
        splitRow.setContentHuggingPriority(.init(1), for: .vertical)
        itemPanel.widthAnchor.constraint(equalTo: splitRow.widthAnchor, constant: -360).isActive = true

        let note = label("提示：常规缓存与安装包将移入废纸篓以便随时恢复；「废纸篓」分类中的项目清理时将永久删除。", size: 11, color: .secondaryLabelColor)
        note.setContentHuggingPriority(.required, for: .vertical)

        let workspace = stack([header, statusRow, statsRow, splitRow, note], spacing: 13)
        stretchHorizontally(workspace)
        doc.pin(workspace, inset: 21)

        pin(pane, inset: 0)
    }

    private func configureButton(_ button: NSButton, title: String, symbol: String, primary: Bool, action: Selector) {
        button.title = title
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.setContentHuggingPriority(.required, for: .horizontal)
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            button.image = img
            button.imagePosition = .imageLeading
        }
        if primary {
            button.bezelColor = MibivuTheme.accent
        }
    }

    private func configureInline(_ button: NSButton, title: String, action: Selector) {
        button.title = title
        button.target = self
        button.action = action
        button.bezelStyle = .accessoryBarAction
        button.controlSize = .small
        button.setContentHuggingPriority(.required, for: .horizontal)
    }

    private func refreshDiskCard() {
        if let info = DiskVolumeInfo.current() {
            availableCard.valueLabel.stringValue = Format.diskSize(info.availableBytes)
            availableCard.detailLabel.stringValue = "\(info.volumeName) · 共 \(Format.diskSize(info.totalBytes))"
        } else {
            availableCard.valueLabel.stringValue = "—"
        }
    }

    private func reloadTablesPreservingCategorySelection() {
        categoryTable.reloadData()
        if categories.indices.contains(selectedCategoryIndex) {
            categoryTable.selectRowIndexes(IndexSet(integer: selectedCategoryIndex), byExtendingSelection: false)
        }
        itemTable.reloadData()
    }

    private func updateSummary() {
        let totalBytes = categories.reduce(0 as UInt64) { $0 &+ $1.totalBytes }
        let selectedBytes = categories.reduce(0 as UInt64) { $0 &+ $1.selectedBytes }
        let selectedCount = categories.reduce(0) { $0 + $1.selectedCount }
        let nonEmptyCats = categories.filter { !$0.items.isEmpty }.count
        let allowEdit = canEditSelection

        totalCard.valueLabel.stringValue = Format.diskSize(totalBytes)
        totalCard.detailLabel.stringValue = "\(nonEmptyCats) 个分类有可清理项"
        selectedCard.valueLabel.stringValue = Format.diskSize(selectedBytes)
        if isShowingCachedSnapshot {
            selectedCard.detailLabel.stringValue = isBusy ? "正在重新扫描…" : "需重新扫描后再选择清理"
        } else {
            selectedCard.detailLabel.stringValue = selectedBytes > 0 ? "所选项目大小" : "请勾选要清理的项目"
        }
        itemCountCard.valueLabel.stringValue = "\(selectedCount) 项"
        itemCountCard.detailLabel.stringValue = isShowingCachedSnapshot ? "历史结果仅预览，重新扫描后可清理" : "默认仅移至废纸篓"

        cleanButton.isEnabled = allowEdit && selectedCount > 0
        cleanButton.title = (!isShowingCachedSnapshot && selectedCount > 0) ? "清理已选 (\(Format.diskSize(selectedBytes)))" : "一键清理"
        cleanButton.toolTip = isShowingCachedSnapshot ? "当前显示历史扫描记录，请先点击「重新扫描」后再清理" : nil
        scanButton.isEnabled = !isBusy
        scanButton.title = hasScannedOnce ? "重新扫描" : "开始扫描"
        selectSafeButton.isEnabled = allowEdit && !categories.isEmpty
        clearChecksButton.isEnabled = allowEdit && selectedCount > 0

        if categories.indices.contains(selectedCategoryIndex) {
            let cat = categories[selectedCategoryIndex]
            detailTitle.stringValue = "\(cat.category.title)（\(cat.items.count) 项 · \(Format.diskSize(cat.totalBytes))）"
            detailSubtitle.stringValue = cat.category.subtitle
        } else {
            detailTitle.stringValue = "分类明细"
            detailSubtitle.stringValue = "选择左侧分类查看具体文件与路径"
        }
    }

    private func loadCachedSnapshot() -> Bool {
        guard let snapshot = snapshotStore.load([CleanupCategoryResult].self, key: snapshotKey),
              !snapshot.payload.isEmpty else {
            return false
        }
        categories = snapshot.payload.clearingSelections()
        lastScannedAt = snapshot.updatedAt
        hasScannedOnce = true
        isShowingCachedSnapshot = true
        if let firstNonEmpty = categories.firstIndex(where: { !$0.items.isEmpty }) {
            selectedCategoryIndex = firstNonEmpty
        } else {
            selectedCategoryIndex = 0
        }
        let total = categories.reduce(0 as UInt64) { $0 &+ $1.totalBytes }
        statusLabel.stringValue = "历史记录（\(Format.snapshotTime(snapshot.updatedAt))）· 共 \(Format.diskSize(total)) 可清理空间 · 重新扫描后可清理"
        reloadTablesPreservingCategorySelection()
        updateSummary()
        return true
    }

    private func saveSnapshot(at date: Date) {
        snapshotStore.saveInBackground(categories.clearingSelections(), key: snapshotKey, updatedAt: date)
    }

    @objc private func handleScan() {
        startScan()
    }

    private func startScan() {
        activeTask?.cancel()
        isBusy = true
        hasScannedOnce = true
        let previousCategory = categories.indices.contains(selectedCategoryIndex) ? categories[selectedCategoryIndex].category : nil
        let hasExisting = !categories.isEmpty
        progressBar.isHidden = false
        progressBar.startAnimation(nil)
        statusLabel.stringValue = hasExisting ? "正在后台更新磁盘可清理空间…" : "正在扫描磁盘可清理空间…"
        reloadTablesPreservingCategorySelection()
        updateSummary()

        let cleaner = self.cleaner
        let onProgress: @Sendable (CleanupCategory, String) -> Void = { [weak self] _, message in
            Task { @MainActor in
                guard let self, self.isBusy else { return }
                self.statusLabel.stringValue = message
            }
        }
        activeTask = Task { [weak self] in
            let scanned = await cleaner.scan(progress: onProgress)

            guard let self, !Task.isCancelled else { return }
            let now = Date()
            self.categories = scanned
            self.lastScannedAt = now
            self.isShowingCachedSnapshot = false
            if let previousCategory,
               let preservedIdx = scanned.firstIndex(where: { $0.category == previousCategory }) {
                self.selectedCategoryIndex = preservedIdx
            } else if let firstNonEmpty = scanned.firstIndex(where: { !$0.items.isEmpty }) {
                self.selectedCategoryIndex = firstNonEmpty
            } else {
                self.selectedCategoryIndex = 0
            }
            self.isBusy = false
            self.progressBar.stopAnimation(nil)
            self.progressBar.isHidden = true
            let total = scanned.reduce(0 as UInt64) { $0 &+ $1.totalBytes }
            self.statusLabel.stringValue = "扫描完成 · 共发现 \(Format.diskSize(total)) 可清理空间 · 更新于 \(Format.snapshotTime(now))"
            self.refreshDiskCard()
            self.reloadTablesPreservingCategorySelection()
            self.updateSummary()
            self.saveSnapshot(at: now)
        }
    }

    @objc private func handleClean() {
        guard canEditSelection else { return }
        let selectedItems = categories.flatMap { $0.items.filter(\.isSelected) }
        guard !selectedItems.isEmpty else { return }

        let totalBytes = selectedItems.reduce(0 as UInt64) { $0 &+ $1.sizeBytes }
        let permanentCount = selectedItems.filter(\.permanentDelete).count

        let runningBrowsers = runningSelectedBrowsers(in: selectedItems)
        let alert = NSAlert()
        alert.alertStyle = (permanentCount > 0 || !runningBrowsers.isEmpty) ? .warning : .informational
        alert.messageText = "确认清理选中的 \(selectedItems.count) 个项目？"
        var infoText: String
        if permanentCount > 0 {
            infoText = "所选项目共 \(Format.diskSize(totalBytes))。其中 \(permanentCount) 项来自废纸篓将被永久删除，其余项目将移入废纸篓。"
        } else {
            infoText = "所选项目共 \(Format.diskSize(totalBytes))。所有选中项目将安全移入废纸篓，清倒废纸篓前仍占用空间。"
        }
        if !runningBrowsers.isEmpty {
            infoText += "\n\n注意：检测到 \(runningBrowsers.joined(separator: "、")) 正在运行，建议先退出对应浏览器再清理缓存。"
        }
        alert.informativeText = infoText
        alert.addButton(withTitle: "开始清理").hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                guard let self, self.canEditSelection else { return }
                self.performClean(items: selectedItems)
            }
        }
    }

    private func performClean(items: [CleanupItem]) {
        isBusy = true
        progressBar.isHidden = false
        progressBar.startAnimation(nil)
        statusLabel.stringValue = "正在清理选中项目…"
        reloadTablesPreservingCategorySelection()
        updateSummary()

        let cleaner = self.cleaner
        let onProgress: @Sendable (Int, Int, CleanupItem) -> Void = { [weak self] current, total, item in
            Task { @MainActor in
                guard let self, self.isBusy else { return }
                self.statusLabel.stringValue = "正在清理 (\(current)/\(total))：\(item.name)"
            }
        }
        activeTask = Task { [weak self] in
            let report = await cleaner.clean(items: items, progress: onProgress)

            guard let self, !Task.isCancelled else { return }
            let failedPaths = Set(report.failures.map(\.item.path))
            let cleanedPaths = Set(items.map(\.path)).subtracting(failedPaths)

            for i in self.categories.indices {
                self.categories[i].items.removeAll { cleanedPaths.contains($0.path) }
            }

            self.isBusy = false
            self.progressBar.stopAnimation(nil)
            self.progressBar.isHidden = true

            self.statusLabel.stringValue = cleanupSummary(
                moved: report.movedCount, bytes: report.movedBytes, failed: report.failures.count,
                deleted: report.deletedCount, deletedBytes: report.deletedBytes
            )
            showCleanupFailures(report.failures.map { ($0.item.path, $0.reason) }, in: self.window)

            self.refreshDiskCard()
            self.categoryTable.reloadData()
            self.itemTable.reloadData()
            self.updateSummary()
            self.saveSnapshot(at: self.lastScannedAt ?? Date())
            self.onDiskChanged?()
        }
    }

    private func runningSelectedBrowsers(in items: [CleanupItem]) -> [String] {
        let browserMap: [String: (bundleID: String, title: String)] = [
            "Google Chrome 缓存": ("com.google.Chrome", "Google Chrome"),
            "Google Chrome Canary 缓存": ("com.google.Chrome.canary", "Chrome Canary"),
            "Microsoft Edge 缓存": ("com.microsoft.edgemac", "Microsoft Edge"),
            "Arc 浏览器缓存": ("company.thebrowser.Browser", "Arc"),
            "Brave 浏览器缓存": ("com.brave.Browser", "Brave"),
            "Firefox 缓存": ("org.mozilla.firefox", "Firefox"),
            "Safari 缓存": ("com.apple.Safari", "Safari")
        ]
        let runningIDs = Set(NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.compactMap(\.bundleIdentifier))
        var activeNames: [String] = []
        for item in items where item.category == .browserCaches {
            if let entry = browserMap[item.name], runningIDs.contains(entry.bundleID), !activeNames.contains(entry.title) {
                activeNames.append(entry.title)
            }
        }
        return activeNames
    }

    @objc private func selectSafeOnly() {
        guard canEditSelection else { return }
        for i in categories.indices {
            let isSafe = categories[i].category.safety == .safe
            for j in categories[i].items.indices {
                categories[i].items[j].isSelected = isSafe
            }
        }
        reloadTablesPreservingCategorySelection()
        updateSummary()
    }

    @objc private func clearAllChecks() {
        guard canEditSelection else { return }
        for i in categories.indices {
            for j in categories[i].items.indices {
                categories[i].items[j].isSelected = false
            }
        }
        reloadTablesPreservingCategorySelection()
        updateSummary()
    }

    @objc private func toggleCategoryCheck(_ sender: NSButton) {
        guard canEditSelection else { return }
        let index = sender.tag
        guard categories.indices.contains(index) else { return }
        let selected = sender.state == .on
        for j in categories[index].items.indices {
            categories[index].items[j].isSelected = selected
        }
        categoryTable.reloadData()
        if categories.indices.contains(selectedCategoryIndex) {
            categoryTable.selectRowIndexes(IndexSet(integer: selectedCategoryIndex), byExtendingSelection: false)
        }
        if index == selectedCategoryIndex {
            itemTable.reloadData()
        }
        updateSummary()
    }

    @objc private func toggleItemCheck(_ sender: NSButton) {
        guard canEditSelection else { return }
        let row = sender.tag
        guard categories.indices.contains(selectedCategoryIndex),
              categories[selectedCategoryIndex].items.indices.contains(row) else { return }
        categories[selectedCategoryIndex].items[row].isSelected = sender.state == .on
        categoryTable.reloadData()
        if categories.indices.contains(selectedCategoryIndex) {
            categoryTable.selectRowIndexes(IndexSet(integer: selectedCategoryIndex), byExtendingSelection: false)
        }
        updateSummary()
    }

    @objc private func revealItem(_ sender: NSButton) {
        let row = sender.tag
        guard categories.indices.contains(selectedCategoryIndex),
              categories[selectedCategoryIndex].items.indices.contains(row) else { return }
        revealInFinder(categories[selectedCategoryIndex].items[row].path)
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === categoryTable {
            return categories.count
        }
        guard categories.indices.contains(selectedCategoryIndex) else { return 0 }
        return categories[selectedCategoryIndex].items.count
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard notification.object as? NSTableView === categoryTable else { return }
        let row = categoryTable.selectedRow
        guard categories.indices.contains(row) else { return }
        selectedCategoryIndex = row
        itemTable.reloadData()
        updateSummary()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let colID = tableColumn?.identifier.rawValue ?? ""

        if tableView === categoryTable {
            let cat = categories[row]
            switch colID {
            case "check":
                let cb = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleCategoryCheck(_:)))
                cb.tag = row
                cb.controlSize = .small
                cb.isEnabled = canEditSelection && !cat.items.isEmpty
                if cat.items.isEmpty || cat.selectedCount == 0 {
                    cb.state = .off
                } else if cat.selectedCount == cat.items.count {
                    cb.state = .on
                } else {
                    cb.allowsMixedState = true
                    cb.state = .mixed
                }
                return centeredCell(cb, centerX: true)
            case "category":
                let icon = NSImageView(image: NSImage(systemSymbolName: cat.category.symbolName, accessibilityDescription: nil) ?? NSImage())
                icon.contentTintColor = cat.category.safety == .safe ? MibivuTheme.accentBright : MibivuTheme.warning
                icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
                icon.heightAnchor.constraint(equalToConstant: 16).isActive = true
                let name = label(cat.category.title, size: 12, weight: .medium)
                name.lineBreakMode = .byTruncatingTail
                name.toolTip = "\(cat.category.title) · \(cat.items.count) 项 · \(cat.category.safety.label)"
                name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                return horizontal([icon, name], spacing: 6)
            case "count":
                let field = label("\(cat.items.count)", size: 11, color: .secondaryLabelColor, monospaced: true)
                field.alignment = .right
                return centeredCell(field, trailing: true)
            default:
                let field = label(Format.diskSize(cat.totalBytes), size: 11, weight: .medium, monospaced: true)
                field.alignment = .right
                return centeredCell(field, trailing: true)
            }
        }

        let item = categories[selectedCategoryIndex].items[row]
        switch colID {
        case "check":
            let cb = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleItemCheck(_:)))
            cb.tag = row
            cb.controlSize = .small
            cb.state = item.isSelected ? .on : .off
            cb.isEnabled = canEditSelection
            return centeredCell(cb, centerX: true)
        case "name":
            let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: item.path))
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 18).isActive = true
            let name = label(item.name, size: 12, weight: .medium)
            name.lineBreakMode = .byTruncatingTail
            name.toolTip = item.name
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return horizontal([icon, name], spacing: 6)
        case "path":
            let pathText = label(item.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), size: 11, color: .secondaryLabelColor)
            pathText.lineBreakMode = .byTruncatingMiddle
            pathText.toolTip = item.path
            pathText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return centeredCell(pathText)
        case "modified":
            return centeredCell(label(Format.shortDate(item.modifiedDate), size: 11, color: .secondaryLabelColor, monospaced: true))
        case "size":
            let field = label(Format.diskSize(item.sizeBytes), size: 11, weight: .medium, monospaced: true)
            field.alignment = .right
            return centeredCell(field, trailing: true)
        default:
            let btn = makeInlineButton("", symbol: "folder", target: self, action: #selector(revealItem(_:)))
            btn.tag = row
            btn.toolTip = "在访达中显示"
            return centeredCell(btn, centerX: true)
        }
    }
}

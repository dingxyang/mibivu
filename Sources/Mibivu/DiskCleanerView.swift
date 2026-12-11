import AppKit
import DiskCore

@MainActor
final class DiskCleanerView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var onDiskChanged: (() -> Void)?

    private let cleaner = DiskCleaner()
    private var categories: [CleanupCategoryResult] = []
    private var selectedCategoryIndex: Int = 0
    private var hasScannedOnce = false
    private var isBusy = false
    private var activeTask: Task<Void, Never>?

    private let scanButton = NSButton()
    private let cleanButton = NSButton()
    private let selectSafeButton = NSButton()
    private let clearChecksButton = NSButton()
    private let progressBar = NSProgressIndicator()
    private let statusLabel = label("点击「开始扫描」检测可释放的缓存、日志与废纸篓空间", size: 12, color: .secondaryLabelColor)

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
            startScan()
        }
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

        let icon = NSImageView(image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = MibivuTheme.accentBright
        icon.symbolConfiguration = .init(pointSize: 28, weight: .semibold)
        icon.widthAnchor.constraint(equalToConstant: 42).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 42).isActive = true

        let title = label("磁盘清理", size: 26, weight: .semibold)
        let subtitle = label("扫描应用缓存、日志、浏览器缓存、构建产物与废纸篓，安全释放磁盘空间。", size: 12, color: .secondaryLabelColor)
        subtitle.lineBreakMode = .byTruncatingTail
        let ident = horizontal([icon, stack([title, subtitle], spacing: 4)], spacing: 11)

        configureButton(scanButton, title: "开始扫描", symbol: "magnifyingglass", primary: false, action: #selector(handleScan))
        configureButton(cleanButton, title: "一键清理", symbol: "trash", primary: true, action: #selector(handleClean))
        cleanButton.isEnabled = false
        let header = horizontal([ident, spacer(), scanButton, cleanButton], spacing: 8)

        progressBar.style = .bar
        progressBar.isIndeterminate = true
        progressBar.controlSize = .small
        progressBar.isHidden = true
        progressBar.widthAnchor.constraint(equalToConstant: 140).isActive = true

        configureInline(selectSafeButton, title: "仅选安全项", action: #selector(selectSafeOnly))
        configureInline(clearChecksButton, title: "全部取消", action: #selector(clearAllChecks))
        let statusRow = horizontal([progressBar, statusLabel, spacer(), selectSafeButton, clearChecksButton], spacing: 8)

        let statsRow = horizontal([totalCard, selectedCard, itemCountCard, availableCard], spacing: 11)
        statsRow.distribution = .fillEqually
        statsRow.alignment = .height
        statsRow.heightAnchor.constraint(equalToConstant: 86).isActive = true

        configureDataTable(
            categoryTable,
            delegate: self,
            dataSource: self,
            columns: [
                ("check", "", 26, false),
                ("category", "清理分类", 170, true),
                ("size", "体积", 82, false)
            ],
            rowHeight: 42
        )

        configureDataTable(
            itemTable,
            delegate: self,
            dataSource: self,
            columns: [
                ("check", "", 26, false),
                ("name", "名称与路径", 220, true),
                ("modified", "修改日期", 88, false),
                ("size", "占用空间", 86, false),
                ("action", "操作", 48, false)
            ],
            rowHeight: 38
        )

        let catHeader = horizontal([label("扫描分类", size: 14, weight: .semibold), spacer()], spacing: 6)
        let catContent = stack([catHeader, makeScrollableTable(categoryTable, height: 390)], spacing: 8)
        stretchHorizontally(catContent)
        let catPanel = panelBox(catContent, inset: 10)
        catPanel.widthAnchor.constraint(equalToConstant: 318).isActive = true

        let itemHeader = stack([detailTitle, detailSubtitle], spacing: 2)
        let itemContent = stack([itemHeader, makeScrollableTable(itemTable, height: 374)], spacing: 8)
        stretchHorizontally(itemContent)
        let itemPanel = panelBox(itemContent, inset: 10)

        let splitRow = horizontal([catPanel, itemPanel], spacing: 12)
        splitRow.alignment = .top
        itemPanel.widthAnchor.constraint(equalTo: splitRow.widthAnchor, constant: -330).isActive = true

        let note = label("提示：常规缓存与安装包将移入废纸篓以便随时恢复；「废纸篓」分类中的项目清理时将永久删除。", size: 11, color: .secondaryLabelColor)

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

    private func updateSummary() {
        let totalBytes = categories.reduce(0 as UInt64) { $0 &+ $1.totalBytes }
        let selectedBytes = categories.reduce(0 as UInt64) { $0 &+ $1.selectedBytes }
        let selectedCount = categories.reduce(0) { $0 + $1.selectedCount }
        let nonEmptyCats = categories.filter { !$0.items.isEmpty }.count

        totalCard.valueLabel.stringValue = Format.diskSize(totalBytes)
        totalCard.detailLabel.stringValue = "\(nonEmptyCats) 个分类有可清理项"
        selectedCard.valueLabel.stringValue = Format.diskSize(selectedBytes)
        selectedCard.detailLabel.stringValue = selectedBytes > 0 ? "准备释放空间" : "请勾选要清理的项目"
        itemCountCard.valueLabel.stringValue = "\(selectedCount) 项"

        cleanButton.isEnabled = !isBusy && selectedCount > 0
        cleanButton.title = selectedCount > 0 ? "清理已选 (\(Format.diskSize(selectedBytes)))" : "一键清理"
        scanButton.isEnabled = !isBusy
        scanButton.title = hasScannedOnce ? "重新扫描" : "开始扫描"
        selectSafeButton.isEnabled = !isBusy && !categories.isEmpty
        clearChecksButton.isEnabled = !isBusy && selectedCount > 0

        if categories.indices.contains(selectedCategoryIndex) {
            let cat = categories[selectedCategoryIndex]
            detailTitle.stringValue = "\(cat.category.title)（\(cat.items.count) 项 · \(Format.diskSize(cat.totalBytes))）"
            detailSubtitle.stringValue = cat.category.subtitle
        } else {
            detailTitle.stringValue = "分类明细"
            detailSubtitle.stringValue = "选择左侧分类查看具体文件与路径"
        }
    }

    @objc private func handleScan() {
        startScan()
    }

    private func startScan() {
        activeTask?.cancel()
        isBusy = true
        hasScannedOnce = true
        progressBar.isHidden = false
        progressBar.startAnimation(nil)
        statusLabel.stringValue = "正在扫描磁盘可清理空间…"
        updateSummary()

        let cleaner = self.cleaner
        activeTask = Task {
            let scanned = await Task.detached(priority: .userInitiated) {
                await cleaner.scan { _, message in
                    Task { @MainActor [weak self] in
                        self?.statusLabel.stringValue = message
                    }
                }
            }.value

            guard !Task.isCancelled else { return }
            self.categories = scanned
            if let firstNonEmpty = scanned.firstIndex(where: { !$0.items.isEmpty }) {
                self.selectedCategoryIndex = firstNonEmpty
            } else {
                self.selectedCategoryIndex = 0
            }
            self.isBusy = false
            self.progressBar.stopAnimation(nil)
            self.progressBar.isHidden = true
            let total = scanned.reduce(0 as UInt64) { $0 &+ $1.totalBytes }
            self.statusLabel.stringValue = "扫描完成 · 共发现 \(Format.diskSize(total)) 可清理空间"
            self.refreshDiskCard()
            self.categoryTable.reloadData()
            if self.categories.indices.contains(self.selectedCategoryIndex) {
                self.categoryTable.selectRowIndexes(IndexSet(integer: self.selectedCategoryIndex), byExtendingSelection: false)
            }
            self.itemTable.reloadData()
            self.updateSummary()
        }
    }

    @objc private func handleClean() {
        let selectedItems = categories.flatMap { $0.items.filter(\.isSelected) }
        guard !selectedItems.isEmpty else { return }

        let totalBytes = selectedItems.reduce(0 as UInt64) { $0 &+ $1.sizeBytes }
        let permanentCount = selectedItems.filter(\.permanentDelete).count

        let alert = NSAlert()
        alert.alertStyle = permanentCount > 0 ? .warning : .informational
        alert.messageText = "确认清理选中的 \(selectedItems.count) 个项目？"
        if permanentCount > 0 {
            alert.informativeText = "预计释放 \(Format.diskSize(totalBytes))。其中 \(permanentCount) 项来自废纸篓将被永久删除，其余项目将移入废纸篓。"
        } else {
            alert.informativeText = "预计释放 \(Format.diskSize(totalBytes))。所有选中项目将安全移入废纸篓，需要时可在废纸篓中恢复。"
        }
        alert.addButton(withTitle: "开始清理").hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                self?.performClean(items: selectedItems)
            }
        }
    }

    private func performClean(items: [CleanupItem]) {
        isBusy = true
        progressBar.isHidden = false
        progressBar.startAnimation(nil)
        statusLabel.stringValue = "正在清理选中项目…"
        updateSummary()

        let cleaner = self.cleaner
        activeTask = Task {
            let report = await Task.detached(priority: .userInitiated) {
                await cleaner.clean(items: items) { current, total, item in
                    Task { @MainActor [weak self] in
                        self?.statusLabel.stringValue = "正在清理 (\(current)/\(total))：\(item.name)"
                    }
                }
            }.value

            guard !Task.isCancelled else { return }
            let failedPaths = Set(report.failures.map(\.item.path))
            let cleanedPaths = Set(items.map(\.path)).subtracting(failedPaths)

            for i in self.categories.indices {
                self.categories[i].items.removeAll { cleanedPaths.contains($0.path) }
            }

            self.isBusy = false
            self.progressBar.stopAnimation(nil)
            self.progressBar.isHidden = true

            if report.failures.isEmpty {
                self.statusLabel.stringValue = "清理完成 · 已处理 \(report.removedCount) 项，释放约 \(Format.diskSize(report.freedBytes))"
            } else {
                self.statusLabel.stringValue = "已清理 \(report.removedCount) 项（释放 \(Format.diskSize(report.freedBytes))），\(report.failures.count) 项因权限或占用跳过"
            }

            self.refreshDiskCard()
            self.categoryTable.reloadData()
            self.itemTable.reloadData()
            self.updateSummary()
            self.onDiskChanged?()
        }
    }

    @objc private func selectSafeOnly() {
        for i in categories.indices {
            let isSafe = categories[i].category.safety == .safe
            for j in categories[i].items.indices {
                categories[i].items[j].isSelected = isSafe
            }
        }
        categoryTable.reloadData()
        itemTable.reloadData()
        updateSummary()
    }

    @objc private func clearAllChecks() {
        for i in categories.indices {
            for j in categories[i].items.indices {
                categories[i].items[j].isSelected = false
            }
        }
        categoryTable.reloadData()
        itemTable.reloadData()
        updateSummary()
    }

    @objc private func toggleCategoryCheck(_ sender: NSButton) {
        let index = sender.tag
        guard categories.indices.contains(index) else { return }
        let selected = sender.state == .on
        for j in categories[index].items.indices {
            categories[index].items[j].isSelected = selected
        }
        categoryTable.reloadData()
        if index == selectedCategoryIndex {
            itemTable.reloadData()
        }
        updateSummary()
    }

    @objc private func toggleItemCheck(_ sender: NSButton) {
        let row = sender.tag
        guard categories.indices.contains(selectedCategoryIndex),
              categories[selectedCategoryIndex].items.indices.contains(row) else { return }
        categories[selectedCategoryIndex].items[row].isSelected = sender.state == .on
        categoryTable.reloadData()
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
                cb.isEnabled = !isBusy && !cat.items.isEmpty
                if cat.items.isEmpty || cat.selectedCount == 0 {
                    cb.state = .off
                } else if cat.selectedCount == cat.items.count {
                    cb.state = .on
                } else {
                    cb.allowsMixedState = true
                    cb.state = .mixed
                }
                return cb
            case "category":
                let icon = NSImageView(image: NSImage(systemSymbolName: cat.category.symbolName, accessibilityDescription: nil) ?? NSImage())
                icon.contentTintColor = cat.category.safety == .safe ? MibivuTheme.accentBright : MibivuTheme.warning
                icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
                icon.heightAnchor.constraint(equalToConstant: 18).isActive = true
                let name = label(cat.category.title, size: 12, weight: .medium)
                name.lineBreakMode = .byTruncatingTail
                let sub = label("\(cat.items.count) 项 · \(cat.category.safety.label)", size: 10, color: .secondaryLabelColor)
                return horizontal([icon, stack([name, sub], spacing: 1), spacer()], spacing: 7)
            default:
                let field = label(Format.diskSize(cat.totalBytes), size: 11, weight: .medium, monospaced: true)
                field.alignment = .right
                return field
            }
        }

        let item = categories[selectedCategoryIndex].items[row]
        switch colID {
        case "check":
            let cb = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleItemCheck(_:)))
            cb.tag = row
            cb.controlSize = .small
            cb.state = item.isSelected ? .on : .off
            cb.isEnabled = !isBusy
            return cb
        case "name":
            let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: item.path))
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
            let name = label(item.name, size: 12, weight: .medium)
            name.lineBreakMode = .byTruncatingTail
            let pathText = label(item.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), size: 10, color: .secondaryLabelColor)
            pathText.lineBreakMode = .byTruncatingMiddle
            let cell = horizontal([icon, stack([name, pathText], spacing: 1)], spacing: 7)
            cell.toolTip = item.path
            return cell
        case "modified":
            return label(Format.shortDate(item.modifiedDate), size: 11, color: .secondaryLabelColor, monospaced: true)
        case "size":
            let field = label(Format.diskSize(item.sizeBytes), size: 11, weight: .medium, monospaced: true)
            field.alignment = .right
            return field
        default:
            let btn = makeInlineButton("", symbol: "folder", target: self, action: #selector(revealItem(_:)))
            btn.tag = row
            btn.toolTip = "在访达中显示"
            return btn
        }
    }
}

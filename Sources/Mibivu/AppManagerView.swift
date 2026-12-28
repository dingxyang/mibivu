import AppKit
import DiskCore

@MainActor
final class AppManagerView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    var initialFocus: NSView { searchField }

    var onDiskChanged: (() -> Void)?

    private enum SortMode: Int {
        case totalSize = 0
        case bundleSize = 1
        case relatedSize = 2
        case name = 3
    }

    private let manager = AppManager()
    private let snapshotStore = ScanSnapshotStore.shared
    private let snapshotKey = "app-manager"
    private var allApps: [InstalledApp] = []
    private var filteredApps: [InstalledApp] = []
    private var selectedAppID: String?
    private var sortMode: SortMode = .totalSize
    private var lastScannedAt: Date?
    private var hasScannedOnce = false
    private var isBusy = false
    private var activeTask: Task<Void, Never>?

    private let searchField = NSSearchField()
    private let sortControl = NSSegmentedControl(labels: ["按总占用", "按本体", "按关联数据", "按名称"], trackingMode: .selectOne, target: nil, action: nil)
    private let scanButton = NSButton()
    private let progressBar = NSProgressIndicator()
    private let statusLabel = label("扫描 /Applications 与 ~/Applications 中的应用及关联数据", size: 12, color: .secondaryLabelColor)

    private let appCountCard = MetricCard("已安装应用", detail: "本地 .app 应用数")
    private let totalSizeCard = MetricCard("总占用空间", detail: "应用本体 + 关联数据")
    private let relatedSizeCard = MetricCard("关联数据与缓存", detail: "~/Library 中的残留与缓存")
    private let runningCard = MetricCard("运行中应用", detail: "卸载前需先退出")

    private let appTable = NSTableView()
    private let relatedTable = NSTableView()

    // Inspector views
    private let inspectorIcon = NSImageView()
    private let inspectorName = label("选择一个应用", size: 16, weight: .semibold)
    private let inspectorMeta = label("点击左侧应用查看本体与关联文件明细", size: 11, color: .secondaryLabelColor)
    private let revealAppButton = NSButton()
    private let cleanCacheButton = NSButton()
    private let uninstallButton = NSButton()
    private let relatedSummary = label("", size: 11, color: .secondaryLabelColor)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func activateIfNeeded() {
        if !hasScannedOnce && !isBusy {
            if !loadCachedSnapshot() {
                startScan()
            }
        } else if !isBusy && !allApps.isEmpty {
            refreshRunningStates()
        }
    }

    func triggerRescan() {
        guard !isBusy else { return }
        startScan()
    }

    func focusSearch() {
        window?.makeFirstResponder(searchField)
    }

    func cancelTasks() {
        activeTask?.cancel()
        activeTask = nil
    }

    private var selectedApp: InstalledApp? {
        guard let selectedAppID else { return nil }
        return allApps.first { $0.id == selectedAppID }
    }

    private func buildUI() {
        let icon = NSImageView(image: NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = MibivuTheme.accentBright
        icon.symbolConfiguration = .init(pointSize: 28, weight: .semibold)
        icon.widthAnchor.constraint(equalToConstant: 42).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 42).isActive = true

        let title = label("软件管理", size: MibivuTheme.pageTitleSize, weight: .semibold)
        let subtitle = label("查看已安装应用体积与 ~/Library 关联数据，支持一键清缓存与彻底卸载。", size: 12, color: .secondaryLabelColor)
        subtitle.lineBreakMode = .byTruncatingTail
        let ident = horizontal([icon, stack([title, subtitle], spacing: 4)], spacing: 11)

        scanButton.title = "扫描应用"
        scanButton.target = self
        scanButton.action = #selector(handleScan)
        scanButton.bezelStyle = .rounded
        scanButton.controlSize = .large
        scanButton.bezelColor = MibivuTheme.accent
        scanButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        scanButton.imagePosition = .imageLeading
        scanButton.setContentHuggingPriority(.required, for: .horizontal)

        let header = horizontal([ident, spacer(), scanButton], spacing: 8)

        searchField.placeholderString = "搜索应用名称或 Bundle ID"
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.widthAnchor.constraint(equalToConstant: 230).isActive = true

        sortControl.selectedSegment = 0
        sortControl.target = self
        sortControl.action = #selector(changeSort(_:))
        sortControl.controlSize = .small

        progressBar.style = .bar
        progressBar.isIndeterminate = true
        progressBar.controlSize = .small
        progressBar.isHidden = true
        progressBar.widthAnchor.constraint(equalToConstant: 110).isActive = true

        let toolbar = horizontal([searchField, sortControl, spacer(), progressBar, statusLabel], spacing: 8)

        let statsRow = horizontal([appCountCard, totalSizeCard, relatedSizeCard, runningCard], spacing: 11)
        statsRow.distribution = .fillEqually
        statsRow.alignment = .height
        statsRow.heightAnchor.constraint(equalToConstant: 86).isActive = true

        configureDataTable(
            appTable,
            delegate: self,
            dataSource: self,
            columns: [
                ("app", "应用", 160, true),
                ("bundleID", "Bundle ID", 190, true),
                ("status", "状态", 66, false),
                ("version", "版本", 68, false),
                ("bundle", "应用本体", 78, false),
                ("related", "关联数据", 78, false),
                ("total", "总占用", 82, false)
            ],
            rowHeight: 30
        )
        appTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("status"))?.headerCell.alignment = .center
        appTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("bundle"))?.headerCell.alignment = .right
        appTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("related"))?.headerCell.alignment = .right
        appTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("total"))?.headerCell.alignment = .right

        let appListHeader = horizontal([label("已安装应用列表", size: 14, weight: .semibold), spacer()], spacing: 6)
        appListHeader.setHuggingPriority(.init(700), for: .vertical)
        appListHeader.setContentHuggingPriority(.required, for: .vertical)
        let appScroll = makeScrollableTable(appTable, minHeight: 180)
        appScroll.setContentHuggingPriority(.init(1), for: .vertical)
        let appListContent = stack([appListHeader, appScroll], spacing: 8)
        appListContent.setHuggingPriority(.init(1), for: .vertical)
        stretchHorizontally(appListContent)
        let appListPanel = panelBox(appListContent, inset: 10)
        appListPanel.setContentHuggingPriority(.init(1), for: .vertical)

        // Bottom inspector panel
        inspectorIcon.imageScaling = .scaleProportionallyUpOrDown
        inspectorIcon.widthAnchor.constraint(equalToConstant: 36).isActive = true
        inspectorIcon.heightAnchor.constraint(equalToConstant: 36).isActive = true
        inspectorIcon.image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
        inspectorIcon.contentTintColor = .tertiaryLabelColor

        inspectorName.lineBreakMode = .byTruncatingTail
        inspectorMeta.lineBreakMode = .byTruncatingMiddle

        revealAppButton.title = "访达中显示"
        revealAppButton.target = self
        revealAppButton.action = #selector(revealSelectedApp)
        revealAppButton.bezelStyle = .rounded
        revealAppButton.controlSize = .regular
        revealAppButton.isEnabled = false

        cleanCacheButton.title = "清理缓存"
        cleanCacheButton.target = self
        cleanCacheButton.action = #selector(cleanSelectedAppCaches)
        cleanCacheButton.bezelStyle = .rounded
        cleanCacheButton.controlSize = .regular
        cleanCacheButton.isEnabled = false

        uninstallButton.title = "彻底卸载"
        uninstallButton.target = self
        uninstallButton.action = #selector(uninstallSelectedApp)
        uninstallButton.bezelStyle = .rounded
        uninstallButton.controlSize = .regular
        uninstallButton.bezelColor = MibivuTheme.danger
        uninstallButton.isEnabled = false

        let inspectorHeader = horizontal([
            inspectorIcon,
            stack([inspectorName, inspectorMeta], spacing: 2),
            spacer(),
            revealAppButton,
            cleanCacheButton,
            uninstallButton
        ], spacing: 8)

        configureDataTable(
            relatedTable,
            delegate: self,
            dataSource: self,
            columns: [
                ("check", "", 26, false),
                ("kind", "类型", 84, false),
                ("name", "名称", 160, true),
                ("path", "路径", 240, true),
                ("size", "体积", 82, false),
                ("action", "操作", 48, false)
            ],
            rowHeight: 30
        )
        relatedTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("kind"))?.headerCell.alignment = .center
        relatedTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("size"))?.headerCell.alignment = .right
        relatedTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("action"))?.headerCell.alignment = .center

        inspectorHeader.setHuggingPriority(.init(700), for: .vertical)
        inspectorHeader.setContentHuggingPriority(.required, for: .vertical)
        relatedSummary.setContentHuggingPriority(.required, for: .vertical)
        let relatedScroll = makeScrollableTable(relatedTable, minHeight: 140)
        relatedScroll.setContentHuggingPriority(.init(1), for: .vertical)
        let inspectorContent = stack([
            inspectorHeader,
            relatedSummary,
            relatedScroll
        ], spacing: 8)
        inspectorContent.setHuggingPriority(.init(1), for: .vertical)
        stretchHorizontally(inspectorContent)
        let inspectorPanel = panelBox(inspectorContent, inset: 10)
        inspectorPanel.setContentHuggingPriority(.init(1), for: .vertical)

        header.setHuggingPriority(.init(700), for: .vertical)
        header.setContentHuggingPriority(.required, for: .vertical)
        toolbar.setHuggingPriority(.init(700), for: .vertical)
        toolbar.setContentHuggingPriority(.required, for: .vertical)
        statsRow.setHuggingPriority(.init(700), for: .vertical)
        statsRow.setContentHuggingPriority(.required, for: .vertical)

        let workspace = stack([header, toolbar, statsRow, appListPanel, inspectorPanel], spacing: 13)
        stretchHorizontally(workspace)
        pin(workspace, inset: 21)

        let ratio = appScroll.heightAnchor.constraint(equalTo: relatedScroll.heightAnchor, multiplier: 1.45)
        ratio.priority = .init(250)
        ratio.isActive = true
    }

    private func currentRunningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.compactMap(\.bundleIdentifier))
    }

    private func loadCachedSnapshot() -> Bool {
        guard let snapshot = snapshotStore.load([InstalledApp].self, key: snapshotKey),
              !snapshot.payload.isEmpty else {
            return false
        }
        let runningIDs = currentRunningBundleIDs()
        allApps = snapshot.payload.map { app in
            var updated = app
            updated.isRunning = !app.bundleIdentifier.isEmpty && runningIDs.contains(app.bundleIdentifier)
            return updated
        }
        lastScannedAt = snapshot.updatedAt
        hasScannedOnce = true
        scanButton.title = "重新扫描"
        statusLabel.stringValue = "共 \(allApps.count) 个应用 · 历史记录（\(Format.snapshotTime(snapshot.updatedAt))）"
        applyFilterAndSort()
        if selectedAppID == nil, let first = filteredApps.first {
            selectedAppID = first.id
            appTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        updateCards()
        updateInspector()
        return true
    }

    private func refreshRunningStates() {
        let runningIDs = currentRunningBundleIDs()
        var changed = false
        for idx in allApps.indices {
            let live = !allApps[idx].bundleIdentifier.isEmpty && runningIDs.contains(allApps[idx].bundleIdentifier)
            if allApps[idx].isRunning != live {
                allApps[idx].isRunning = live
                changed = true
            }
        }
        if changed {
            applyFilterAndSort()
            updateCards()
            updateInspector()
        }
    }

    private func saveSnapshot(at date: Date) {
        snapshotStore.saveInBackground(allApps, key: snapshotKey, updatedAt: date)
    }

    @objc private func handleScan() {
        startScan()
    }

    private func startScan() {
        activeTask?.cancel()
        isBusy = true
        hasScannedOnce = true
        scanButton.isEnabled = false
        progressBar.isHidden = false
        progressBar.startAnimation(nil)
        let hasExisting = !allApps.isEmpty
        statusLabel.stringValue = hasExisting ? "正在后台更新应用数据…" : "正在扫描已安装应用…"
        updateInspector()

        let runningIDs = currentRunningBundleIDs()
        let manager = self.manager
        let onProgress: @Sendable (Int, Int, String) -> Void = { [weak self] current, total, name in
            if current == 1 || current == total || current % 5 == 0 {
                Task { @MainActor in
                    guard let self, self.isBusy else { return }
                    let verb = hasExisting ? "正在更新" : "正在分析"
                    self.statusLabel.stringValue = "\(verb) (\(current)/\(total))：\(name)"
                }
            }
        }

        activeTask = Task { [weak self] in
            let scanned = await manager.scanInstalledApps(runningBundleIDs: runningIDs, progress: onProgress)

            guard let self, !Task.isCancelled else { return }
            let now = Date()
            self.allApps = scanned
            self.lastScannedAt = now
            self.isBusy = false
            self.scanButton.isEnabled = true
            self.scanButton.title = "重新扫描"
            self.progressBar.stopAnimation(nil)
            self.progressBar.isHidden = true
            self.statusLabel.stringValue = "已扫描 \(scanned.count) 个应用 · 更新于 \(Format.snapshotTime(now))"
            self.applyFilterAndSort()
            if self.selectedApp == nil, let first = self.filteredApps.first {
                self.selectedAppID = first.id
                self.appTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }
            self.updateCards()
            self.updateInspector()
            self.saveSnapshot(at: now)
        }
    }

    private func applyFilterAndSort() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = allApps.filter { app in
            query.isEmpty ||
            app.name.localizedCaseInsensitiveContains(query) ||
            app.bundleIdentifier.localizedCaseInsensitiveContains(query)
        }
        switch sortMode {
        case .totalSize:
            list.sort { $0.totalSizeBytes > $1.totalSizeBytes }
        case .bundleSize:
            list.sort { $0.bundleSizeBytes > $1.bundleSizeBytes }
        case .relatedSize:
            list.sort { $0.relatedSizeBytes > $1.relatedSizeBytes }
        case .name:
            list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        filteredApps = list
        appTable.reloadData()
        if let selectedAppID, let idx = filteredApps.firstIndex(where: { $0.id == selectedAppID }) {
            appTable.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        }
    }

    private func updateCards() {
        let totalBytes = allApps.reduce(0 as UInt64) { $0 &+ $1.totalSizeBytes }
        let relatedBytes = allApps.reduce(0 as UInt64) { $0 &+ $1.relatedSizeBytes }
        let runningCount = allApps.filter(\.isRunning).count

        appCountCard.valueLabel.stringValue = "\(allApps.count)"
        totalSizeCard.valueLabel.stringValue = Format.diskSize(totalBytes)
        relatedSizeCard.valueLabel.stringValue = Format.diskSize(relatedBytes)
        runningCard.valueLabel.stringValue = "\(runningCount)"
    }

    private func updateInspector() {
        guard let app = selectedApp else {
            inspectorIcon.image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
            inspectorIcon.contentTintColor = .tertiaryLabelColor
            inspectorName.stringValue = "选择一个应用"
            inspectorMeta.stringValue = "点击上方应用列表查看本体与关联文件"
            relatedSummary.stringValue = ""
            revealAppButton.isEnabled = false
            cleanCacheButton.isEnabled = false
            uninstallButton.isEnabled = false
            relatedTable.reloadData()
            return
        }

        inspectorIcon.contentTintColor = nil
        inspectorIcon.image = NSWorkspace.shared.icon(forFile: app.bundlePath)
        inspectorName.stringValue = app.name + (app.isRunning ? "（运行中）" : "")
        let bid = app.bundleIdentifier.isEmpty ? "无 Bundle ID" : app.bundleIdentifier
        inspectorMeta.stringValue = "v\(app.version)  ·  \(bid)  ·  本体 \(Format.diskSize(app.bundleSizeBytes))"

        let selectedRelatedBytes = app.relatedFiles.reduce(0 as UInt64) { $0 &+ ($1.isSelected ? $1.sizeBytes : 0) }
        relatedSummary.stringValue = "共发现 \(app.relatedFiles.count) 个关联目录/文件（合计 \(Format.diskSize(app.relatedSizeBytes))，已选 \(Format.diskSize(selectedRelatedBytes))）"

        revealAppButton.isEnabled = !isBusy
        cleanCacheButton.isEnabled = !isBusy && app.cacheSizeBytes > 0
        cleanCacheButton.title = app.cacheSizeBytes > 0 ? "清理缓存 (\(Format.diskSize(app.cacheSizeBytes)))" : "清理缓存"
        uninstallButton.isEnabled = !isBusy && !app.isSystemApp
        uninstallButton.title = app.isSystemApp ? "系统应用" : "彻底卸载"
        relatedTable.reloadData()
    }

    @objc private func changeSort(_ sender: NSSegmentedControl) {
        sortMode = SortMode(rawValue: sender.selectedSegment) ?? .totalSize
        applyFilterAndSort()
    }

    func controlTextDidChange(_ obj: Notification) {
        applyFilterAndSort()
    }

    @objc private func revealSelectedApp() {
        guard let app = selectedApp else { return }
        revealInFinder(app.bundlePath)
    }

    @objc private func cleanSelectedAppCaches() {
        guard let app = selectedApp, let window else { return }
        let liveRunning = isAppCurrentlyRunning(app)
        let alert = NSAlert()
        alert.alertStyle = liveRunning ? .warning : .informational
        alert.messageText = "清理「\(app.name)」的缓存与日志？"
        var info = "将把该应用的缓存、日志与窗口状态（约 \(Format.diskSize(app.cacheSizeBytes))）移至废纸篓，不会删除应用本体与个人配置。"
        if liveRunning {
            info += "\n\n注意：「\(app.name)」当前正在运行，建议先退出应用后再清理。"
        }
        alert.informativeText = info
        alert.addButton(withTitle: "清理缓存")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                self?.performCleanCaches(for: app)
            }
        }
    }

    private func performCleanCaches(for app: InstalledApp) {
        let report = manager.cleanCaches(for: app)
        let removedSet = Set(report.removedPaths)
        if let idx = allApps.firstIndex(where: { $0.id == app.id }) {
            allApps[idx].relatedFiles.removeAll { removedSet.contains($0.path) }
        }
        statusLabel.stringValue = cleanupSummary(moved: removedSet.count, bytes: report.freedBytes, failed: report.failures.count)
        showCleanupFailures(report.failures, in: window) { [weak self] in
            guard let self, self.selectedApp?.id == app.id else { return }
            self.cleanSelectedAppCaches()
        }
        applyFilterAndSort()
        updateCards()
        updateInspector()
        saveSnapshot(at: lastScannedAt ?? Date())
        onDiskChanged?()
    }

    @objc private func uninstallSelectedApp() {
        guard let app = selectedApp, let window else { return }
        if app.isSystemApp { return }

        if isAppCurrentlyRunning(app) {
            let runningAlert = NSAlert()
            runningAlert.alertStyle = .warning
            runningAlert.messageText = "「\(app.name)」正在运行中"
            runningAlert.informativeText = "请先退出「\(app.name)」后再执行卸载，以避免文件占用导致残留。"
            runningAlert.addButton(withTitle: "知道了")
            runningAlert.beginSheetModal(for: window, completionHandler: nil)
            return
        }

        let selectedFiles = app.relatedFiles.filter(\.isSelected)
        let totalToFree = app.bundleSizeBytes + selectedFiles.reduce(0) { $0 &+ $1.sizeBytes }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "彻底卸载「\(app.name)」？"
        alert.informativeText = "将把应用本体及选中的 \(selectedFiles.count) 项关联数据（共约 \(Format.diskSize(totalToFree))）安全移至废纸篓。"
        alert.addButton(withTitle: "移至废纸篓").hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                self?.performUninstall(app: app, selectedFiles: selectedFiles)
            }
        }
    }

    private func performUninstall(app: InstalledApp, selectedFiles: [AppRelatedFile]) {
        let report = manager.uninstall(app: app, includeBundle: true, selectedRelatedFiles: selectedFiles)
        let removedSet = Set(report.removedPaths)
        if removedSet.contains(app.bundlePath) {
            allApps.removeAll { $0.id == app.id }
            selectedAppID = filteredApps.first(where: { $0.id != app.id })?.id
        } else if let idx = allApps.firstIndex(where: { $0.id == app.id }) {
            allApps[idx].relatedFiles.removeAll { removedSet.contains($0.path) }
        }

        if report.failures.isEmpty {
            statusLabel.stringValue = "已卸载「\(app.name)」，移至废纸篓约 \(Format.diskSize(report.freedBytes))"
        } else {
            statusLabel.stringValue = removedSet.isEmpty ? "卸载失败" : "卸载部分完成"
            showCleanupFailures(report.failures, in: window)
        }

        applyFilterAndSort()
        updateCards()
        updateInspector()
        saveSnapshot(at: lastScannedAt ?? Date())
        onDiskChanged?()
    }

    private func isAppCurrentlyRunning(_ app: InstalledApp) -> Bool {
        if !app.bundleIdentifier.isEmpty {
            return NSWorkspace.shared.runningApplications.contains {
                !$0.isTerminated && $0.bundleIdentifier == app.bundleIdentifier
            }
        }
        let targetPath = URL(fileURLWithPath: app.bundlePath).standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.contains {
            !$0.isTerminated && $0.bundleURL?.standardizedFileURL.path == targetPath
        }
    }

    @objc private func toggleRelatedCheck(_ sender: NSButton) {
        let row = sender.tag
        guard let selectedAppID,
              let appIndex = allApps.firstIndex(where: { $0.id == selectedAppID }),
              allApps[appIndex].relatedFiles.indices.contains(row) else { return }
        allApps[appIndex].relatedFiles[row].isSelected = sender.state == .on
        updateInspector()
    }

    @objc private func revealRelatedFile(_ sender: NSButton) {
        let row = sender.tag
        guard let app = selectedApp, app.relatedFiles.indices.contains(row) else { return }
        revealInFinder(app.relatedFiles[row].path)
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === appTable {
            return filteredApps.count
        }
        return selectedApp?.relatedFiles.count ?? 0
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard notification.object as? NSTableView === appTable else { return }
        let row = appTable.selectedRow
        guard filteredApps.indices.contains(row) else { return }
        selectedAppID = filteredApps[row].id
        updateInspector()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let colID = tableColumn?.identifier.rawValue ?? ""

        if tableView === appTable {
            let app = filteredApps[row]
            switch colID {
            case "app":
                let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: app.bundlePath))
                icon.imageScaling = .scaleProportionallyUpOrDown
                icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
                icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
                let name = label(app.name, size: 12, weight: .medium)
                name.lineBreakMode = .byTruncatingTail
                name.toolTip = app.name
                name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                return horizontal([icon, name], spacing: 7)
            case "bundleID":
                let text = app.bundleIdentifier.isEmpty ? app.bundlePath : app.bundleIdentifier
                let field = label(text, size: 11, color: .secondaryLabelColor)
                field.lineBreakMode = .byTruncatingMiddle
                field.toolTip = app.bundlePath
                field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                return centeredCell(field)
            case "status":
                guard app.isRunning else { return NSView() }
                return centeredCell(makeBadge("运行中", color: MibivuTheme.accentBright), centerX: true)
            case "version":
                let field = label(app.version, size: 11, color: .secondaryLabelColor, monospaced: true)
                field.lineBreakMode = .byTruncatingTail
                field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                return centeredCell(field)
            case "bundle":
                let field = label(Format.diskSize(app.bundleSizeBytes), size: 11, monospaced: true)
                field.alignment = .right
                return centeredCell(field, trailing: true)
            case "related":
                let field = label(Format.diskSize(app.relatedSizeBytes), size: 11, color: app.relatedSizeBytes > 0 ? .labelColor : .tertiaryLabelColor, monospaced: true)
                field.alignment = .right
                return centeredCell(field, trailing: true)
            default:
                let field = label(Format.diskSize(app.totalSizeBytes), size: 11, weight: .semibold, monospaced: true)
                field.alignment = .right
                return centeredCell(field, trailing: true)
            }
        }

        guard let file = selectedApp?.relatedFiles[row] else { return nil }
        switch colID {
        case "check":
            let cb = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleRelatedCheck(_:)))
            cb.tag = row
            cb.controlSize = .small
            cb.state = file.isSelected ? .on : .off
            return centeredCell(cb, centerX: true)
        case "kind":
            let color: NSColor = file.kind.isCacheLike ? MibivuTheme.accentBright : .secondaryLabelColor
            return centeredCell(makeBadge(file.kind.label, color: color), centerX: true)
        case "name":
            let name = label(file.name, size: 11, weight: .medium)
            name.lineBreakMode = .byTruncatingTail
            name.toolTip = file.name
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return centeredCell(name)
        case "path":
            let path = label(file.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), size: 11, color: .secondaryLabelColor)
            path.lineBreakMode = .byTruncatingMiddle
            path.toolTip = file.path
            path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return centeredCell(path)
        case "size":
            let field = label(Format.diskSize(file.sizeBytes), size: 11, weight: .medium, monospaced: true)
            field.alignment = .right
            return centeredCell(field, trailing: true)
        default:
            let btn = makeInlineButton("", symbol: "folder", target: self, action: #selector(revealRelatedFile(_:)))
            btn.tag = row
            btn.toolTip = "在访达中显示"
            return centeredCell(btn, centerX: true)
        }
    }
}

import AppKit
import DiskCore

@MainActor
private final class DirectoryTable: NSTableView {
    var openRow: ((Int) -> Void)?
    var goUp: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 126 && flags == .command {
            goUp?()
        } else if flags.isEmpty && [36, 76].contains(event.keyCode) && selectedRow >= 0 {
            openRow?(selectedRow)
        } else {
            super.keyDown(with: event)
        }
    }
}

@MainActor
final class SpaceLensView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var initialFocus: NSView { childTable }

    var onDiskChanged: (() -> Void)?

    private let scanner = SpaceScanner(maxDepth: 10)
    private let snapshotStore = ScanSnapshotStore.shared
    private var cachedTrees: [String: (tree: SpaceNode, updatedAt: Date)] = [:]
    private var rootNode: SpaceNode?
    private var currentPath: String?
    private var lastScannedAt: Date?
    private var selectedRootURL: URL = FileManager.default.homeDirectoryForCurrentUser
    private var isScanning = false
    private var hasScannedOnce = false
    private var activeTask: Task<Void, Never>?

    private let treemap = TreemapView()
    private let childTable = DirectoryTable()
    private let breadcrumbStack = NSStackView()
    private let backButton = NSButton()
    private let scanButton = NSButton()
    private let chooseDirButton = NSButton()
    private let progressBar = NSProgressIndicator()
    private let statusLabel = label("选择目录并扫描，透视文件夹与大文件的空间占比", size: 12, color: .secondaryLabelColor)
    private let currentSummary = label("", size: 12, weight: .medium, color: .secondaryLabelColor, monospaced: true)
    private let diskBar = CapacityBarView()
    private let diskSummaryLabel = label("", size: 11, color: .secondaryLabelColor, monospaced: true)

    private var currentNode: SpaceNode? {
        guard let rootNode else { return nil }
        if let currentPath, let found = rootNode.findNode(at: currentPath) {
            return found
        }
        return rootNode
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildUI()
        refreshVolumeBanner()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func activateIfNeeded() {
        refreshVolumeBanner()
        if !hasScannedOnce && !isScanning {
            if !showCachedSnapshot(for: selectedRootURL) {
                startScan(url: selectedRootURL, clearExisting: false)
            }
        }
    }

    func triggerRescan() {
        refreshVolumeBanner()
        guard !isScanning else { return }
        startScan(url: selectedRootURL, clearExisting: false)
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

        let icon = NSImageView(image: NSImage(systemSymbolName: "square.grid.3x3.topleft.filled", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = MibivuTheme.accentBright
        icon.symbolConfiguration = .init(pointSize: 28, weight: .semibold)
        icon.widthAnchor.constraint(equalToConstant: 42).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 42).isActive = true

        let title = label("空间透视", size: MibivuTheme.pageTitleSize, weight: .semibold)
        let subtitle = label("以矩形树图直观呈现目录空间分布，点击色块逐层下钻，快速定位大文件。", size: 12, color: .secondaryLabelColor)
        subtitle.lineBreakMode = .byTruncatingTail
        let ident = horizontal([icon, stack([title, subtitle], spacing: 4)], spacing: 11)

        chooseDirButton.title = "选择目录…"
        chooseDirButton.target = self
        chooseDirButton.action = #selector(chooseFolder)
        chooseDirButton.bezelStyle = .rounded
        chooseDirButton.controlSize = .large
        chooseDirButton.image = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: nil)
        chooseDirButton.imagePosition = .imageLeading
        chooseDirButton.setContentHuggingPriority(.required, for: .horizontal)

        scanButton.title = "重新扫描"
        scanButton.target = self
        scanButton.action = #selector(toggleScan)
        scanButton.bezelStyle = .rounded
        scanButton.controlSize = .large
        scanButton.bezelColor = MibivuTheme.accent
        scanButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        scanButton.imagePosition = .imageLeading
        scanButton.setContentHuggingPriority(.required, for: .horizontal)

        let header = horizontal([ident, spacer(), chooseDirButton, scanButton], spacing: 8)
        header.setHuggingPriority(.init(700), for: .vertical)
        header.setContentHuggingPriority(.required, for: .vertical)

        // Quick target presets + volume banner
        let homeBtn = makeInlineButton("主目录 ~", symbol: "house", target: self, action: #selector(scanHome))
        let appsBtn = makeInlineButton("应用程序", symbol: "app.badge", target: self, action: #selector(scanApps))
        let libBtn = makeInlineButton("资源库", symbol: "books.vertical", target: self, action: #selector(scanLibrary))
        let dlBtn = makeInlineButton("下载", symbol: "arrow.down.circle", target: self, action: #selector(scanDownloads))

        progressBar.style = .bar
        progressBar.isIndeterminate = true
        progressBar.controlSize = .small
        progressBar.isHidden = true
        progressBar.widthAnchor.constraint(equalToConstant: 110).isActive = true

        let quickBar = horizontal([homeBtn, appsBtn, libBtn, dlBtn, spacer(), progressBar, statusLabel], spacing: 6)
        quickBar.setHuggingPriority(.init(700), for: .vertical)
        quickBar.setContentHuggingPriority(.required, for: .vertical)

        // Volume capacity strip
        diskBar.heightAnchor.constraint(equalToConstant: 8).isActive = true
        let volumeStack = stack([
            horizontal([label("主卷存储概览", size: 11, weight: .semibold, color: .secondaryLabelColor), spacer(), diskSummaryLabel], spacing: 8),
            diskBar
        ], spacing: 6)
        volumeStack.setHuggingPriority(.init(700), for: .vertical)
        volumeStack.setContentHuggingPriority(.required, for: .vertical)
        stretchHorizontally(volumeStack)
        let volumeBox = panelBox(volumeStack, inset: 10)
        volumeBox.setContentHuggingPriority(.required, for: .vertical)

        // Breadcrumb bar
        backButton.title = "上一级"
        backButton.target = self
        backButton.action = #selector(goUp)
        backButton.bezelStyle = .accessoryBarAction
        backButton.controlSize = .small
        backButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)
        backButton.imagePosition = .imageLeading
        backButton.isEnabled = false

        breadcrumbStack.orientation = .horizontal
        breadcrumbStack.alignment = .centerY
        breadcrumbStack.spacing = 4

        let navBar = horizontal([backButton, breadcrumbStack, spacer(), currentSummary], spacing: 8)
        navBar.setHuggingPriority(.init(700), for: .vertical)
        navBar.setContentHuggingPriority(.required, for: .vertical)

        // Interactive Treemap
        treemap.heightAnchor.constraint(equalToConstant: 264).isActive = true
        treemap.onDrillDown = { [weak self] node in
            self?.drillInto(node)
        }
        treemap.onReveal = { node in
            revealInFinder(node.path)
        }
        treemap.onTrash = { [weak self] node in
            self?.confirmTrash(node)
        }

        // Children list table
        configureDataTable(
            childTable,
            delegate: self,
            dataSource: self,
            columns: [
                ("name", "名称", 230, true),
                ("count", "项目数", 72, false),
                ("share", "占比", 132, false),
                ("size", "占用空间", 88, false),
                ("actions", "操作", 82, false)
            ],
            rowHeight: 30
        )
        childTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("size"))?.headerCell.alignment = .right
        childTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("actions"))?.headerCell.alignment = .center
        childTable.doubleAction = #selector(tableDoubleClicked)
        childTable.target = self
        childTable.openRow = { [weak self] in self?.openRow($0) }
        childTable.goUp = { [weak self] in self?.goUp() }

        let tableHeader = horizontal([
            label("目录明细（按占用降序 · 双击或回车进入，⌘↑ 返回）", size: 13, weight: .semibold),
            spacer()
        ], spacing: 8)
        tableHeader.setHuggingPriority(.init(700), for: .vertical)
        tableHeader.setContentHuggingPriority(.required, for: .vertical)
        let tableScroll = makeScrollableTable(childTable, minHeight: 224)
        tableScroll.setContentHuggingPriority(.init(1), for: .vertical)
        let tableContent = stack([tableHeader, tableScroll], spacing: 7)
        tableContent.setHuggingPriority(.init(1), for: .vertical)
        stretchHorizontally(tableContent)
        let tablePanel = panelBox(tableContent, inset: 10)
        tablePanel.setContentHuggingPriority(.init(1), for: .vertical)

        let workspace = stack([header, quickBar, volumeBox, navBar, treemap, tablePanel], spacing: 12)
        stretchHorizontally(workspace)
        doc.pin(workspace, inset: 21)

        pin(pane, inset: 0)
    }

    private func refreshVolumeBanner() {
        if let info = DiskVolumeInfo.current() {
            diskBar.ratio = info.usedRatio
            diskBar.fillColor = info.usedRatio > 0.88 ? MibivuTheme.danger : (info.usedRatio > 0.75 ? MibivuTheme.warning : MibivuTheme.accentBright)
            diskSummaryLabel.stringValue = "\(info.volumeName)  ·  已用 \(Format.diskSize(info.usedBytes)) / 共 \(Format.diskSize(info.totalBytes))  ·  可用 \(Format.diskSize(info.availableBytes))"
        }
    }

    private func loadSnapshot(for url: URL) -> (tree: SpaceNode, updatedAt: Date)? {
        let canonical = SpaceNode.canonicalPath(url.path)
        if let cached = cachedTrees[canonical] {
            return cached
        }
        let key = ScanSnapshotStore.spaceLensKey(for: canonical)
        guard let snapshot = snapshotStore.load(SpaceNode.self, key: key),
              snapshot.payload.path == canonical else {
            return nil
        }
        let entry = (snapshot.payload, snapshot.updatedAt)
        cachedTrees[canonical] = entry
        return entry
    }

    @discardableResult
    private func showCachedSnapshot(for url: URL) -> Bool {
        guard let cached = loadSnapshot(for: url) else { return false }
        selectedRootURL = url
        rootNode = cached.tree
        currentPath = cached.tree.path
        lastScannedAt = cached.updatedAt
        hasScannedOnce = true
        if cached.tree.isUnreadable {
            statusLabel.stringValue = "历史快照（\(Format.snapshotTime(cached.updatedAt))）· 无法读取目录"
        } else if cached.tree.skippedCount > 0 {
            statusLabel.stringValue = "历史快照（\(Format.snapshotTime(cached.updatedAt))）· 跳过 \(cached.tree.skippedCount) 项"
        } else {
            statusLabel.stringValue = "历史快照（\(Format.snapshotTime(cached.updatedAt))）· 共 \(cached.tree.fileCount) 个文件 · \(Format.diskSize(cached.tree.sizeBytes))"
        }
        publishCurrentNode()
        return true
    }

    private func saveSnapshot(tree: SpaceNode, at date: Date) {
        cachedTrees[tree.path] = (tree, date)
        let pruned = tree.prunedForSnapshot()
        let key = ScanSnapshotStore.spaceLensKey(for: tree.path)
        snapshotStore.saveInBackground(
            pruned,
            key: key,
            updatedAt: date,
            prunePrefix: "space-lens-",
            maxFilesForPrefix: 8
        )
    }

    private func switchRoot(to url: URL) {
        let targetCanonical = SpaceNode.canonicalPath(url.path)
        if let rootNode, rootNode.path == targetCanonical {
            selectedRootURL = url
            if currentPath != targetCanonical {
                currentPath = targetCanonical
                publishCurrentNode()
            }
            return
        }
        if isScanning {
            activeTask?.cancel()
            activeTask = nil
            isScanning = false
            treemap.isScanning = false
            progressBar.stopAnimation(nil)
            progressBar.isHidden = true
            scanButton.title = "重新扫描"
        }
        if !showCachedSnapshot(for: url) {
            startScan(url: url, clearExisting: true)
        }
    }

    @objc private func scanHome() { switchRoot(to: FileManager.default.homeDirectoryForCurrentUser) }
    @objc private func scanApps() { switchRoot(to: URL(fileURLWithPath: "/Applications")) }
    @objc private func scanLibrary() { switchRoot(to: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")) }
    @objc private func scanDownloads() { switchRoot(to: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")) }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "开始透视"
        panel.directoryURL = selectedRootURL
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                self?.switchRoot(to: url)
            }
        }
    }

    @objc private func toggleScan() {
        if isScanning {
            activeTask?.cancel()
            activeTask = nil
            isScanning = false
            treemap.isScanning = false
            progressBar.stopAnimation(nil)
            progressBar.isHidden = true
            scanButton.title = "重新扫描"
            if rootNode != nil, let lastScannedAt {
                statusLabel.stringValue = "已停止更新 · 当前展示历史快照（\(Format.snapshotTime(lastScannedAt))）"
            } else {
                statusLabel.stringValue = "扫描已停止"
            }
        } else {
            startScan(url: selectedRootURL, clearExisting: false)
        }
    }

    private func startScan(url: URL, clearExisting: Bool) {
        activeTask?.cancel()
        selectedRootURL = url
        hasScannedOnce = true
        isScanning = true
        treemap.isScanning = true
        if clearExisting {
            treemap.currentNode = nil
            rootNode = nil
            currentPath = nil
            lastScannedAt = nil
            childTable.reloadData()
            rebuildBreadcrumbs()
            currentSummary.stringValue = ""
        }

        let hasExisting = rootNode != nil
        progressBar.isHidden = false
        progressBar.startAnimation(nil)
        scanButton.title = "停止扫描"
        let displayPath = url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        statusLabel.stringValue = hasExisting ? "正在后台更新 \(displayPath)…" : "正在扫描 \(displayPath)…"

        let scanner = self.scanner
        let onProgress: @Sendable (SpaceScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor in
                guard let self, self.isScanning else { return }
                let prefix = hasExisting ? "正在更新 · " : ""
                self.statusLabel.stringValue = "\(prefix)已扫描 \(progress.scannedFiles) 个文件 · \(Format.diskSize(progress.scannedBytes))"
            }
        }
        activeTask = Task { [weak self] in
            let tree = await scanner.scan(rootURL: url, progress: onProgress)

            guard let self, !Task.isCancelled else { return }
            let now = Date()
            let previousPath = self.currentPath
            self.rootNode = tree
            self.lastScannedAt = now
            if let previousPath, tree.findNode(at: previousPath) != nil {
                self.currentPath = previousPath
            } else {
                self.currentPath = tree.path
            }
            self.isScanning = false
            self.treemap.isScanning = false
            self.progressBar.stopAnimation(nil)
            self.progressBar.isHidden = true
            self.scanButton.title = "重新扫描"
            if tree.isUnreadable {
                self.statusLabel.stringValue = "无法读取目录，请检查路径和访问权限后重新扫描"
            } else if tree.skippedCount > 0 {
                self.statusLabel.stringValue = "跳过 \(tree.skippedCount) 项 · 更新于 \(Format.snapshotTime(now))"
            } else {
                self.statusLabel.stringValue = "扫描完成 · 共 \(tree.fileCount) 个文件 · \(Format.diskSize(tree.sizeBytes)) · 更新于 \(Format.snapshotTime(now))"
            }
            self.refreshVolumeBanner()
            self.publishCurrentNode()
            self.saveSnapshot(tree: tree, at: now)
        }
    }

    private func drillInto(_ node: SpaceNode) {
        guard node.isDirectory, !node.children.isEmpty else { return }
        currentPath = node.path
        publishCurrentNode()
        selectChild(0)
    }

    private func selectChild(_ row: Int) {
        guard row < childTable.numberOfRows else { return }
        childTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        childTable.scrollRowToVisible(row)
    }

    @objc private func goUp() {
        guard let rootNode, let currentPath else { return }
        let trail = rootNode.breadcrumbTrail(to: currentPath)
        guard trail.count >= 2 else { return }
        let parent = trail[trail.count - 2]
        self.currentPath = parent.path
        publishCurrentNode()
        if let row = parent.children.firstIndex(where: { $0.path == currentPath }) {
            selectChild(row)
        }
    }

    @objc private func breadcrumbClicked(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue else { return }
        currentPath = path
        publishCurrentNode()
    }

    private func publishCurrentNode() {
        let node = currentNode
        treemap.currentNode = node
        childTable.reloadData()
        rebuildBreadcrumbs()

        if let node {
            let size = node.isUnreadable ? "无法读取" : Format.diskSize(node.sizeBytes)
            currentSummary.stringValue = node.skippedCount > 0
                ? "\(size) · 跳过 \(node.skippedCount) 项"
                : "\(size) · \(node.children.count) 个直接子项"
        } else {
            currentSummary.stringValue = ""
        }
    }

    private func rebuildBreadcrumbs() {
        for view in breadcrumbStack.arrangedSubviews {
            breadcrumbStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard let rootNode, let currentPath else {
            backButton.isEnabled = false
            return
        }
        let trail = rootNode.breadcrumbTrail(to: currentPath)
        backButton.isEnabled = trail.count > 1

        // Keep at most last 5 segments visible to avoid overflow
        let visible = trail.count > 5 ? Array(trail.suffix(5)) : trail
        if trail.count > 5 {
            breadcrumbStack.addArrangedSubview(label("…", size: 11, color: .tertiaryLabelColor))
            breadcrumbStack.addArrangedSubview(label("›", size: 11, color: .tertiaryLabelColor))
        }
        for (idx, node) in visible.enumerated() {
            if idx > 0 {
                breadcrumbStack.addArrangedSubview(label("›", size: 11, color: .tertiaryLabelColor))
            }
            let btn = NSButton(title: node.name, target: self, action: #selector(breadcrumbClicked(_:)))
            btn.bezelStyle = .accessoryBarAction
            btn.controlSize = .small
            btn.identifier = NSUserInterfaceItemIdentifier(node.path)
            btn.font = .systemFont(ofSize: 11, weight: idx == visible.count - 1 ? .semibold : .regular)
            breadcrumbStack.addArrangedSubview(btn)
        }
    }

    private func confirmTrash(_ node: SpaceNode) {
        guard let window else { return }
        if SafeTrash.isProtected(path: node.path) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "受保护的目录"
            alert.informativeText = "「\(node.path)」是系统或用户关键根目录，不允许直接删除。"
            alert.addButton(withTitle: "知道了")
            alert.beginSheetModal(for: window, completionHandler: nil)
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "将「\(node.name)」移到废纸篓？"
        alert.informativeText = "占用空间约 \(Format.diskSize(node.sizeBytes))（\(node.path)）。移到废纸篓后可在访达中恢复。"
        alert.addButton(withTitle: "移到废纸篓").hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                self?.performTrash(node)
            }
        }
    }

    private func performTrash(_ node: SpaceNode) {
        do {
            try SafeTrash.remove(path: node.path, permanent: false)
            if let rootNode {
                let updated = rootNode.removing(path: node.path)
                self.rootNode = updated
                if let updated {
                    saveSnapshot(tree: updated, at: lastScannedAt ?? Date())
                }
            }
            statusLabel.stringValue = "已将「\(node.name)」移至废纸篓（\(Format.diskSize(node.sizeBytes))）"
            refreshVolumeBanner()
            publishCurrentNode()
            onDiskChanged?()
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "无法移到废纸篓"
            alert.informativeText = error.localizedDescription
            if let window { alert.beginSheetModal(for: window, completionHandler: nil) }
        }
    }

    @objc private func tableDoubleClicked() {
        openRow(childTable.clickedRow)
    }

    private func openRow(_ row: Int) {
        guard let children = currentNode?.children, children.indices.contains(row) else { return }
        let node = children[row]
        if node.isDirectory && !node.children.isEmpty {
            drillInto(node)
        } else {
            revealInFinder(node.path)
        }
    }

    @objc private func rowReveal(_ sender: NSButton) {
        let row = sender.tag
        guard let children = currentNode?.children, children.indices.contains(row) else { return }
        revealInFinder(children[row].path)
    }

    @objc private func rowTrash(_ sender: NSButton) {
        let row = sender.tag
        guard let children = currentNode?.children, children.indices.contains(row) else { return }
        confirmTrash(children[row])
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        currentNode?.children.count ?? 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let current = currentNode, current.children.indices.contains(row) else { return nil }
        let node = current.children[row]
        let colID = tableColumn?.identifier.rawValue ?? ""

        switch colID {
        case "name":
            let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: node.path))
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
            let name = label(node.name, size: 12, weight: node.isDirectory ? .medium : .regular)
            name.lineBreakMode = .byTruncatingTail
            var views: [NSView] = [icon, name, spacer()]
            if node.isDirectory && !node.children.isEmpty {
                let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())
                chevron.contentTintColor = .tertiaryLabelColor
                chevron.widthAnchor.constraint(equalToConstant: 10).isActive = true
                views.append(chevron)
            }
            let cell = horizontal(views, spacing: 7)
            cell.toolTip = node.path
            return cell
        case "count":
            if node.skippedCount > 0 {
                return centeredCell(label(node.isUnreadable ? "无法读取" : "跳过 \(node.skippedCount) 项", size: 11, color: .systemOrange))
            }
            let text = node.isDirectory ? "\(node.fileCount) 项" : "文件"
            return centeredCell(label(text, size: 11, color: .secondaryLabelColor, monospaced: true))
        case "share":
            if node.isUnreadable { return centeredCell(label("—", size: 11)) }
            let total = max(1, current.sizeBytes)
            let ratio = Double(node.sizeBytes) / Double(total)
            let bar = CapacityBarView()
            bar.ratio = ratio
            bar.fillColor = MibivuTheme.accentBright
            bar.widthAnchor.constraint(equalToConstant: 72).isActive = true
            bar.heightAnchor.constraint(equalToConstant: 6).isActive = true
            let pct = label(Format.percent(ratio), size: 11, color: .secondaryLabelColor, monospaced: true)
            return horizontal([bar, pct], spacing: 6)
        case "size":
            let field = label(node.isUnreadable ? "—" : Format.diskSize(node.sizeBytes), size: 11, weight: .medium, monospaced: true)
            field.alignment = .right
            return centeredCell(field, trailing: true)
        default:
            let reveal = makeInlineButton("", symbol: "folder", target: self, action: #selector(rowReveal(_:)))
            reveal.tag = row
            reveal.toolTip = "在访达中显示"
            let trash = makeInlineButton("", symbol: "trash", target: self, action: #selector(rowTrash(_:)))
            trash.tag = row
            trash.toolTip = "移到废纸篓"
            trash.contentTintColor = MibivuTheme.danger
            return centeredCell(horizontal([reveal, trash], spacing: 4), centerX: true)
        }
    }
}

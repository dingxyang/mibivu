import AgentInspectorCore
import AppKit
import DiskCore

@MainActor
final class AgentInspectorView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var initialFocus: NSView { agentPopup }

    var onDiskChanged: (() -> Void)?

    private enum SubTab: Int, CaseIterable {
        case diagnostics = 0
        case storage = 1
        case processes = 2
        case components = 3
    }

    private let registry = AgentInspectorRegistry.shared
    private let snapshotStore = ScanSnapshotStore.shared
    private var cachedReports: [AgentKind: AgentInspectionReport] = [:]
    private var selectedAgent: AgentKind = .claude
    private var report: AgentInspectionReport?
    private var storageItems: [AgentStorageItem] = []
    private var activeTab: SubTab = .diagnostics
    private var selectedDimensionFilter: AgentCheckDimension? = nil
    private var hasInspectedOnce = false
    private var isBusy = false
    private var activeTask: Task<Void, Never>?

    private let agentPopup = NSPopUpButton()
    private let inspectButton = NSButton()
    private let progressBar = NSProgressIndicator()
    private let statusLabel = label("点击「全面检查」扫描本机 AI Agent 配置、缓存、运行进程与安全风险", size: 12, color: .secondaryLabelColor)
    private let envLabel = label("", size: 11, color: .tertiaryLabelColor)

    private let scoreCard = MetricCard("健康评分", detail: "等待检查")
    private let findingsCard = MetricCard("检查发现", detail: "配置 / 安全 / 磁盘 / 进程")
    private let storageCard = MetricCard("磁盘占用", detail: "日志、缓存与会话历史")
    private let processCard = MetricCard("运行进程", detail: "CLI / Desktop / 子进程")

    private let subTabControl = NSSegmentedControl(
        labels: ["智能诊断", "磁盘与缓存清理", "运行进程监控", "组件清单"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )

    // Tab 0: Diagnostics
    private var diagnosticsPanel: NSView!
    private let dimensionFilterControl = NSSegmentedControl(
        labels: ["全部", "配置与健康", "磁盘与缓存", "运行与资源", "安全与隐私"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let findingsTable = NSTableView()
    private var filteredFindings: [AgentFinding] = []

    // Tab 1: Storage cleanup
    private var storagePanel: NSView!
    private let storageTable = NSTableView()
    private let storageTitleLabel = label("Claude 磁盘占用与缓存", size: 14, weight: .semibold)
    private let selectSafeButton = NSButton()
    private let clearChecksButton = NSButton()
    private let cleanStorageButton = NSButton()
    private let storageSummaryLabel = label("未扫描", size: 11, color: .secondaryLabelColor)

    // Tab 2: Runtime processes
    private var processPanel: NSView!
    private let processTable = NSTableView()
    private let processTitleLabel = label("运行中的 Claude 进程与子进程", size: 14, weight: .semibold)
    private let refreshProcessesButton = NSButton()
    private let processSummaryLabel = label("未检测", size: 11, color: .secondaryLabelColor)

    // Tab 3: Components inventory
    private var componentPanel: NSView!
    private let componentTable = NSTableView()
    private let componentTitleLabel = label("Claude 扩展与配置组件", size: 14, weight: .semibold)
    private let componentSummaryLabel = label("未扫描", size: 11, color: .secondaryLabelColor)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func activateIfNeeded() {
        if !hasInspectedOnce && !isBusy {
            if let cached = loadCachedReport(for: selectedAgent) {
                hasInspectedOnce = true
                applyReport(cached)
                statusLabel.stringValue = "历史检查（\(Format.snapshotTime(cached.inspectedAt))）· 共检测 \(cached.findings.count) 项（\(cached.healthGrade)）"
            } else {
                startInspection()
            }
        }
    }

    func refreshInspection() {
        guard !isBusy else { return }
        startInspection()
    }

    func cancelTasks() {
        activeTask?.cancel()
        activeTask = nil
    }

    // MARK: - UI Construction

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

        let icon = NSImageView(image: NSImage(systemSymbolName: "sparkles.rectangle.stack", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = MibivuTheme.accentBright
        icon.symbolConfiguration = .init(pointSize: 28, weight: .semibold)
        icon.widthAnchor.constraint(equalToConstant: 42).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 42).isActive = true

        let title = label("AI Agent 智能检查", size: MibivuTheme.pageTitleSize, weight: .semibold)
        let subtitle = label("全方位巡检本机 AI Agent（支持 Claude、Codex、AGY、Gemini）的配置健康、缓存占用、运行进程与安全隐私。", size: 12, color: .secondaryLabelColor)
        subtitle.lineBreakMode = .byTruncatingTail
        let ident = horizontal([icon, stack([title, subtitle], spacing: 4)], spacing: 11)

        agentPopup.controlSize = .large
        for agent in registry.supportedAgents {
            agentPopup.addItem(withTitle: "\(agent.displayName)（\(agent.subtitle)）")
            agentPopup.lastItem?.representedObject = agent.rawValue
        }
        agentPopup.target = self
        agentPopup.action = #selector(handleAgentChanged)

        inspectButton.title = "全面检查"
        inspectButton.target = self
        inspectButton.action = #selector(handleInspect)
        inspectButton.bezelStyle = .rounded
        inspectButton.controlSize = .large
        inspectButton.bezelColor = MibivuTheme.accent
        if let img = NSImage(systemSymbolName: "stethoscope", accessibilityDescription: nil) {
            inspectButton.image = img
            inspectButton.imagePosition = .imageLeading
        }

        let header = horizontal([ident, spacer(), agentPopup, inspectButton], spacing: 8)
        header.setHuggingPriority(.init(700), for: .vertical)
        header.setContentHuggingPriority(.required, for: .vertical)

        progressBar.style = .bar
        progressBar.isIndeterminate = true
        progressBar.controlSize = .small
        progressBar.isHidden = true
        progressBar.widthAnchor.constraint(equalToConstant: 140).isActive = true
        let statusRow = horizontal([progressBar, statusLabel, spacer(), envLabel], spacing: 8)
        statusRow.setHuggingPriority(.init(700), for: .vertical)
        statusRow.setContentHuggingPriority(.required, for: .vertical)

        let statsRow = horizontal([scoreCard, findingsCard, storageCard, processCard], spacing: 11)
        statsRow.distribution = .fillEqually
        statsRow.alignment = .height
        statsRow.heightAnchor.constraint(equalToConstant: 86).isActive = true
        statsRow.setHuggingPriority(.init(700), for: .vertical)
        statsRow.setContentHuggingPriority(.required, for: .vertical)

        subTabControl.selectedSegment = 0
        subTabControl.target = self
        subTabControl.action = #selector(handleSubTabChanged)
        subTabControl.controlSize = .regular
        let tabBar = horizontal([subTabControl, spacer()], spacing: 8)
        tabBar.setHuggingPriority(.init(700), for: .vertical)
        tabBar.setContentHuggingPriority(.required, for: .vertical)

        diagnosticsPanel = buildDiagnosticsPanel()
        storagePanel = buildStoragePanel()
        processPanel = buildProcessPanel()
        componentPanel = buildComponentPanel()

        let tabContainer = NSView()
        tabContainer.translatesAutoresizingMaskIntoConstraints = false
        tabContainer.setContentHuggingPriority(.init(1), for: .vertical)
        for panel in [diagnosticsPanel!, storagePanel!, processPanel!, componentPanel!] {
            panel.setContentHuggingPriority(.init(1), for: .vertical)
            tabContainer.pin(panel, inset: 0)
        }
        tabContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true

        let body = stack([header, statusRow, statsRow, tabBar, tabContainer], spacing: 14)
        stretchHorizontally(body)
        doc.pin(body, inset: 22)
        pin(pane, inset: 0)

        switchSubTab(.diagnostics)
    }

    private func buildDiagnosticsPanel() -> NSView {
        dimensionFilterControl.selectedSegment = 0
        dimensionFilterControl.target = self
        dimensionFilterControl.action = #selector(handleDimensionFilterChanged)
        dimensionFilterControl.controlSize = .small

        let topBar = horizontal([
            label("诊断结果", size: 14, weight: .semibold),
            spacer(),
            dimensionFilterControl
        ], spacing: 8)

        configureDataTable(
            findingsTable,
            delegate: self,
            dataSource: self,
            columns: [
                ("severity", "级别", 66, false),
                ("dimension", "维度", 92, false),
                ("title", "检查项", 210, true),
                ("detail", "详情与建议", 240, true),
                ("action", "定位", 56, false)
            ],
            rowHeight: 32
        )
        findingsTable.usesAlternatingRowBackgroundColors = false
        findingsTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("severity"))?.headerCell.alignment = .center
        findingsTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("dimension"))?.headerCell.alignment = .center
        findingsTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("action"))?.headerCell.alignment = .center

        topBar.setHuggingPriority(.init(700), for: .vertical)
        topBar.setContentHuggingPriority(.required, for: .vertical)
        topBar.setContentCompressionResistancePriority(.required, for: .vertical)
        let scroll = makeScrollableTable(findingsTable, minHeight: 300)
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        let content = stack([topBar, scroll], spacing: 8)
        content.setHuggingPriority(.init(1), for: .vertical)
        stretchHorizontally(content)
        return panelBox(content, inset: 12)
    }

    private func buildStoragePanel() -> NSView {
        configureInline(selectSafeButton, title: "仅选安全项", action: #selector(selectSafeStorage))
        configureInline(clearChecksButton, title: "全部取消", action: #selector(clearStorageChecks))

        cleanStorageButton.title = "清理所选"
        cleanStorageButton.target = self
        cleanStorageButton.action = #selector(handleCleanStorage)
        cleanStorageButton.bezelStyle = .rounded
        cleanStorageButton.controlSize = .small
        cleanStorageButton.bezelColor = MibivuTheme.accent
        cleanStorageButton.isEnabled = false
        if let img = NSImage(systemSymbolName: "trash", accessibilityDescription: nil) {
            cleanStorageButton.image = img
            cleanStorageButton.imagePosition = .imageLeading
        }

        let topBar = horizontal([
            makePanelTitleStack(storageTitleLabel, storageSummaryLabel),
            spacer(),
            selectSafeButton,
            clearChecksButton,
            cleanStorageButton
        ], spacing: 8)

        configureDataTable(
            storageTable,
            delegate: self,
            dataSource: self,
            columns: [
                ("check", "", 26, false),
                ("name", "目录", 150, true),
                ("description", "说明", 210, true),
                ("safety", "建议", 74, false),
                ("count", "文件数", 64, false),
                ("size", "占用空间", 86, false),
                ("action", "操作", 52, false)
            ],
            rowHeight: 30
        )
        storageTable.usesAlternatingRowBackgroundColors = false
        storageTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("safety"))?.headerCell.alignment = .center
        storageTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("count"))?.headerCell.alignment = .right
        storageTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("size"))?.headerCell.alignment = .right
        storageTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("action"))?.headerCell.alignment = .center

        topBar.setHuggingPriority(.init(700), for: .vertical)
        topBar.setContentHuggingPriority(.required, for: .vertical)
        topBar.setContentCompressionResistancePriority(.required, for: .vertical)
        let scroll = makeScrollableTable(storageTable, minHeight: 300)
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        let content = stack([topBar, scroll], spacing: 8)
        content.setHuggingPriority(.init(1), for: .vertical)
        stretchHorizontally(content)
        return panelBox(content, inset: 12)
    }

    private func buildProcessPanel() -> NSView {
        configureInline(refreshProcessesButton, title: "刷新进程", action: #selector(handleRefreshProcesses))
        let topBar = horizontal([
            makePanelTitleStack(processTitleLabel, processSummaryLabel),
            spacer(),
            refreshProcessesButton
        ], spacing: 8)

        configureDataTable(
            processTable,
            delegate: self,
            dataSource: self,
            columns: [
                ("pid", "PID", 64, false),
                ("name", "进程", 130, true),
                ("path", "路径", 190, true),
                ("role", "角色", 96, false),
                ("footprint", "Footprint", 88, false),
                ("rss", "RSS", 84, false),
                ("uptime", "运行时长", 78, false),
                ("action", "操作", 88, false)
            ],
            rowHeight: 30
        )
        processTable.usesAlternatingRowBackgroundColors = false
        processTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("pid"))?.headerCell.alignment = .right
        processTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("role"))?.headerCell.alignment = .center
        processTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("footprint"))?.headerCell.alignment = .right
        processTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("rss"))?.headerCell.alignment = .right
        processTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("uptime"))?.headerCell.alignment = .right
        processTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("action"))?.headerCell.alignment = .center

        topBar.setHuggingPriority(.init(700), for: .vertical)
        topBar.setContentHuggingPriority(.required, for: .vertical)
        topBar.setContentCompressionResistancePriority(.required, for: .vertical)
        let scroll = makeScrollableTable(processTable, minHeight: 300)
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        let content = stack([topBar, scroll], spacing: 8)
        content.setHuggingPriority(.init(1), for: .vertical)
        stretchHorizontally(content)
        return panelBox(content, inset: 12)
    }

    private func buildComponentPanel() -> NSView {
        let topBar = horizontal([
            makePanelTitleStack(componentTitleLabel, componentSummaryLabel),
            spacer()
        ], spacing: 8)

        configureDataTable(
            componentTable,
            delegate: self,
            dataSource: self,
            columns: [
                ("kind", "类型", 92, false),
                ("name", "名称", 150, false),
                ("source", "来源", 110, false),
                ("detail", "详情", 210, true),
                ("status", "状态", 66, false),
                ("action", "定位", 52, false)
            ],
            rowHeight: 36
        )
        componentTable.usesAlternatingRowBackgroundColors = false
        componentTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("kind"))?.headerCell.alignment = .center
        componentTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("status"))?.headerCell.alignment = .center
        componentTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("action"))?.headerCell.alignment = .center

        topBar.setHuggingPriority(.init(700), for: .vertical)
        topBar.setContentHuggingPriority(.required, for: .vertical)
        topBar.setContentCompressionResistancePriority(.required, for: .vertical)
        let scroll = makeScrollableTable(componentTable, minHeight: 300)
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        let content = stack([topBar, scroll], spacing: 8)
        content.setHuggingPriority(.init(1), for: .vertical)
        stretchHorizontally(content)
        return panelBox(content, inset: 12)
    }

    private func makePanelTitleStack(_ title: NSTextField, _ summary: NSTextField) -> NSStackView {
        title.setContentCompressionResistancePriority(.required, for: .vertical)
        summary.setContentCompressionResistancePriority(.required, for: .vertical)
        let group = stack([title, summary], spacing: 2)
        group.setHuggingPriority(.init(700), for: .vertical)
        group.setContentHuggingPriority(.required, for: .vertical)
        group.setClippingResistancePriority(.required, for: .vertical)
        group.setContentCompressionResistancePriority(.required, for: .vertical)
        return group
    }

    private func configureInline(_ button: NSButton, title: String, action: Selector) {
        button.title = title
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.setContentHuggingPriority(.required, for: .horizontal)
    }

    private func switchSubTab(_ tab: SubTab) {
        activeTab = tab
        subTabControl.selectedSegment = tab.rawValue
        diagnosticsPanel.isHidden = tab != .diagnostics
        storagePanel.isHidden = tab != .storage
        processPanel.isHidden = tab != .processes
        componentPanel.isHidden = tab != .components
    }

    // MARK: - Actions

    @objc private func handleAgentChanged() {
        if let raw = agentPopup.selectedItem?.representedObject as? String,
           let kind = AgentKind(rawValue: raw) {
            selectedAgent = kind
            activeTask?.cancel()
            activeTask = nil
            if let cached = loadCachedReport(for: kind) {
                hasInspectedOnce = true
                applyReport(cached)
                setBusy(false, message: "历史检查（\(Format.snapshotTime(cached.inspectedAt))）· 共检测 \(cached.findings.count) 项（\(cached.healthGrade)）")
            } else {
                clearDisplayedReport(for: kind)
                startInspection()
            }
        }
    }

    @objc private func handleInspect() {
        startInspection()
    }

    @objc private func handleSubTabChanged() {
        if let tab = SubTab(rawValue: subTabControl.selectedSegment) {
            switchSubTab(tab)
        }
    }

    @objc private func handleDimensionFilterChanged() {
        switch dimensionFilterControl.selectedSegment {
        case 1: selectedDimensionFilter = .configHealth
        case 2: selectedDimensionFilter = .diskCleanup
        case 3: selectedDimensionFilter = .runtimeProcess
        case 4: selectedDimensionFilter = .securityPrivacy
        default: selectedDimensionFilter = nil
        }
        applyFindingsFilter()
    }

    @objc private func selectSafeStorage() {
        for idx in storageItems.indices {
            storageItems[idx].isSelected = storageItems[idx].safety == .safe
        }
        storageTable.reloadData()
        updateStorageSummary()
    }

    @objc private func clearStorageChecks() {
        for idx in storageItems.indices {
            storageItems[idx].isSelected = false
        }
        storageTable.reloadData()
        updateStorageSummary()
    }

    @objc private func handleCleanStorage() {
        guard !isBusy else { return }
        let selected = storageItems.filter(\.isSelected)
        guard !selected.isEmpty else { return }

        let totalSize = selected.reduce(0 as UInt64) { $0 &+ $1.sizeBytes }
        let hasCaution = selected.contains { $0.safety == .caution }

        let agentName = selectedAgent.displayName
        let alert = NSAlert()
        alert.alertStyle = hasCaution ? .critical : .informational
        alert.messageText = "确认清理选中的 \(selected.count) 项 \(agentName) 数据？"
        var info = "所选项目共 \(Format.diskSize(totalSize))。所有项目都将安全移至废纸篓，必要时可从废纸篓恢复。"
        if hasCaution {
            info += "\n\n注意：已勾选包含会话历史或文件快照的项目，请确认不再需要这些记录。"
        }
        alert.informativeText = info
        alert.addButton(withTitle: "移至废纸篓")
        alert.addButton(withTitle: "取消")
        if hasCaution {
            alert.buttons.first?.hasDestructiveAction = true
        }
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        setBusy(true, message: "正在清理选中的 \(agentName) 缓存与日志…")
        activeTask = Task { [weak self] in
            let result = await AgentInspectorActions.cleanStorage(items: selected)
            guard let self, !Task.isCancelled else { return }
            let summary = cleanupSummary(moved: result.removedCount, bytes: result.freedBytes, failed: result.failures.count)
            self.setBusy(false, message: summary)
            self.onDiskChanged?()
            showCleanupFailures(result.failures.map { ($0.item.path, $0.reason) }, in: self.window)
            self.startInspection(completionMessage: summary)
        }
    }

    @objc private func handleRefreshProcesses() {
        guard !isBusy else { return }
        startInspection()
    }

    @objc private func toggleStorageCheck(_ sender: NSButton) {
        let row = sender.tag
        guard storageItems.indices.contains(row) else { return }
        storageItems[row].isSelected = (sender.state == .on)
        updateStorageSummary()
    }

    @objc private func revealFindingPath(_ sender: NSButton) {
        let row = sender.tag
        guard filteredFindings.indices.contains(row), let path = filteredFindings[row].path else { return }
        revealInFinder(path)
    }

    @objc private func revealStoragePath(_ sender: NSButton) {
        let row = sender.tag
        guard storageItems.indices.contains(row) else { return }
        revealInFinder(storageItems[row].path)
    }

    @objc private func revealProcessPath(_ sender: NSButton) {
        let row = sender.tag
        guard let procs = report?.processes, procs.indices.contains(row) else { return }
        revealInFinder(procs[row].executablePath)
    }

    @objc private func terminateProcessClicked(_ sender: NSButton) {
        let row = sender.tag
        guard let procs = report?.processes, procs.indices.contains(row) else { return }
        let proc = procs[row]

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "确认结束进程 \(proc.name) (PID \(proc.pid))？"
        alert.informativeText = "将向该进程发送 SIGTERM 信号（角色：\(proc.role.label)）。未保存的会话状态可能会丢失。"
        alert.addButton(withTitle: "结束进程").hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let ok = AgentInspectorActions.terminateProcess(proc)
        if !ok {
            let err = NSAlert()
            err.alertStyle = .warning
            err.messageText = "未能结束进程 PID \(proc.pid)"
            err.informativeText = "进程可能已退出、PID 身份已变化，或当前权限不足。"
            err.runModal()
        }
        startInspection()
    }

    @objc private func revealComponentPath(_ sender: NSButton) {
        let row = sender.tag
        guard let comps = report?.components, comps.indices.contains(row), let path = comps[row].path else { return }
        revealInFinder(path)
    }

    // MARK: - Inspection Execution

    private func snapshotKey(for agent: AgentKind) -> String {
        "agent-inspector-\(agent.rawValue)"
    }

    private func loadCachedReport(for agent: AgentKind) -> AgentInspectionReport? {
        if let cached = cachedReports[agent] {
            return cached
        }
        guard let snapshot = snapshotStore.load(AgentInspectionReport.self, key: snapshotKey(for: agent)),
              snapshot.payload.agent == agent else {
            return nil
        }
        cachedReports[agent] = snapshot.payload
        return snapshot.payload
    }

    private func saveSnapshot(_ report: AgentInspectionReport) {
        cachedReports[report.agent] = report
        snapshotStore.saveInBackground(report, key: snapshotKey(for: report.agent), updatedAt: report.inspectedAt)
    }

    private func clearDisplayedReport(for agent: AgentKind) {
        report = nil
        storageItems = []
        filteredFindings = []
        updateAgentTitles(for: agent)
        envLabel.stringValue = ""
        scoreCard.valueLabel.stringValue = "—"
        scoreCard.valueLabel.textColor = .labelColor
        scoreCard.detailLabel.stringValue = "等待检查"
        findingsCard.valueLabel.stringValue = "—"
        findingsCard.detailLabel.stringValue = "配置 / 安全 / 磁盘 / 进程"
        storageCard.valueLabel.stringValue = "—"
        storageCard.detailLabel.stringValue = "日志、缓存与会话历史"
        processCard.valueLabel.stringValue = "—"
        processCard.detailLabel.stringValue = "CLI / Desktop / 子进程"
        findingsTable.reloadData()
        storageTable.reloadData()
        updateStorageSummary()
        processSummaryLabel.stringValue = "未检测"
        processTable.reloadData()
        componentSummaryLabel.stringValue = "未扫描"
        componentTable.reloadData()
    }

    private func startInspection(completionMessage: String? = nil) {
        guard let provider = registry.provider(for: selectedAgent) else { return }
        activeTask?.cancel()
        hasInspectedOnce = true
        let hasExisting = report?.agent == selectedAgent
        setBusy(true, message: hasExisting
            ? "正在后台更新 \(selectedAgent.displayName) 检查结果…"
            : "正在执行 \(selectedAgent.displayName) 智能检查…")
        updateAgentTitles(for: selectedAgent)

        let onProgress: @Sendable (AgentCheckDimension, String) -> Void = { [weak self] _, message in
            Task { @MainActor in
                guard let self, self.isBusy else { return }
                self.statusLabel.stringValue = message
            }
        }
        activeTask = Task { [weak self] in
            let result = await provider.inspect(
                homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
                progress: onProgress
            )
            guard let self, !Task.isCancelled else { return }
            self.applyReport(result)
            self.saveSnapshot(result)
            self.setBusy(false, message: completionMessage ?? "检查完成 · 共检测 \(result.findings.count) 项（\(result.healthGrade)）· 更新于 \(Format.snapshotTime(result.inspectedAt))")
        }
    }

    private func updateAgentTitles(for agent: AgentKind) {
        storageTitleLabel.stringValue = "\(agent.displayName) 磁盘占用与缓存"
        processTitleLabel.stringValue = "运行中的 \(agent.displayName) 进程与子进程"
        componentTitleLabel.stringValue = "\(agent.displayName) 扩展与配置组件"
    }

    private func setBusy(_ busy: Bool, message: String) {
        isBusy = busy
        statusLabel.stringValue = message
        inspectButton.isEnabled = !busy
        refreshProcessesButton.isEnabled = !busy
        progressBar.isHidden = !busy
        if busy {
            progressBar.startAnimation(nil)
        } else {
            progressBar.stopAnimation(nil)
        }
        updateStorageSummary()
    }

    private func applyReport(_ newReport: AgentInspectionReport) {
        self.report = newReport
        self.storageItems = newReport.storageItems

        updateAgentTitles(for: newReport.agent)

        // Update environment label
        var envParts: [String] = []
        envParts.append(newReport.environment.cliInstalled ? "CLI: 已安装" : "CLI: 未检测到")
        envParts.append(newReport.environment.desktopInstalled ? "Desktop: 已安装" : "Desktop: 未检测到")
        let configDirName = newReport.agent.configDirectoryDisplayName
        envParts.append(newReport.environment.configDirectoryExists ? "\(configDirName): 存在" : "\(configDirName): 无")
        envLabel.stringValue = envParts.joined(separator: "  ·  ")

        // Update MetricCards
        scoreCard.valueLabel.stringValue = "\(newReport.healthScore) 分"
        scoreCard.detailLabel.stringValue = "评级：\(newReport.healthGrade)"
        if newReport.healthScore >= 90 {
            scoreCard.valueLabel.textColor = MibivuTheme.accentBright
        } else if newReport.healthScore >= 70 {
            scoreCard.valueLabel.textColor = MibivuTheme.warning
        } else {
            scoreCard.valueLabel.textColor = MibivuTheme.danger
        }

        findingsCard.valueLabel.stringValue = "\(newReport.criticalCount) 严重 / \(newReport.warningCount) 警告"
        findingsCard.detailLabel.stringValue = "正常 \(newReport.passCount) 项 · 提示 \(newReport.infoCount) 项"

        storageCard.valueLabel.stringValue = Format.diskSize(newReport.totalStorageBytes)
        storageCard.detailLabel.stringValue = "可安全清理 \(Format.diskSize(newReport.safeCleanableBytes))"

        processCard.valueLabel.stringValue = "\(newReport.processes.count) 个"
        processCard.detailLabel.stringValue = newReport.processes.isEmpty
            ? "当前无运行实例"
            : "总内存 \(Format.memory(newReport.totalProcessFootprintBytes))"

        // Reload tables
        applyFindingsFilter()
        storageTable.reloadData()
        updateStorageSummary()

        processSummaryLabel.stringValue = newReport.processes.isEmpty
            ? "未检测到运行中的 \(newReport.agent.displayName) 进程"
            : "共 \(newReport.processes.count) 个进程 · 合计内存 \(Format.memory(newReport.totalProcessFootprintBytes))"
        processTable.reloadData()

        componentSummaryLabel.stringValue = newReport.components.isEmpty
            ? "未检测到 MCP / Hooks / Skills / 指令文件"
            : "共识别 \(newReport.components.count) 个组件（MCP / Hook / Skill / Command / 指令）"
        componentTable.reloadData()
    }

    private func applyFindingsFilter() {
        let all = report?.findings ?? []
        if let dim = selectedDimensionFilter {
            filteredFindings = all.filter { $0.dimension == dim }
        } else {
            filteredFindings = all
        }
        findingsTable.reloadData()
    }

    private func updateStorageSummary() {
        let selected = storageItems.filter(\.isSelected)
        let selectedBytes = selected.reduce(0 as UInt64) { $0 &+ $1.sizeBytes }
        let totalBytes = storageItems.reduce(0 as UInt64) { $0 &+ $1.sizeBytes }
        storageSummaryLabel.stringValue = "共 \(storageItems.count) 项（\(Format.diskSize(totalBytes))）· 已选 \(selected.count) 项（\(Format.diskSize(selectedBytes))）"
        cleanStorageButton.isEnabled = !isBusy && !selected.isEmpty
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        switch tableView {
        case findingsTable: return filteredFindings.count
        case storageTable: return storageItems.count
        case processTable: return report?.processes.count ?? 0
        case componentTable: return report?.components.count ?? 0
        default: return 0
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = PopulatedAlternatingRowView()
        rowView.isAlternateRow = (row % 2 == 1)
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue else { return nil }
        switch tableView {
        case findingsTable:
            return findingCell(column: id, row: row)
        case storageTable:
            return storageCell(column: id, row: row)
        case processTable:
            return processCell(column: id, row: row)
        case componentTable:
            return componentCell(column: id, row: row)
        default:
            return nil
        }
    }

    private func findingCell(column: String, row: Int) -> NSView? {
        guard filteredFindings.indices.contains(row) else { return nil }
        let item = filteredFindings[row]
        switch column {
        case "severity":
            let color: NSColor = switch item.severity {
            case .critical: MibivuTheme.danger
            case .warning: MibivuTheme.warning
            case .info: .systemBlue
            case .pass: MibivuTheme.accentBright
            }
            return centered(makeBadge(item.severity.label, color: color))
        case "dimension":
            return centered(label(item.dimension.title, size: 11, color: .secondaryLabelColor))
        case "title":
            let titleField = label(item.title, size: 12, weight: .semibold)
            titleField.lineBreakMode = .byTruncatingTail
            titleField.toolTip = item.title
            titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return centered(titleField, alignLeading: true)
        case "detail":
            var detailText = item.detail
            if let suggestion = item.suggestion, !suggestion.isEmpty {
                detailText += " 建议：\(suggestion)"
            }
            let detailField = label(detailText, size: 11, color: .secondaryLabelColor)
            detailField.lineBreakMode = .byTruncatingTail
            detailField.toolTip = detailText
            detailField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return centered(detailField, alignLeading: true)
        case "action":
            guard item.path != nil else { return NSView() }
            let btn = makeInlineButton("", symbol: "folder", target: self, action: #selector(revealFindingPath(_:)))
            btn.tag = row
            btn.toolTip = item.path
            return centered(btn)
        default:
            return nil
        }
    }

    private func storageCell(column: String, row: Int) -> NSView? {
        guard storageItems.indices.contains(row) else { return nil }
        let item = storageItems[row]
        switch column {
        case "check":
            let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleStorageCheck(_:)))
            check.state = item.isSelected ? .on : .off
            check.tag = row
            return centered(check)
        case "name":
            let nameField = label(item.name, size: 12, weight: .semibold)
            nameField.lineBreakMode = .byTruncatingTail
            nameField.toolTip = item.name
            nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return centered(nameField, alignLeading: true)
        case "description":
            let descField = label(item.description, size: 11, color: .secondaryLabelColor)
            descField.lineBreakMode = .byTruncatingMiddle
            descField.toolTip = item.description
            descField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return centered(descField, alignLeading: true)
        case "safety":
            let color: NSColor = item.safety == .safe ? MibivuTheme.accentBright : MibivuTheme.warning
            return centered(makeBadge(item.safety.label, color: color))
        case "count":
            let field = label("\(item.itemCount)", size: 11, color: .secondaryLabelColor, monospaced: true)
            field.alignment = .right
            return centeredCell(field, trailing: true)
        case "size":
            let field = label(Format.diskSize(item.sizeBytes), size: 12, weight: .semibold, monospaced: true)
            field.alignment = .right
            return centeredCell(field, trailing: true)
        case "action":
            let btn = makeInlineButton("", symbol: "folder", target: self, action: #selector(revealStoragePath(_:)))
            btn.tag = row
            btn.toolTip = item.path
            return centered(btn)
        default:
            return nil
        }
    }

    private func processCell(column: String, row: Int) -> NSView? {
        guard let procs = report?.processes, procs.indices.contains(row) else { return nil }
        let proc = procs[row]
        switch column {
        case "pid":
            let field = label("\(proc.pid)", size: 11, monospaced: true)
            field.alignment = .right
            return centeredCell(field, trailing: true)
        case "name":
            let nameField = label(proc.name, size: 12, weight: .semibold)
            nameField.lineBreakMode = .byTruncatingTail
            nameField.toolTip = proc.name
            nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return centered(nameField, alignLeading: true)
        case "path":
            let pathField = label(proc.executablePath.replacingOccurrences(of: NSHomeDirectory(), with: "~"), size: 11, color: .secondaryLabelColor)
            pathField.lineBreakMode = .byTruncatingMiddle
            pathField.toolTip = proc.executablePath
            pathField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return centered(pathField, alignLeading: true)
        case "role":
            let color: NSColor = switch proc.role {
            case .cli: MibivuTheme.accentBright
            case .desktopMain: .systemBlue
            case .desktopHelper: .secondaryLabelColor
            case .mcpOrChild: MibivuTheme.warning
            }
            return centered(makeBadge(proc.role.label, color: color))
        case "footprint":
            let field = label(Format.memory(proc.footprintBytes), size: 11, weight: .semibold, monospaced: true)
            field.alignment = .right
            return centeredCell(field, trailing: true)
        case "rss":
            let field = label(Format.memory(proc.rssBytes), size: 11, color: .secondaryLabelColor, monospaced: true)
            field.alignment = .right
            return centeredCell(field, trailing: true)
        case "uptime":
            let field = label(formatUptime(proc.uptimeSeconds), size: 11, color: .secondaryLabelColor, monospaced: true)
            field.alignment = .right
            return centeredCell(field, trailing: true)
        case "action":
            let reveal = makeInlineButton("", symbol: "folder", target: self, action: #selector(revealProcessPath(_:)))
            reveal.tag = row
            reveal.toolTip = "在访达中显示可执行文件"
            let kill = makeInlineButton("", symbol: "xmark.circle", target: self, action: #selector(terminateProcessClicked(_:)))
            kill.tag = row
            kill.toolTip = "结束进程 (SIGTERM)"
            kill.contentTintColor = MibivuTheme.danger
            return centered(horizontal([reveal, kill], spacing: 4))
        default:
            return nil
        }
    }

    private func componentCell(column: String, row: Int) -> NSView? {
        guard let comps = report?.components, comps.indices.contains(row) else { return nil }
        let comp = comps[row]
        switch column {
        case "kind":
            return centered(makeBadge(comp.kind.label, color: .systemBlue))
        case "name":
            let field = label(comp.name, size: 12, weight: .semibold)
            field.lineBreakMode = .byTruncatingTail
            return centered(field, alignLeading: true)
        case "source":
            let field = label(comp.source, size: 11, color: .secondaryLabelColor)
            field.lineBreakMode = .byTruncatingTail
            return centered(field, alignLeading: true)
        case "detail":
            let field = label(comp.detail, size: 11, color: .secondaryLabelColor)
            field.lineBreakMode = .byTruncatingMiddle
            return centered(field, alignLeading: true)
        case "status":
            let color: NSColor = switch comp.status {
            case .healthy: MibivuTheme.accentBright
            case .warning: MibivuTheme.warning
            case .error: MibivuTheme.danger
            }
            return centered(makeBadge(comp.status.label, color: color))
        case "action":
            guard comp.path != nil else { return NSView() }
            let btn = makeInlineButton("", symbol: "folder", target: self, action: #selector(revealComponentPath(_:)))
            btn.tag = row
            btn.toolTip = comp.path
            return centered(btn)
        default:
            return nil
        }
    }

    private func centered(_ child: NSView, alignLeading: Bool = false) -> NSView {
        let wrapper = NSView()
        child.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(child)
        var constraints: [NSLayoutConstraint] = [
            child.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor)
        ]
        if alignLeading {
            constraints.append(child.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 2))
            constraints.append(child.trailingAnchor.constraint(lessThanOrEqualTo: wrapper.trailingAnchor, constant: -2))
        } else {
            constraints.append(child.centerXAnchor.constraint(equalTo: wrapper.centerXAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        return wrapper
    }

    private func formatUptime(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "—" }
        let total = Int(seconds)
        if total >= 86_400 {
            let days = total / 86_400
            let hours = (total % 86_400) / 3600
            return "\(days)天\(hours)时"
        } else if total >= 3600 {
            let hours = total / 3600
            let mins = (total % 3600) / 60
            return "\(hours)时\(mins)分"
        } else if total >= 60 {
            return "\(total / 60)分钟"
        }
        return "\(total)秒"
    }
}

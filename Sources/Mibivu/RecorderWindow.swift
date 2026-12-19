import AppKit
import AppUpdater
import DiskCore
import RecorderCore

@MainActor
final class RecorderWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private enum Module: Int, CaseIterable {
        case appManager = 0
        case recorder = 1
        case diskCleaner = 2
        case spaceLens = 3
        case agentInspector = 4
        case developerTools = 5

        var title: String {
            switch self {
            case .appManager: "软件管理"
            case .recorder: "性能录制"
            case .diskCleaner: "磁盘清理"
            case .spaceLens: "空间透视"
            case .agentInspector: "AI Agent 检查"
            case .developerTools: "本地开发工具"
            }
        }

        var symbol: String {
            switch self {
            case .recorder: "waveform.path.ecg"
            case .diskCleaner: "sparkles"
            case .appManager: "square.grid.2x2"
            case .spaceLens: "square.grid.3x3.topleft.filled"
            case .agentInspector: "sparkles.rectangle.stack"
            case .developerTools: "hammer"
            }
        }

        var sidebarTip: String {
            switch self {
            case .recorder: ""
            case .diskCleaner: "所有常规缓存与大文件默认安全移至废纸篓；仅废纸篓内项目清理时永久删除。"
            case .appManager: "自动关联 ~/Library 下的缓存、配置、容器与日志，彻底清理应用残留。"
            case .spaceLens: "单击矩形色块下钻子目录，双击或右键可在访达中定位或移至废纸篓。"
            case .developerTools: "查看本机语言工具链、Java 与移动端开发环境、Agent CLI 及其安装位置。"
            case .agentInspector: "只读巡检 Claude、Codex、AGY 与 Gemini 的配置、MCP、缓存、进程与安全基线，清理项默认安全移至废纸篓。"
            }
        }
    }

    static var moduleTitles: [String] { Module.allCases.map(\.title) }

    private let recorder: RecorderController
    private var activeModule: Module = .appManager
    private var navButtons: [Module: SidebarNavButton] = [:]
    private var recorderSidebarSection: NSView!
    private var diskSidebarSection: NSView!
    private let sidebarDiskBar = CapacityBarView()
    private let sidebarDiskTitle = label("主卷存储", size: 12, weight: .semibold)
    private let sidebarDiskDetail = label("—", size: 11, color: .secondaryLabelColor, monospaced: true)
    private let sidebarDiskAvailable = label("—", size: 11, weight: .medium, color: MibivuTheme.accentBright, monospaced: true)
    private let sidebarModuleTip = label("", size: 11, color: .secondaryLabelColor)

    private var recorderWorkspaceView: NSView!
    private let diskCleanerView = DiskCleanerView()
    private let appManagerView = AppManagerView()
    private let spaceLensView = SpaceLensView()
    private let developerToolsView = DeveloperToolsView()
    private let agentInspectorView = AgentInspectorView()
    private var historySheet: HistorySheet?
    private var updateSheet: UpdateSheet?
    private let chart = TimelineView()
    private let search = NSSearchField()
    private let filterControl = NSSegmentedControl(labels: ["全部", "仅已选"], trackingMode: .selectOne, target: nil, action: nil)
    private let clearSelectionButton = NSButton(title: "清空", target: nil, action: nil)
    private let appTable = NSTableView()
    private let compareTable = NSTableView()
    private let processes = NSTableView()
    private let stages = NSTableView()
    private let title = label("选择一个应用", size: MibivuTheme.pageTitleSize, weight: .semibold)
    private let subtitle = label("可附加到当前进程，也可勾选多个应用同屏对比。", size: 12, color: .secondaryLabelColor)
    private let targetIcon = NSImageView()
    private let captureButton = NSButton(title: "开始录制", target: nil, action: nil)
    private let updateButton = NSButton(title: "发现新版本…", target: nil, action: nil)
    private let historyButton = NSButton(title: "录制历史…", target: nil, action: nil)
    private let openButton = NSButton(title: "打开 .app 并录制…", target: nil, action: nil)
    private let markerButton = NSButton(title: "标记阶段", target: nil, action: nil)
    private let exportButton = NSButton(title: "导出", target: nil, action: nil)
    private let status = label("等待录制", size: 11, weight: .medium, color: .secondaryLabelColor)
    private let time = label("00:00", size: 13, weight: .semibold, monospaced: true)
    private let ownUsage = label("录制器  —", size: 11, color: .secondaryLabelColor, monospaced: true)
    private let coverage = label("WebKit 归属将在录制后显示", size: 11, color: .secondaryLabelColor)
    private let baseline = label("标记「回到空闲」可比较各轮基线", size: 11, color: .secondaryLabelColor)
    private let appCount = label("", size: 11, color: .secondaryLabelColor)
    private let processSectionTitle = label("已确认的进程", size: 14, weight: .semibold)
    private let eventSectionTitle = label("录制事件", size: 14, weight: .semibold)
    private let memoryStat = MetricCard("应用 Footprint", detail: "已确认进程")
    private let peakStat = MetricCard("录制峰值", detail: "采样中的最大值")
    private let webStat = MetricCard("WebKit Footprint", detail: "已确认归属")
    private let cpuStat = MetricCard("应用 CPU", detail: "单核为 100%")
    private var statsRow: NSStackView!
    private var compareBox: NSBox!
    private let legendItems = NSStackView()
    private var legendSignature = ""
    private var onlySelectedFilter = false
    private var filteredApps: [NSRunningApplication] = []
    private var processRows: [ProcessSample] = []
    private var eventRows: [RecordingEvent] = []
    private var updatingSelection = false
    private var displayedSessionKey = ""

    init(history: RecordingHistory = RecordingHistory()) {
        recorder = RecorderController(history: history)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1180, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Mibivu"
        window.minSize = .init(width: 1020, height: 680)
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.center()
        window.setFrameAutosaveName("Mibivu.workspace")
        window.contentView = makeContent()
        recorder.onApps = { [weak self] in self?.reloadApps() }
        recorder.onUpdate = { [weak self] in self?.publish() }
        recorder.onHistoryChange = { [weak self] in self?.historySheet?.refresh() }
        diskCleanerView.onDiskChanged = { [weak self] in self?.refreshSidebarDiskInfo() }
        appManagerView.onDiskChanged = { [weak self] in self?.refreshSidebarDiskInfo() }
        spaceLensView.onDiskChanged = { [weak self] in self?.refreshSidebarDiskInfo() }
        agentInspectorView.onDiskChanged = { [weak self] in self?.refreshSidebarDiskInfo() }
        recorder.watchApplications()
        refreshSidebarDiskInfo()
        switchModule(.appManager)
        publish()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func dispose() {
        recorder.dispose()
        diskCleanerView.cancelTasks()
        appManagerView.cancelTasks()
        spaceLensView.cancelTasks()
        developerToolsView.cancel()
        agentInspectorView.cancelTasks()
    }
    var needsHistoryFlush: Bool { recorder.needsHistoryFlush }
    func finishForTermination() async -> Bool { await recorder.finishForTermination() }

    func checkForUpdatesInBackground() {
        ensureUpdateSheet().checkInBackgroundIfNeeded()
    }

    func showUpdates(forceCheck: Bool = true) {
        guard let window else { return }
        ensureUpdateSheet().present(in: window, forceCheck: forceCheck)
    }

    private func ensureUpdateSheet() -> UpdateSheet {
        if let updateSheet { return updateSheet }
        let sheet = UpdateSheet { [weak self] available in
            guard let self else { return }
            if let available {
                self.updateButton.title = "更新到 v\(available.version)…"
                self.updateButton.isHidden = false
            } else {
                self.updateButton.isHidden = true
            }
        }
        updateSheet = sheet
        return sheet
    }

    @objc private func showUpdateSheet() {
        showUpdates(forceCheck: false)
    }

    func selectModule(at index: Int) {
        guard let module = Module(rawValue: index) else { return }
        switchModule(module)
    }

    func refreshActiveModule() {
        switch activeModule {
        case .recorder:
            recorder.refreshApplications()
        case .diskCleaner:
            refreshSidebarDiskInfo()
            diskCleanerView.triggerRescan()
        case .appManager:
            refreshSidebarDiskInfo()
            appManagerView.triggerRescan()
        case .spaceLens:
            refreshSidebarDiskInfo()
            spaceLensView.triggerRescan()
        case .agentInspector:
            refreshSidebarDiskInfo()
            agentInspectorView.refreshInspection()
        case .developerTools:
            developerToolsView.rescan()
        }
    }

    func focusSearchField() {
        switch activeModule {
        case .recorder:
            window?.makeFirstResponder(search)
        case .appManager:
            appManagerView.focusSearch()
        case .diskCleaner, .spaceLens, .agentInspector, .developerTools:
            break
        }
    }

    private func makeContent() -> NSView {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let sidebar = makeSidebar()
        let divider = NSBox()
        divider.boxType = .separator
        let content = makeWorkspaceContainer()
        for view in [sidebar, divider, content] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 256),
            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            content.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        return root
    }

    private func makeSidebar() -> NSView {
        let panel = NSVisualEffectView()
        panel.blendingMode = .withinWindow
        panel.material = .sidebar
        panel.state = .followsWindowActiveState

        let brandIcon = Bundle.main.url(forResource: "BrandMark", withExtension: "png").flatMap(NSImage.init(contentsOf:))
        let logo = NSImageView(image: brandIcon ?? NSApp.applicationIconImage)
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.widthAnchor.constraint(equalToConstant: 34).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 34).isActive = true
        let wordmark = stack([label("Mibivu", size: 20, weight: .bold),
                              label("性能录制与磁盘管理", size: 11, color: .secondaryLabelColor)], spacing: 2)
        let brand = horizontal([logo, wordmark], spacing: 7)

        // Module navigation
        var moduleButtons: [NSView] = []
        for module in Module.allCases {
            let btn = SidebarNavButton(title: module.title, symbol: module.symbol) { [weak self] in
                self?.switchModule(module)
            }
            navButtons[module] = btn
            moduleButtons.append(btn)
        }
        let navStack = stack(moduleButtons, spacing: 4)
        stretchHorizontally(navStack)

        let navDivider = NSBox()
        navDivider.boxType = .separator

        // Recorder-specific sidebar section
        search.placeholderString = "搜索正在运行的应用"
        search.delegate = self
        search.sendsSearchStringImmediately = true

        filterControl.selectedSegment = 0
        filterControl.target = self
        filterControl.action = #selector(switchFilter(_:))
        filterControl.controlSize = .small
        clearSelectionButton.target = self
        clearSelectionButton.action = #selector(clearSelection)
        clearSelectionButton.bezelStyle = .accessoryBarAction
        clearSelectionButton.controlSize = .small
        clearSelectionButton.isHidden = true
        let filterBar = horizontal([filterControl, spacer(), clearSelectionButton], spacing: 6)

        let refresh = NSButton(image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "刷新应用列表") ?? NSImage(),
                               target: self, action: #selector(refreshApps))
        refresh.bezelStyle = .accessoryBarAction
        let section = horizontal([label("运行中的 App（可勾选多选）", size: 11, weight: .semibold), spacer(), refresh], spacing: 5)

        configure(appTable, columns: [("app", "", 204)], headers: false)
        appTable.rowHeight = 44
        appTable.backgroundColor = .clear
        let list = scroll(table: appTable, height: nil)
        list.drawsBackground = false
        makeButton(openButton, action: #selector(openApp))
        openButton.toolTip = "选择已退出的 .app 时，会先记录启动请求"

        makeButton(historyButton, action: #selector(showHistory))
        historyButton.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
        historyButton.imagePosition = .imageLeading
        let bottom = stack([historyButton, openButton], spacing: 6)
        stretchHorizontally(bottom)

        let recorderStack = stack([search, filterBar, section, list, appCount, bottom], spacing: 9)
        stretchHorizontally(recorderStack)
        recorderSidebarSection = recorderStack

        // Disk utility sidebar section (volume card + contextual tip)
        sidebarDiskBar.heightAnchor.constraint(equalToConstant: 8).isActive = true
        let refreshDisk = NSButton(
            image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "刷新磁盘容量") ?? NSImage(),
            target: self,
            action: #selector(handleRefreshDisk)
        )
        refreshDisk.bezelStyle = .accessoryBarAction
        let diskHeader = horizontal([sidebarDiskTitle, spacer(), refreshDisk], spacing: 6)
        let diskCardInner = stack([diskHeader, sidebarDiskBar, sidebarDiskDetail, sidebarDiskAvailable], spacing: 7)
        stretchHorizontally(diskCardInner)
        let diskCard = panelBox(diskCardInner, inset: 11)

        sidebarModuleTip.maximumNumberOfLines = 4
        sidebarModuleTip.lineBreakMode = .byWordWrapping
        let tipCard = panelBox(sidebarModuleTip, inset: 11)

        let diskSpacer = NSView()
        diskSpacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        let diskStack = stack([diskCard, tipCard, diskSpacer], spacing: 10)
        stretchHorizontally(diskStack)
        diskSidebarSection = diskStack

        makeButton(updateButton, action: #selector(showUpdateSheet))
        updateButton.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
        updateButton.imagePosition = .imageLeading
        updateButton.bezelColor = MibivuTheme.accent
        updateButton.isHidden = true

        let content = stack([brand, navStack, navDivider, recorderSidebarSection, diskSidebarSection, updateButton], spacing: 11)
        content.detachesHiddenViews = true
        stretchHorizontally(content)
        panel.pin(content, inset: 16)
        return panel
    }

    private func makeWorkspaceContainer() -> NSView {
        let container = NSView()
        recorderWorkspaceView = makeWorkspace()
        for view in [appManagerView, recorderWorkspaceView!, diskCleanerView, spaceLensView, agentInspectorView, developerToolsView] {
            container.pin(view, inset: 0)
        }
        return container
    }

    private let moduleFocus = NSMapTable<NSNumber, NSView>.strongToWeakObjects()

    private func switchModule(_ module: Module) {
        if let responder = window?.firstResponder as? NSView {
            let editor = responder as? NSTextView
            let view = editor?.isFieldEditor == true ? editor?.delegate as? NSView : responder
            if let view, !(view is SidebarNavButton) {
                moduleFocus.setObject(view, forKey: NSNumber(value: activeModule.rawValue))
            }
        }
        activeModule = module
        for (item, button) in navButtons {
            button.isSelected = (item == module)
        }
        recorderSidebarSection.isHidden = module != .recorder
        diskSidebarSection.isHidden = module == .recorder
        sidebarModuleTip.stringValue = module.sidebarTip

        recorderWorkspaceView.isHidden = module != .recorder
        diskCleanerView.isHidden = module != .diskCleaner
        appManagerView.isHidden = module != .appManager
        spaceLensView.isHidden = module != .spaceLens
        developerToolsView.isHidden = module != .developerTools
        agentInspectorView.isHidden = module != .agentInspector

        switch module {
        case .recorder:
            break
        case .diskCleaner:
            refreshSidebarDiskInfo()
            diskCleanerView.activateIfNeeded()
        case .appManager:
            refreshSidebarDiskInfo()
            appManagerView.activateIfNeeded()
        case .spaceLens:
            refreshSidebarDiskInfo()
            spaceLensView.activateIfNeeded()
        case .agentInspector:
            refreshSidebarDiskInfo()
            agentInspectorView.activateIfNeeded()
        case .developerTools:
            developerToolsView.activateIfNeeded()
        }

        guard let window else { return }
        if let saved = moduleFocus.object(forKey: NSNumber(value: module.rawValue)),
           saved.window === window, !saved.isHiddenOrHasHiddenAncestor,
           (saved as? NSControl)?.isEnabled != false, window.makeFirstResponder(saved) {
            return
        }
        let target: NSView = switch module {
        case .recorder: search.isEnabled ? search : captureButton
        case .diskCleaner: diskCleanerView.initialFocus
        case .appManager: appManagerView.initialFocus
        case .spaceLens: spaceLensView.initialFocus
        case .agentInspector: agentInspectorView.initialFocus
        case .developerTools: developerToolsView.initialFocus
        }
        if !window.makeFirstResponder(target) {
            window.makeFirstResponder(navButtons[module])
        }
    }

    @objc private func handleRefreshDisk() {
        refreshSidebarDiskInfo()
    }

    private func refreshSidebarDiskInfo() {
        guard let info = DiskVolumeInfo.current() else { return }
        sidebarDiskTitle.stringValue = info.volumeName
        sidebarDiskBar.ratio = info.usedRatio
        sidebarDiskBar.fillColor = info.usedRatio > 0.88 ? MibivuTheme.danger : (info.usedRatio > 0.75 ? MibivuTheme.warning : MibivuTheme.accentBright)
        sidebarDiskDetail.stringValue = "已用 \(Format.diskSize(info.usedBytes)) / \(Format.diskSize(info.totalBytes))"
        sidebarDiskAvailable.stringValue = "可用空间  \(Format.diskSize(info.availableBytes))"
    }

    private func makeWorkspace() -> NSView {
        let pane = NSScrollView()
        pane.drawsBackground = false
        pane.hasVerticalScroller = true
        pane.autohidesScrollers = true
        let document = ScrollDocumentView()
        pane.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        document.widthAnchor.constraint(equalTo: pane.contentView.widthAnchor).isActive = true
        let minDocHeight = document.heightAnchor.constraint(greaterThanOrEqualTo: pane.contentView.heightAnchor)
        let idealDocHeight = document.heightAnchor.constraint(equalTo: pane.contentView.heightAnchor)
        idealDocHeight.priority = NSLayoutConstraint.Priority(200)
        NSLayoutConstraint.activate([minDocHeight, idealDocHeight])

        targetIcon.imageScaling = .scaleProportionallyUpOrDown
        targetIcon.widthAnchor.constraint(equalToConstant: 42).isActive = true
        targetIcon.heightAnchor.constraint(equalToConstant: 42).isActive = true
        title.lineBreakMode = .byTruncatingTail
        subtitle.lineBreakMode = .byTruncatingMiddle
        let identification = horizontal([targetIcon, stack([title, subtitle], spacing: 4)], spacing: 11)
        makeButton(captureButton, action: #selector(toggleCapture))
        captureButton.keyEquivalent = "\r"
        captureButton.bezelColor = NSColor(srgbRed: 0.06, green: 0.40, blue: 0.35, alpha: 1)
        makeButton(markerButton, action: #selector(showMarkers))
        makeButton(exportButton, action: #selector(showExport))
        let header = horizontal([identification, spacer(), markerButton, exportButton, captureButton], spacing: 7)

        let statusRow = horizontal([time, status, spacer(), ownUsage], spacing: 10)
        statsRow = horizontal([memoryStat, peakStat, webStat, cpuStat], spacing: 11)
        statsRow.distribution = .fillEqually
        statsRow.alignment = .height
        statsRow.heightAnchor.constraint(equalToConstant: 88).isActive = true

        configure(compareTable, columns: [
            ("app", "应用", 156),
            ("footprint", "Footprint", 84),
            ("peak", "内存峰值", 84),
            ("web", "WebKit", 78),
            ("cpu", "CPU", 68),
            ("peakCPU", "CPU 峰值", 74),
            ("procs", "进程数", 54)
        ])
        compareTable.rowHeight = 29
        let compareHeader = horizontal([
            label("多应用性能对比", size: 14, weight: .semibold),
            spacer(),
            label("点击任意行可在下方查看该应用的进程明细", size: 11, color: .secondaryLabelColor)
        ], spacing: 8)
        let compareContent = stack([compareHeader, scroll(table: compareTable, height: 132)], spacing: 7)
        stretchHorizontally(compareContent)
        compareBox = panelBox(compareContent, inset: 10)
        compareBox.isHidden = true

        let mode = NSSegmentedControl(labels: ["Footprint", "RSS", "CPU"], trackingMode: .selectOne, target: self, action: #selector(switchMetric(_:)))
        mode.selectedSegment = 0
        mode.toolTip = "Footprint 为进程内存负担；RSS 包含共享驻留页；CPU 按单核 100% 计。"
        let graphHeader = horizontal([label("性能时间线", size: 15, weight: .semibold), spacer(), mode], spacing: 10)
        chart.recorder = recorder
        chart.heightAnchor.constraint(equalToConstant: 224).isActive = true
        chart.setAccessibilityLabel("性能时间线，显示内存或 CPU 变化曲线")

        legendItems.orientation = .horizontal
        legendItems.alignment = .centerY
        legendItems.spacing = 12
        let legends = horizontal([legendItems, spacer(), coverage], spacing: 12)
        let graph = stack([graphHeader, chart, legends], spacing: 9)
        stretchHorizontally(graph)

        configure(processes, columns: [("process", "进程", 116), ("pid", "PID", 49), ("source", "归属依据", 65),
                                        ("footprint", "Footprint", 76), ("rss", "RSS", 79)])
        configure(stages, columns: [("time", "时间", 51), ("event", "事件", 156)])
        processSectionTitle.setContentHuggingPriority(.required, for: .vertical)
        eventSectionTitle.setContentHuggingPriority(.required, for: .vertical)
        let processScroll = scroll(table: processes, height: nil, minHeight: 140)
        let stageScroll = scroll(table: stages, height: nil, minHeight: 140)
        processScroll.setContentHuggingPriority(.init(1), for: .vertical)
        stageScroll.setContentHuggingPriority(.init(1), for: .vertical)
        let detail = stack([processSectionTitle, processScroll], spacing: 7)
        let markers = stack([eventSectionTitle, stageScroll], spacing: 7)
        detail.setHuggingPriority(.init(1), for: .vertical)
        markers.setHuggingPriority(.init(1), for: .vertical)
        stretchHorizontally(detail)
        stretchHorizontally(markers)
        let detailPanel = panelBox(detail, inset: 10)
        let markerPanel = panelBox(markers, inset: 10)
        detailPanel.setContentHuggingPriority(.init(1), for: .vertical)
        markerPanel.setContentHuggingPriority(.init(1), for: .vertical)
        markerPanel.widthAnchor.constraint(equalToConstant: 231).isActive = true
        let tables = horizontal([detailPanel, markerPanel], spacing: 11)
        detailPanel.widthAnchor.constraint(equalTo: tables.widthAnchor, constant: -242).isActive = true
        tables.alignment = .height
        tables.setHuggingPriority(.init(1), for: .vertical)
        tables.setContentHuggingPriority(.init(1), for: .vertical)

        header.setHuggingPriority(.init(700), for: .vertical)
        header.setContentHuggingPriority(.init(700), for: .vertical)
        statusRow.setHuggingPriority(.init(700), for: .vertical)
        statusRow.setContentHuggingPriority(.init(700), for: .vertical)
        statsRow.setHuggingPriority(.init(700), for: .vertical)
        statsRow.setContentHuggingPriority(.init(700), for: .vertical)
        compareBox.setContentHuggingPriority(.init(700), for: .vertical)
        graph.setHuggingPriority(.init(700), for: .vertical)
        graph.setContentHuggingPriority(.init(700), for: .vertical)
        baseline.setContentHuggingPriority(.init(700), for: .vertical)

        let workspace = stack([header, statusRow, statsRow, compareBox, graph, tables, baseline], spacing: 13)
        workspace.detachesHiddenViews = true
        stretchHorizontally(workspace)
        document.pin(workspace, inset: 21)
        return pane
    }

    private func configure(_ table: NSTableView, columns: [(String, String, CGFloat)], headers: Bool = true) {
        table.delegate = self
        table.dataSource = self
        table.rowHeight = 27
        table.usesAlternatingRowBackgroundColors = headers
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = headers ? .inset : .sourceList
        table.allowsColumnReordering = false
        table.allowsColumnSelection = false
        if !headers { table.headerView = nil }
        for (name, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(name))
            column.title = title
            column.minWidth = name == "process" || name == "event" || name == "app" ? 100 : width
            column.width = width
            column.resizingMask = name == "process" || name == "event" || name == "app" ? [.autoresizingMask] : []
            table.addTableColumn(column)
        }
        if table === processes || table === compareTable {
            table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        }
    }

    private func scroll(table: NSTableView, height: CGFloat?, minHeight: CGFloat? = nil) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = table
        if let height {
            scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
        } else if let minHeight {
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight).isActive = true
        }
        return scroll
    }

    private func reloadApps() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        filteredApps = recorder.apps.filter { app in
            if onlySelectedFilter && !recorder.isSelected(app) { return false }
            return query.isEmpty || (app.localizedName ?? "").localizedCaseInsensitiveContains(query) ||
                (app.bundleIdentifier ?? "").localizedCaseInsensitiveContains(query) ||
                String(app.processIdentifier).contains(query)
        }
        let selectedCount = recorder.selectedApps.count
        filterControl.setLabel(selectedCount > 0 ? "仅已选 (\(selectedCount))" : "仅已选", forSegment: 1)
        clearSelectionButton.isHidden = selectedCount == 0 || recorder.active || recorder.opening

        updatingSelection = true
        appTable.reloadData()
        if selectedCount == 1,
           let row = filteredApps.firstIndex(where: { $0.processIdentifier == recorder.selectedApp?.processIdentifier }) {
            appTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            appTable.deselectAll(nil)
        }
        updatingSelection = false

        if onlySelectedFilter {
            appCount.stringValue = "仅显示已选 · \(filteredApps.count) / \(recorder.apps.count) 个应用"
        } else if selectedCount > 1 {
            appCount.stringValue = "已选 \(selectedCount) 个应用参与对比 · 共 \(filteredApps.count) 个"
        } else {
            appCount.stringValue = "\(filteredApps.count) 个应用"
        }
    }

    private func publish() {
        let sessionKey = recorder.sessions.map(\.id.uuidString).joined(separator: ",")
        if displayedSessionKey != sessionKey {
            displayedSessionKey = sessionKey
            chart.clearHover()
        }

        let sessions = recorder.sessions
        let isComparing = recorder.isComparing
        let recording = recorder.recording
        let selected = recorder.selectedApp
        let showCompareHeader = isComparing || (sessions.isEmpty && recorder.isCompareSelection)

        if showCompareHeader {
            let names = isComparing
                ? sessions.map(\.recording.target.name)
                : recorder.selectedApps.map { $0.localizedName ?? $0.bundleIdentifier ?? "未命名应用" }
            title.stringValue = "多应用对比（\(names.count) 个）"
            subtitle.stringValue = names.joined(separator: "  ·  ")
            targetIcon.image = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: nil)
            targetIcon.contentTintColor = NSColor.systemTeal
            targetIcon.toolTip = nil
        } else {
            let displayed = recording?.target
            title.stringValue = displayed?.name ?? selected?.localizedName ?? "选择一个应用"
            if let pid = displayed?.process.key.pid ?? selected?.processIdentifier {
                subtitle.stringValue = "PID \(pid)  ·  \(displayed?.bundleIdentifier ?? selected?.bundleIdentifier ?? "本地应用")"
                targetIcon.contentTintColor = nil
                if let displayed, displayed.process.key.pid != selected?.processIdentifier {
                    if targetIcon.toolTip != displayed.bundlePath {
                        targetIcon.image = NSWorkspace.shared.icon(forFile: displayed.bundlePath)
                        targetIcon.toolTip = displayed.bundlePath
                    }
                } else {
                    targetIcon.image = selected?.icon
                    targetIcon.toolTip = selected?.bundleURL?.path
                }
            } else {
                subtitle.stringValue = "单选直接录制，或勾选多个应用同屏对比性能。"
                targetIcon.image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
                targetIcon.contentTintColor = .tertiaryLabelColor
                targetIcon.toolTip = nil
            }
        }

        let canChoose = !recorder.active && !recorder.opening
        appTable.isEnabled = canChoose
        clearSelectionButton.isHidden = recorder.selectedApps.isEmpty || !canChoose
        openButton.isEnabled = recorder.canReplaceRecording
        captureButton.isEnabled = recorder.active || (recorder.canReplaceRecording && !recorder.selectedApps.isEmpty)
        if recorder.active {
            captureButton.title = "停止录制"
        } else if recorder.isCompareSelection {
            captureButton.title = "开始对比 (\(recorder.selectedApps.count))"
        } else {
            captureButton.title = sessions.isEmpty ? "开始录制" : "录制所选应用"
        }
        markerButton.isEnabled = recorder.active
        exportButton.isEnabled = recorder.hasSamples
        historySheet?.setActions(canOpen: recorder.canReplaceRecording,
                                 canRetry: recorder.historySaveFailed)

        let clock = Format.time(recorder.elapsed)
        if time.stringValue != clock { time.stringValue = clock }
        if recorder.active {
            status.stringValue = "●  \(recorder.status)"
            status.textColor = NSColor(srgbRed: 0.76, green: 0.27, blue: 0.23, alpha: 1)
        } else {
            status.stringValue = recorder.status
            status.textColor = .secondaryLabelColor
        }

        statsRow.isHidden = isComparing
        compareBox.isHidden = !isComparing

        let frame = recorder.latest
        let recorderFrame = recorder.latestRecorderFrame
        ownUsage.stringValue = "录制器  \(Format.memory(recorderFrame?.recorderFootprintBytes))  ·  CPU \(Format.cpu(recorderFrame?.recorderCPUPercent))"

        if isComparing {
            updatingSelection = true
            compareTable.reloadData()
            if let idx = sessions.firstIndex(where: { $0.id == recorder.inspectedSessionID }) {
                compareTable.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
            }
            updatingSelection = false
        } else {
            memoryStat.valueLabel.stringValue = Format.memory(frame?.footprintBytes)
            peakStat.valueLabel.stringValue = Format.memory(recording?.peakFootprint)
            webStat.valueLabel.stringValue = Format.memory(frame?.webFootprintBytes)
            cpuStat.valueLabel.stringValue = Format.cpu(frame?.cpuPercent)
        }

        updateLegends()

        if let frame {
            let prefix = isComparing ? "\(recording?.target.name ?? "") · " : ""
            if let unknown = frame.unknownWebKitCount, unknown > 0 {
                coverage.stringValue = "\(prefix)\(unknown) 个 WebKit 进程归属待确认"
            } else if frame.unknownWebKitCount == nil || !frame.complete {
                coverage.stringValue = "\(prefix)本次进程清单不完整"
            } else if !frame.hasCoalitionEvidence {
                coverage.stringValue = "\(prefix)使用进程树确认归属"
            } else {
                coverage.stringValue = "\(prefix)\(frame.processes.count) 个已确认进程"
            }
        } else {
            coverage.stringValue = "WebKit 归属将在录制后显示"
        }

        if isComparing, let name = recording?.target.name {
            processSectionTitle.stringValue = "已确认的进程 · \(name)"
            eventSectionTitle.stringValue = "录制事件 · \(name)"
        } else {
            processSectionTitle.stringValue = "已确认的进程"
            eventSectionTitle.stringValue = "录制事件"
        }

        processRows = frame?.processes ?? []
        let latestEvents = Array((recording?.events ?? []).suffix(100).reversed())
        if latestEvents.count != eventRows.count || latestEvents.first?.seconds != eventRows.first?.seconds ||
            latestEvents.first?.label != eventRows.first?.label {
            eventRows = latestEvents
            stages.reloadData()
        }
        processes.reloadData()
        baseline.stringValue = baselineText(recording)
        chart.needsDisplay = true
    }

    private func updateLegends() {
        let sessions = recorder.sessions
        let signature: String
        if sessions.count > 1 {
            signature = "multi:" + sessions.map { "\($0.id.uuidString):\($0.recording.target.name)" }.joined(separator: "|")
        } else {
            signature = "single:\(chart.metric.rawValue)"
        }
        guard signature != legendSignature else { return }
        legendSignature = signature
        for view in legendItems.arrangedSubviews {
            legendItems.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if sessions.count > 1 {
            for (index, session) in sessions.enumerated() {
                legendItems.addArrangedSubview(legend(session.recording.target.name, symbol: "circle.fill",
                                                      color: TimelineView.seriesColor(at: index)))
            }
        } else if chart.metric == .cpu {
            legendItems.addArrangedSubview(legend("应用 CPU", symbol: "minus", color: TimelineView.totalColor))
        } else {
            legendItems.addArrangedSubview(legend("总量", symbol: "minus", color: TimelineView.totalColor))
            legendItems.addArrangedSubview(legend("主进程", symbol: "minus", color: TimelineView.mainColor))
            legendItems.addArrangedSubview(legend("WebKit", symbol: "minus", color: TimelineView.webColor))
        }
    }

    private func baselineText(_ recording: Recording?) -> String {
        guard let recording else { return "标记「回到空闲」可比较各轮基线" }
        var nextStage = Double.infinity
        var readings: [Frame] = []
        var hasMarker = false
        for event in recording.events.reversed() where event.kind == .stage {
            if event.label == "回到空闲" || event.label == "空闲基线" {
                hasMarker = true
                let start = event.seconds + 5
                let end = min(event.seconds + 15, nextStage)
                var low = 0
                var high = recording.frames.count
                while low < high {
                    let middle = (low + high) / 2
                    if recording.frames[middle].seconds < start { low = middle + 1 }
                    else { high = middle }
                }
                if let frame = recording.frames.dropFirst(low).prefix(while: { $0.seconds < end })
                    .first(where: { $0.footprintBytes != nil }) {
                    readings.append(frame)
                    if readings.count == 2 { break }
                }
            }
            nextStage = event.seconds
        }
        let prefix = recorder.isComparing ? "\(recording.target.name) · " : ""
        guard let latest = readings.first, let end = latest.footprintBytes else {
            return hasMarker ? "\(prefix)等待空闲标记后的完整读数" : "标记「回到空闲」可比较各轮基线"
        }
        guard readings.count == 2, let start = readings.last?.footprintBytes else {
            return "\(prefix)已确认进程的空闲基线  \(Format.memory(end))"
        }
        guard readings.last?.processKeys == latest.processKeys else {
            return "\(prefix)已确认进程的空闲基线  \(Format.memory(end))  ·  进程成员已变化"
        }
        let delta = (Double(end) - Double(start)) / 1_048_576
        return "\(prefix)已确认进程的空闲基线  \(Format.memory(start)) → \(Format.memory(end))  ·  " + String(format: "%+.1f MiB", delta)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === appTable { return filteredApps.count }
        if tableView === compareTable { return recorder.sessions.count }
        if tableView === processes { return processRows.count }
        return eventRows.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView === appTable ? AppSelectionRow() : nil
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === appTable {
            let app = filteredApps[row]
            let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleAppCheck(_:)))
            checkbox.state = recorder.isSelected(app) ? .on : .off
            checkbox.tag = Int(app.processIdentifier)
            checkbox.controlSize = .small
            checkbox.isEnabled = !recorder.active && !recorder.opening
            checkbox.setContentHuggingPriority(.required, for: .horizontal)

            let icon = NSImageView(image: app.icon ?? NSImage())
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 24).isActive = true

            let name = label(app.localizedName ?? app.bundleIdentifier ?? "未命名应用", size: 12, weight: .medium)
            name.lineBreakMode = .byTruncatingTail
            let pid = label("PID \(app.processIdentifier)", size: 10, color: .secondaryLabelColor, monospaced: true)

            var views: [NSView] = [checkbox, icon, stack([name, pid], spacing: 2), spacer()]
            if recorder.selectedApps.count > 1, let order = recorder.selectionOrder(of: app) {
                let dot = NSImageView(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil) ?? NSImage())
                dot.contentTintColor = TimelineView.seriesColor(at: order)
                dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
                dot.heightAnchor.constraint(equalToConstant: 8).isActive = true
                views.append(dot)
            }
            return horizontal(views, spacing: 6)
        }

        let column = tableColumn?.identifier.rawValue ?? ""
        if tableView === compareTable {
            let session = recorder.sessions[row]
            let frame = session.recording.frames.last
            if column == "app" {
                let dot = NSImageView(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil) ?? NSImage())
                dot.contentTintColor = TimelineView.seriesColor(at: row)
                dot.widthAnchor.constraint(equalToConstant: 9).isActive = true
                dot.heightAnchor.constraint(equalToConstant: 9).isActive = true
                let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: session.recording.target.bundlePath))
                icon.imageScaling = .scaleProportionallyUpOrDown
                icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
                icon.heightAnchor.constraint(equalToConstant: 18).isActive = true
                let suffix = (!session.active && recorder.active) ? "（已退出）" : ""
                let name = label(session.recording.target.name + suffix, size: 12, weight: .medium)
                name.lineBreakMode = .byTruncatingTail
                return horizontal([dot, icon, name, spacer()], spacing: 6)
            }
            let text: String
            switch column {
            case "footprint": text = Format.memory(frame?.footprintBytes ?? frame?.mainFootprintBytes)
            case "peak": text = Format.memory(session.recording.peakFootprint ?? session.recording.graphPeakFootprint)
            case "web": text = Format.memory(frame?.webFootprintBytes)
            case "cpu": text = Format.cpu(frame?.cpuPercent)
            case "peakCPU": text = Format.cpu(session.recording.peakCPU)
            default: text = frame.map { String($0.processes.count) } ?? "—"
            }
            let view = label(text, size: 11, monospaced: true)
            view.lineBreakMode = .byTruncatingTail
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return centeredCell(view)
        }

        if tableView === processes {
            let p = processRows[row]
            let string: String
            switch column {
            case "process": string = p.process.role == .helper ? p.process.name : Format.role(p.process.role)
            case "pid": string = String(p.process.key.pid)
            case "source": string = Format.attribution(p.process.attribution)
            case "footprint": string = Format.memory(p.footprintBytes)
            default: string = Format.memory(p.rssBytes)
            }
            let view = label(string, size: 11, monospaced: column != "process" && column != "source")
            view.lineBreakMode = .byTruncatingTail
            view.toolTip = p.process.executable
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return centeredCell(view)
        }

        let event = eventRows[row]
        let text: String
        if column == "time" {
            text = Format.time(event.seconds)
        } else if event.kind == .processAdded || event.kind == .processRemoved {
            let label = event.label.replacingOccurrences(of: "com.apple.WebKit.", with: "WebKit ")
            text = (event.kind == .processAdded ? "加入 " : "移除 ") + label
        } else {
            text = event.label
        }
        let view = label(text, size: 11, monospaced: column == "time")
        view.lineBreakMode = .byTruncatingTail
        view.toolTip = event.pid.map { "\(event.label) (PID \($0))" } ?? event.label
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return centeredCell(view)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updatingSelection else { return }
        if notification.object as? NSTableView === compareTable {
            guard recorder.sessions.indices.contains(compareTable.selectedRow) else { return }
            recorder.inspectSession(recorder.sessions[compareTable.selectedRow].id)
            return
        }
        guard notification.object as? NSTableView === appTable,
              filteredApps.indices.contains(appTable.selectedRow) else { return }
        let app = filteredApps[appTable.selectedRow]
        if recorder.selectedApps.count <= 1 {
            recorder.select(app)
        } else if let session = recorder.sessions.first(where: { $0.recording.target.process.key.pid == app.processIdentifier }) {
            recorder.inspectSession(session.id)
        }
    }

    func controlTextDidChange(_ obj: Notification) { reloadApps() }

    @objc private func toggleAppCheck(_ sender: NSButton) {
        let pid = Int32(sender.tag)
        guard let app = recorder.apps.first(where: { $0.processIdentifier == pid }) else { return }
        recorder.toggleSelection(app)
    }

    @objc private func switchFilter(_ sender: NSSegmentedControl) {
        onlySelectedFilter = sender.selectedSegment == 1
        reloadApps()
    }

    @objc private func clearSelection() {
        recorder.clearSelection()
    }

    @objc private func toggleCapture() {
        if recorder.active { recorder.stop() }
        else { recorder.startSelected() }
    }

    @objc private func showHistory() {
        guard let window, window.attachedSheet == nil else { return }
        let history = historySheet ?? HistorySheet(
            history: recorder.history,
            open: { [weak recorder] value, id in recorder?.showHistoryRecording(value, id: id) ?? false },
            didRemove: { [weak recorder] removed in recorder?.historyDidRemove(removed) },
            retry: { [weak recorder] in recorder?.retryHistorySave() }
        )
        historySheet = history
        history.setActions(canOpen: recorder.canReplaceRecording,
                           canRetry: recorder.historySaveFailed)
        history.present(in: window)
    }

    @objc private func openApp() { if let window { recorder.openAndRecord(from: window) } }
    @objc private func refreshApps() { recorder.refreshApplications() }
    @objc private func switchMetric(_ sender: NSSegmentedControl) {
        chart.metric = .init(rawValue: sender.selectedSegment) ?? .footprint
        updateLegends()
    }

    @objc private func showMarkers() {
        menu(["空闲基线", "开始操作", "操作结束", "回到空闲"], action: #selector(mark(_:)), under: markerButton)
    }

    @objc private func mark(_ sender: NSMenuItem) { recorder.mark(sender.title) }

    @objc private func showExport() {
        if recorder.isComparing {
            menu(["导出对比 CSV（全部应用）", "导出当前应用 JSON", "导出当前应用 CSV"], action: #selector(export(_:)), under: exportButton)
        } else {
            menu(["导出 JSON", "导出 CSV"], action: #selector(export(_:)), under: exportButton)
        }
    }

    @objc private func export(_ sender: NSMenuItem) {
        guard let window else { return }
        if sender.title.contains("对比 CSV") {
            recorder.exportComparisonCSV(from: window)
        } else {
            recorder.export(csv: sender.title.hasSuffix("CSV"), from: window)
        }
    }

    private func menu(_ titles: [String], action: Selector, under anchor: NSView) {
        let menu = NSMenu()
        for title in titles {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: .init(x: anchor.bounds.minX, y: anchor.bounds.minY - 2), in: anchor)
    }

    private func makeButton(_ button: NSButton, action: Selector) {
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.setContentHuggingPriority(.required, for: .horizontal)
    }
}

private final class AppSelectionRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.systemTeal.withAlphaComponent(isEmphasized ? 0.24 : 0.16).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 2), xRadius: 7, yRadius: 7).fill()
    }
}

@MainActor
func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                   color: NSColor = .labelColor, monospaced: Bool = false) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = monospaced ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    field.textColor = color
    field.maximumNumberOfLines = 1
    field.setContentCompressionResistancePriority(.required, for: .vertical)
    return field
}

@MainActor
func stack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
    let view = NSStackView(views: views)
    view.orientation = .vertical
    view.distribution = .fill
    view.alignment = .leading
    view.spacing = spacing
    view.detachesHiddenViews = false
    view.setClippingResistancePriority(.required, for: .vertical)
    return view
}

@MainActor
func stretchHorizontally(_ stack: NSStackView) {
    NSLayoutConstraint.activate(stack.arrangedSubviews.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
}

@MainActor
func horizontal(_ views: [NSView], spacing: CGFloat) -> NSStackView {
    let view = NSStackView(views: views)
    view.orientation = .horizontal
    view.distribution = .fill
    view.alignment = .centerY
    view.spacing = spacing
    view.setClippingResistancePriority(.required, for: .vertical)
    return view
}

@MainActor
func spacer() -> NSView {
    let view = NSView()
    view.setContentHuggingPriority(.defaultLow, for: .horizontal)
    return view
}

@MainActor
private func legend(_ text: String, symbol: String, color: NSColor) -> NSView {
    let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
    icon.contentTintColor = color.blended(withFraction: 0.2, of: .labelColor) ?? color
    icon.widthAnchor.constraint(equalToConstant: symbol == "circle.fill" ? 8 : 12).isActive = true
    return horizontal([icon, label(text, size: 11, color: .secondaryLabelColor)], spacing: 4)
}

extension NSView {
    @MainActor func pin(_ view: NSView, inset: CGFloat) {
        addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            view.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset)
        ])
    }
}

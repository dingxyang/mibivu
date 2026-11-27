import AppKit
import RecorderCore
import UniformTypeIdentifiers

@MainActor
final class RecorderController {
    private final class Job: @unchecked Sendable {
        let sampler: Sampler
        let start: TimeInterval
        init(target: TrackedProcess, start: TimeInterval) {
            self.sampler = Sampler(target: target)
            self.start = start
        }
    }

    private let reader = ProcessReader()
    private let queue = DispatchQueue(label: "dev.mibivu.sampling", qos: .utility)
    private var job: Job?
    private var requestPending = false
    private var timer: Timer?
    private var sessionStart: TimeInterval = 0
    let history: RecordingHistory
    private var pendingSaves: [UUID: Task<Void, Never>] = [:]
    private(set) var recordingID: UUID?
    private(set) var historySaveFailed = false
    private var exportedRecordingID: UUID?
    private(set) var recording: Recording?
    private(set) var selectedApp: NSRunningApplication?
    private(set) var opening = false
    private(set) var status = "等待录制"
    private(set) var apps: [NSRunningApplication] = []
    private var applicationPIDs: Set<Int32> = []
    private var workspaceObservers: [NSObjectProtocol] = []
    var onUpdate: (() -> Void)?
    var onApps: (() -> Void)?
    var onHistoryChange: (() -> Void)?

    init(history: RecordingHistory = RecordingHistory()) {
        self.history = history
    }

    private var hasUnpreservedHistory: Bool { historySaveFailed && exportedRecordingID != recordingID }
    var canReplaceRecording: Bool { !active && !opening && pendingSaves.isEmpty && !hasUnpreservedHistory }
    var needsHistoryFlush: Bool { active || !pendingSaves.isEmpty || hasUnpreservedHistory }

    var active: Bool { job != nil }
    var latest: Frame? { recording?.frames.last }
    var hasSamples: Bool { !(recording?.frames.isEmpty ?? true) }
    var elapsed: TimeInterval {
        if active { return ProcessInfo.processInfo.systemUptime - sessionStart }
        return recording?.endSeconds ?? latest?.seconds ?? 0
    }

    func watchApplications() {
        refreshApplications()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshApplications() }
            })
        }
    }

    func dispose() {
        if active { finish(kind: .stopped, label: "停止录制") }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach(center.removeObserver)
        workspaceObservers.removeAll()
    }

    func refreshApplications() {
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.processIdentifier > 0 && !$0.isTerminated && $0.bundleURL?.pathExtension == "app"
        }
        applicationPIDs = Set(running.map(\.processIdentifier))
        apps = running.filter {
            $0.processIdentifier > 0 && $0.processIdentifier != getpid() &&
            ($0.activationPolicy == .regular ||
             ($0.activationPolicy == .accessory && $0.bundleURL?.path.hasPrefix("/System/Library/") == false))
        }.sorted {
            let comparison = ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "")
            return comparison == .orderedSame ? $0.processIdentifier < $1.processIdentifier : comparison == .orderedAscending
        }
        if !active, selectedApp?.isTerminated == true { selectedApp = nil }
        onApps?()
        onUpdate?()
    }

    func select(_ app: NSRunningApplication) {
        guard !active, !opening else { return }
        selectedApp = app
        onUpdate?()
    }

    func startSelected() {
        guard canReplaceRecording, let selectedApp else { return }
        start(app: selectedApp, startedAt: Date(), base: ProcessInfo.processInfo.systemUptime, launched: false)
    }

    func openAndRecord(from window: NSWindow) {
        guard canReplaceRecording else { return }
        let panel = NSOpenPanel()
        panel.title = "选择要录制的应用"
        panel.prompt = "开始录制"
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await self?.open(url) }
        }
    }

    private func open(_ url: URL) async {
        guard canReplaceRecording else { return }
        let canonical = url.resolvingSymlinksInPath()
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == canonical.path
        }) {
            select(running)
            startSelected()
            return
        }

        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        opening = true
        status = "正在打开应用…"
        onUpdate?()
        do {
            let app = try await NSWorkspace.shared.openApplication(at: canonical, configuration: configuration)
            opening = false
            start(app: app, startedAt: now, base: uptime, launched: true)
        } catch {
            opening = false
            status = "无法打开应用 · \(error.localizedDescription)"
            onUpdate?()
        }
    }

    private func start(app: NSRunningApplication, startedAt: Date, base: TimeInterval, launched: Bool) {
        guard app.processIdentifier != getpid(), let url = app.executableURL, let bundle = app.bundleURL,
              !app.isTerminated, let process = reader.target(pid: app.processIdentifier, executableURL: url) else {
            status = "无法确认应用进程，请刷新列表后重试"
            onUpdate?()
            return
        }

        selectedApp = app
        let name = app.localizedName ?? bundle.deletingPathExtension().lastPathComponent
        let target = AppTarget(name: name, bundleIdentifier: app.bundleIdentifier, bundlePath: bundle.path, process: process)
        recording = Recording(target: target, startedAt: startedAt)
        recordingID = UUID()
        historySaveFailed = false
        sessionStart = base
        job = Job(target: process, start: base)
        add(.init(seconds: 0, kind: launched ? .openedApp : .started, label: launched ? "请求启动 \(name)" : "开始录制 \(name)"))
        status = "正在录制"
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
        onUpdate?()
    }

    private func tick() {
        guard let job, !requestPending else { return }
        if elapsed >= 3_600 {
            finish(kind: .limitReached, label: "达到 60 分钟录制上限")
            return
        }
        requestPending = true
        let applicationPIDs = self.applicationPIDs
        queue.async { [weak self] in
            let seconds = ProcessInfo.processInfo.systemUptime - job.start
            let result = job.sampler.collect(seconds: seconds, applicationPIDs: applicationPIDs)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.requestPending = false
                guard self.job === job else {
                    if self.active { self.tick() }
                    return
                }
                for event in result.events { self.add(event) }
                if let frame = result.frame { self.recording?.append(frame) }
                if result.targetEnded {
                    self.finish(kind: .exited, label: "目标进程结束或身份失效")
                } else {
                    self.onUpdate?()
                }
            }
        }
    }

    func mark(_ name: String) {
        guard active else { return }
        add(.init(seconds: elapsed, kind: .stage, label: name))
        onUpdate?()
    }

    func stop() { if active { finish(kind: .stopped, label: "停止录制") } }

    private func finish(kind: RecordingEvent.Kind, label: String) {
        let seconds = elapsed
        add(.init(seconds: seconds, kind: kind, label: label))
        recording?.endSeconds = seconds
        timer?.invalidate()
        timer = nil
        status = label
        job = nil
        if let value = recording, let id = recordingID, hasSamples {
            saveHistory(value, id: id, after: label)
        }
        if selectedApp?.isTerminated == true { selectedApp = nil }
        onApps?()
        onUpdate?()
    }

    private func saveHistory(_ value: Recording, id: UUID, after label: String) {
        guard pendingSaves[id] == nil else { return }
        if recordingID == id { status = "\(label) · 正在保存历史…" }
        let store = history
        pendingSaves[id] = Task { [weak self] in
            do {
                try await store.save(value, id: id)
                guard let self else { return }
                self.pendingSaves[id] = nil
                if self.recordingID == id {
                    self.historySaveFailed = false
                    self.setNotice("\(label) · 已保存")
                }
                self.onHistoryChange?()
            } catch {
                guard let self else { return }
                self.pendingSaves[id] = nil
                if self.recordingID == id {
                    self.historySaveFailed = true
                    self.setNotice("历史保存失败 · \(error.localizedDescription)")
                }
            }
        }
    }

    func retryHistorySave() {
        guard historySaveFailed, let value = recording, let id = recordingID else { return }
        saveHistory(value, id: id, after: "录制结束")
        onUpdate?()
    }

    func finishForTermination() async -> Bool {
        stop()
        retryHistorySave()
        for save in Array(pendingSaves.values) { await save.value }
        return !hasUnpreservedHistory
    }

    func showHistoryRecording(_ value: Recording, id: UUID) -> Bool {
        guard canReplaceRecording else { return false }
        recordingID = id
        recording = value
        selectedApp = nil
        status = "历史录制"
        onApps?()
        onUpdate?()
        return true
    }

    func historyDidRemove(_ removed: Set<UUID>) {
        guard !active, let id = recordingID, removed.contains(id), pendingSaves[id] == nil else { return }
        recording = nil
        recordingID = nil
        historySaveFailed = false
        status = "录制已删除"
        onUpdate?()
    }

    private func add(_ event: RecordingEvent) {
        guard let previous = recording?.events.last, previous.seconds > event.seconds else {
            recording?.events.append(event)
            return
        }
        let index = recording?.events.firstIndex { $0.seconds > event.seconds } ?? 0
        recording?.events.insert(event, at: index)
    }

    func export(csv: Bool, from window: NSWindow) {
        guard let value = recording, let id = recordingID, hasSamples else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [csv ? .commaSeparatedText : .json]
        let sanitized = value.target.name.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = "\(sanitized)-\(value.target.process.key.pid).\(csv ? "csv" : "json")"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.queue.async { [weak self] in
                do {
                    let data = try csv ? value.csv() : value.json()
                    try data.write(to: url, options: .atomic)
                    DispatchQueue.main.async {
                        guard let self, self.recordingID == id else { return }
                        if value.endSeconds != nil { self.exportedRecordingID = id }
                        self.setNotice("已导出 \(url.lastPathComponent)")
                    }
                } catch {
                    let message = error.localizedDescription
                    DispatchQueue.main.async { self?.setNotice("导出失败 · \(message)") }
                }
            }
        }
    }

    private func setNotice(_ message: String) {
        status = message
        onUpdate?()
    }
}

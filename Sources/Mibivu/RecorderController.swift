import AppKit
import RecorderCore
import UniformTypeIdentifiers

struct RecordingSession {
    let id: UUID
    var recording: Recording
    var active: Bool
}

@MainActor
final class RecorderController {
    private final class Job: @unchecked Sendable {
        final class Entry {
            let id: UUID
            let sampler: Sampler
            var active = true

            init(id: UUID, target: TrackedProcess, sampleRecorder: Bool) {
                self.id = id
                self.sampler = Sampler(target: target, sampleRecorder: sampleRecorder)
            }
        }

        let reader = ProcessReader()
        let entries: [Entry]
        let start: TimeInterval

        init(targets: [(UUID, TrackedProcess)], start: TimeInterval) {
            self.entries = targets.enumerated().map { index, item in
                Entry(id: item.0, target: item.1, sampleRecorder: index == 0)
            }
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
    private var failedSaveIDs: Set<UUID> = []
    private var exportedIDs: Set<UUID> = []
    private(set) var sessions: [RecordingSession] = []
    private(set) var inspectedSessionID: UUID?
    private(set) var selectedApps: [NSRunningApplication] = []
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

    var selectedApp: NSRunningApplication? { selectedApps.first }
    var isComparing: Bool { sessions.count > 1 }
    var isCompareSelection: Bool { selectedApps.count > 1 }

    var inspectedSession: RecordingSession? {
        if let id = inspectedSessionID, let match = sessions.first(where: { $0.id == id }) {
            return match
        }
        return sessions.first
    }

    var recording: Recording? { inspectedSession?.recording }
    var recordingID: UUID? { inspectedSession?.id }
    var historySaveFailed: Bool { !failedSaveIDs.isEmpty }
    private var hasUnpreservedHistory: Bool { !failedSaveIDs.subtracting(exportedIDs).isEmpty }
    var canReplaceRecording: Bool { !active && !opening && pendingSaves.isEmpty && !hasUnpreservedHistory }
    var needsHistoryFlush: Bool { active || !pendingSaves.isEmpty || hasUnpreservedHistory }

    var active: Bool { job != nil }
    var latest: Frame? { recording?.frames.last }
    var latestRecorderFrame: Frame? {
        sessions.lazy.compactMap { $0.recording.frames.last }.first { $0.recorderFootprintBytes != nil }
    }
    var hasSamples: Bool { sessions.contains { !$0.recording.frames.isEmpty } }
    var elapsed: TimeInterval {
        if active { return ProcessInfo.processInfo.systemUptime - sessionStart }
        return sessions.compactMap { $0.recording.endSeconds ?? $0.recording.frames.last?.seconds }.max() ?? 0
    }

    func isSelected(_ app: NSRunningApplication) -> Bool {
        selectedApps.contains { $0.processIdentifier == app.processIdentifier }
    }

    func selectionOrder(of app: NSRunningApplication) -> Int? {
        selectedApps.firstIndex { $0.processIdentifier == app.processIdentifier }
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
        if !active {
            selectedApps.removeAll { $0.isTerminated }
        }
        onApps?()
        onUpdate?()
    }

    func select(_ app: NSRunningApplication) {
        guard !active, !opening else { return }
        selectedApps = [app]
        onApps?()
        onUpdate?()
    }

    func toggleSelection(_ app: NSRunningApplication) {
        guard !active, !opening else { return }
        if let index = selectedApps.firstIndex(where: { $0.processIdentifier == app.processIdentifier }) {
            selectedApps.remove(at: index)
        } else {
            selectedApps.append(app)
        }
        onApps?()
        onUpdate?()
    }

    func clearSelection() {
        guard !active, !opening else { return }
        selectedApps.removeAll()
        onApps?()
        onUpdate?()
    }

    func inspectSession(_ id: UUID) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        inspectedSessionID = id
        onUpdate?()
    }

    func startSelected() {
        guard canReplaceRecording, !selectedApps.isEmpty else { return }
        start(apps: selectedApps, startedAt: Date(), base: ProcessInfo.processInfo.systemUptime, launched: false)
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
            start(apps: [app], startedAt: now, base: uptime, launched: true)
        } catch {
            opening = false
            status = "无法打开应用 · \(error.localizedDescription)"
            onUpdate?()
        }
    }

    private func start(apps targets: [NSRunningApplication], startedAt: Date, base: TimeInterval, launched: Bool) {
        var resolved: [(NSRunningApplication, AppTarget)] = []
        var seenPIDs: Set<Int32> = []
        for app in targets {
            guard app.processIdentifier != getpid(),
                  !seenPIDs.contains(app.processIdentifier),
                  let url = app.executableURL,
                  let bundle = app.bundleURL,
                  !app.isTerminated,
                  let process = reader.target(pid: app.processIdentifier, executableURL: url) else {
                continue
            }
            seenPIDs.insert(app.processIdentifier)
            let name = app.localizedName ?? bundle.deletingPathExtension().lastPathComponent
            let target = AppTarget(name: name, bundleIdentifier: app.bundleIdentifier, bundlePath: bundle.path, process: process)
            resolved.append((app, target))
        }
        guard !resolved.isEmpty else {
            status = "无法确认应用进程，请刷新列表后重试"
            onUpdate?()
            return
        }

        selectedApps = resolved.map(\.0)
        var newSessions: [RecordingSession] = []
        var jobTargets: [(UUID, TrackedProcess)] = []
        for (_, target) in resolved {
            let id = UUID()
            var rec = Recording(target: target, startedAt: startedAt)
            let eventLabel = launched ? "请求启动 \(target.name)" : "开始录制 \(target.name)"
            rec.events.append(.init(seconds: 0, kind: launched ? .openedApp : .started, label: eventLabel))
            newSessions.append(RecordingSession(id: id, recording: rec, active: true))
            jobTargets.append((id, target.process))
        }

        sessions = newSessions
        inspectedSessionID = newSessions.first?.id
        failedSaveIDs.removeAll()
        exportedIDs.removeAll()
        sessionStart = base
        job = Job(targets: jobTargets, start: base)
        status = newSessions.count > 1 ? "正在对比 \(newSessions.count) 个应用" : "正在录制"
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
        onApps?()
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
        let uid = getuid()
        queue.async { [weak self] in
            let seconds = ProcessInfo.processInfo.systemUptime - job.start
            let activeEntries = job.entries.filter(\.active)
            let needsSnapshot = activeEntries.contains {
                $0.sampler.needsTopologyRefresh(at: seconds, applicationPIDs: applicationPIDs)
            }
            let snapshot = needsSnapshot ? job.reader.snapshot(uid: uid, applications: applicationPIDs) : nil
            var results: [(UUID, SampleResult)] = []
            results.reserveCapacity(activeEntries.count)
            for entry in activeEntries {
                let result = entry.sampler.collect(seconds: seconds, applicationPIDs: applicationPIDs, snapshot: snapshot)
                if result.targetEnded { entry.active = false }
                results.append((entry.id, result))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.requestPending = false
                guard self.job === job else {
                    if self.active { self.tick() }
                    return
                }
                for (id, result) in results {
                    guard let idx = self.sessions.firstIndex(where: { $0.id == id }) else { continue }
                    for event in result.events { self.add(event, toSessionAt: idx) }
                    if let frame = result.frame { self.sessions[idx].recording.append(frame) }
                    if result.targetEnded && self.sessions[idx].active {
                        self.sessions[idx].active = false
                        let endSeconds = self.elapsed
                        self.add(.init(seconds: endSeconds, kind: .exited, label: "目标进程结束或身份失效"), toSessionAt: idx)
                        self.sessions[idx].recording.endSeconds = endSeconds
                    }
                }
                if self.sessions.allSatisfy({ !$0.active }) {
                    let message = self.sessions.count > 1 ? "全部目标进程已结束" : "目标进程结束或身份失效"
                    self.finish(kind: .exited, label: message)
                } else {
                    self.onUpdate?()
                }
            }
        }
    }

    func mark(_ name: String) {
        guard active else { return }
        let now = elapsed
        for idx in sessions.indices where sessions[idx].active {
            add(.init(seconds: now, kind: .stage, label: name), toSessionAt: idx)
        }
        onUpdate?()
    }

    func stop() { if active { finish(kind: .stopped, label: "停止录制") } }

    private func finish(kind: RecordingEvent.Kind, label: String) {
        let seconds = elapsed
        for idx in sessions.indices where sessions[idx].active {
            add(.init(seconds: seconds, kind: kind, label: label), toSessionAt: idx)
            sessions[idx].recording.endSeconds = seconds
            sessions[idx].active = false
        }
        timer?.invalidate()
        timer = nil
        status = label
        job = nil
        for session in sessions where !session.recording.frames.isEmpty {
            saveHistory(session.recording, id: session.id, after: label)
        }
        selectedApps.removeAll { $0.isTerminated }
        onApps?()
        onUpdate?()
    }

    private func saveHistory(_ value: Recording, id: UUID, after label: String) {
        guard pendingSaves[id] == nil else { return }
        if sessions.contains(where: { $0.id == id }) { status = "\(label) · 正在保存历史…" }
        let store = history
        pendingSaves[id] = Task { [weak self] in
            do {
                try await store.save(value, id: id)
                guard let self else { return }
                self.pendingSaves[id] = nil
                self.failedSaveIDs.remove(id)
                if self.pendingSaves.isEmpty && self.sessions.contains(where: { $0.id == id }) {
                    if self.failedSaveIDs.isEmpty {
                        self.setNotice("\(label) · 已保存")
                    } else {
                        self.setNotice("部分历史保存失败")
                    }
                }
                self.onHistoryChange?()
            } catch {
                guard let self else { return }
                self.pendingSaves[id] = nil
                if self.sessions.contains(where: { $0.id == id }) {
                    self.failedSaveIDs.insert(id)
                    self.setNotice("历史保存失败 · \(error.localizedDescription)")
                }
            }
        }
    }

    func retryHistorySave() {
        let targets = sessions.filter { failedSaveIDs.contains($0.id) }
        guard !targets.isEmpty else { return }
        for session in targets {
            saveHistory(session.recording, id: session.id, after: "录制结束")
        }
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
        sessions = [RecordingSession(id: id, recording: value, active: false)]
        inspectedSessionID = id
        failedSaveIDs.removeAll()
        exportedIDs.removeAll()
        selectedApps.removeAll()
        status = "历史录制"
        onApps?()
        onUpdate?()
        return true
    }

    func historyDidRemove(_ removed: Set<UUID>) {
        guard !active else { return }
        let removable = removed.filter { pendingSaves[$0] == nil }
        guard !removable.isEmpty else { return }
        let before = sessions.count
        sessions.removeAll { removable.contains($0.id) }
        guard sessions.count != before else { return }
        failedSaveIDs.subtract(removable)
        exportedIDs.subtract(removable)
        if let id = inspectedSessionID, !sessions.contains(where: { $0.id == id }) {
            inspectedSessionID = sessions.first?.id
        }
        if sessions.isEmpty { status = "录制已删除" }
        onUpdate?()
    }

    private func add(_ event: RecordingEvent, toSessionAt idx: Int) {
        guard let previous = sessions[idx].recording.events.last, previous.seconds > event.seconds else {
            sessions[idx].recording.events.append(event)
            return
        }
        let index = sessions[idx].recording.events.firstIndex { $0.seconds > event.seconds } ?? 0
        sessions[idx].recording.events.insert(event, at: index)
    }

    func export(csv: Bool, from window: NSWindow) {
        guard let session = inspectedSession, !session.recording.frames.isEmpty else { return }
        let value = session.recording
        let id = session.id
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
                        guard let self, self.sessions.contains(where: { $0.id == id }) else { return }
                        if value.endSeconds != nil { self.exportedIDs.insert(id) }
                        self.setNotice("已导出 \(url.lastPathComponent)")
                    }
                } catch {
                    let message = error.localizedDescription
                    DispatchQueue.main.async { self?.setNotice("导出失败 · \(message)") }
                }
            }
        }
    }

    func exportComparisonCSV(from window: NSWindow) {
        let nonEmpty = sessions.filter { !$0.recording.frames.isEmpty }
        guard !nonEmpty.isEmpty else { return }
        let recordings = nonEmpty.map(\.recording)
        let ids = nonEmpty.map(\.id)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "mibivu-compare-\(recordings.count)apps.csv"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.queue.async { [weak self] in
                do {
                    let data = Recording.comparisonCSV(recordings)
                    try data.write(to: url, options: .atomic)
                    DispatchQueue.main.async {
                        guard let self else { return }
                        for id in ids {
                            if self.sessions.first(where: { $0.id == id })?.recording.endSeconds != nil {
                                self.exportedIDs.insert(id)
                            }
                        }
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

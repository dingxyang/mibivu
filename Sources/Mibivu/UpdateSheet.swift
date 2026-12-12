import AppKit
import AppUpdater

@MainActor
final class UpdateSheet: NSWindowController {
    private let updater: GitHubUpdater
    private let preferences: UpdatePreferences
    private let onAvailableChange: (AvailableUpdate?) -> Void
    private let heading = label("软件更新", size: 22, weight: .semibold)
    private let subtitle = label("", size: 12, color: .secondaryLabelColor)
    private let notesView = NSTextView()
    private let notesScroll = NSScrollView()
    private let progressBar = NSProgressIndicator()
    private let detailLabel = label("", size: 11, color: .secondaryLabelColor)
    private let primaryButton = NSButton(title: "下载并安装", target: nil, action: nil)
    private let githubButton = NSButton(title: "在 GitHub 查看", target: nil, action: nil)
    private let skipButton = NSButton(title: "跳过此版本", target: nil, action: nil)
    private let closeButton = NSButton(title: "关闭", target: nil, action: nil)
    private let dateFormatter = DateFormatter()
    private let byteFormatter = ByteCountFormatter()

    private var availableUpdate: AvailableUpdate?
    private var stagedUpdate: StagedUpdate?
    private var activeTask: Task<Void, Never>?
    private var isBusy = false
    private var lastError: String?

    init(updater: GitHubUpdater = GitHubUpdater(),
         preferences: UpdatePreferences = UpdatePreferences(),
         onAvailableChange: @escaping (AvailableUpdate?) -> Void) {
        self.updater = updater
        self.preferences = preferences
        self.onAvailableChange = onAvailableChange
        let sheet = NSWindow(contentRect: .init(x: 0, y: 0, width: 540, height: 380),
                             styleMask: [.titled], backing: .buffered, defer: false)
        super.init(window: sheet)
        sheet.title = "软件更新"
        sheet.isReleasedWhenClosed = false
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .none
        byteFormatter.countStyle = .file
        sheet.contentView = makeContent()
        renderIdle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func checkInBackgroundIfNeeded() {
        guard preferences.shouldAutoCheck() else { return }
        guard !isBusy else { return }
        Task {
            do {
                let result = try await updater.checkForUpdates()
                preferences.lastCheckDate = Date()
                if case .updateAvailable(let update) = result, !preferences.isSkipped(update.version) {
                    availableUpdate = update
                    onAvailableChange(update)
                }
            } catch {
                // Silent background check: ignore network/API failures.
            }
        }
    }

    func present(in parent: NSWindow, forceCheck: Bool) {
        guard let window else { return }
        if window.sheetParent == nil {
            parent.beginSheet(window)
        }
        if forceCheck || availableUpdate == nil {
            startCheck()
        } else if let update = availableUpdate {
            renderAvailable(update)
        }
    }

    private func makeContent() -> NSView {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        notesView.isEditable = false
        notesView.isSelectable = true
        notesView.drawsBackground = true
        notesView.backgroundColor = .textBackgroundColor
        notesView.font = .systemFont(ofSize: 12)
        notesView.textColor = .labelColor
        notesView.textContainerInset = NSSize(width: 8, height: 8)
        notesView.isVerticallyResizable = true
        notesView.isHorizontallyResizable = false
        notesView.autoresizingMask = [.width]
        notesView.textContainer?.widthTracksTextView = true

        notesScroll.documentView = notesView
        notesScroll.hasVerticalScroller = true
        notesScroll.autohidesScrollers = true
        notesScroll.borderType = .bezelBorder
        notesScroll.heightAnchor.constraint(equalToConstant: 170).isActive = true

        progressBar.style = .bar
        progressBar.isIndeterminate = true
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.isHidden = true

        detailLabel.maximumNumberOfLines = 2
        detailLabel.lineBreakMode = .byWordWrapping

        configureButton(primaryButton, action: #selector(primaryAction))
        primaryButton.keyEquivalent = "\r"
        primaryButton.bezelColor = MibivuTheme.accent
        configureButton(githubButton, action: #selector(openGitHub))
        configureButton(skipButton, action: #selector(skipVersion))
        configureButton(closeButton, action: #selector(closeSheet))
        closeButton.keyEquivalent = "\u{1b}"

        let buttons = horizontal([githubButton, skipButton, spacer(), closeButton, primaryButton], spacing: 8)
        let body = stack([heading, subtitle, notesScroll, progressBar, detailLabel, buttons], spacing: 10)
        body.detachesHiddenViews = true
        stretchHorizontally(body)
        root.pin(body, inset: 18)
        return root
    }

    private func configureButton(_ button: NSButton, action: Selector) {
        button.bezelStyle = .rounded
        button.target = self
        button.action = action
    }

    private func startCheck() {
        activeTask?.cancel()
        isBusy = true
        lastError = nil
        heading.stringValue = "正在检查更新…"
        subtitle.stringValue = "当前版本 v\(updater.configuration.currentVersion) · GitHub 仓库 \(updater.configuration.repository)"
        notesScroll.isHidden = true
        progressBar.isHidden = false
        progressBar.isIndeterminate = true
        progressBar.startAnimation(nil)
        detailLabel.stringValue = "正在连接 GitHub Releases…"
        primaryButton.isHidden = true
        skipButton.isHidden = true
        githubButton.isHidden = false
        closeButton.title = "取消"

        activeTask = Task {
            do {
                let result = try await updater.checkForUpdates()
                guard !Task.isCancelled else { return }
                preferences.lastCheckDate = Date()
                isBusy = false
                progressBar.stopAnimation(nil)
                switch result {
                case .upToDate(let current, let latest):
                    availableUpdate = nil
                    onAvailableChange(nil)
                    renderUpToDate(current: current, latest: latest)
                case .updateAvailable(let update):
                    availableUpdate = update
                    if !preferences.isSkipped(update.version) {
                        onAvailableChange(update)
                    }
                    renderAvailable(update)
                }
            } catch {
                guard !Task.isCancelled else { return }
                isBusy = false
                progressBar.stopAnimation(nil)
                renderError(error.localizedDescription)
            }
        }
    }

    private func renderIdle() {
        heading.stringValue = "软件更新"
        subtitle.stringValue = "当前版本 v\(updater.configuration.currentVersion)"
        notesScroll.isHidden = true
        progressBar.isHidden = true
        detailLabel.stringValue = ""
        primaryButton.isHidden = false
        primaryButton.title = "检查更新"
        skipButton.isHidden = true
        closeButton.title = "关闭"
    }

    private func renderUpToDate(current: SemanticVersion, latest: SemanticVersion?) {
        heading.stringValue = "当前已是最新版本"
        if let latest {
            subtitle.stringValue = "当前版本 v\(current)（GitHub 最新版本 v\(latest)）"
        } else {
            subtitle.stringValue = "当前版本 v\(current)"
        }
        notesScroll.isHidden = true
        progressBar.isHidden = true
        detailLabel.stringValue = "无需更新。"
        primaryButton.isHidden = false
        primaryButton.isEnabled = true
        primaryButton.title = "重新检查"
        skipButton.isHidden = true
        githubButton.isHidden = false
        closeButton.title = "关闭"
    }

    private func renderAvailable(_ update: AvailableUpdate) {
        heading.stringValue = "发现新版本 v\(update.version)"
        var parts = ["当前 v\(updater.configuration.currentVersion) → 最新 v\(update.version)"]
        if let published = update.publishedAt {
            parts.append("发布于 \(dateFormatter.string(from: published))")
        }
        if let asset = update.asset, asset.size > 0 {
            parts.append(byteFormatter.string(fromByteCount: asset.size))
        }
        subtitle.stringValue = parts.joined(separator: " · ")

        notesScroll.isHidden = false
        notesView.string = update.notes.isEmpty ? "此版本未提供更新说明。" : update.notes
        notesView.scrollToBeginningOfDocument(nil)
        progressBar.isHidden = true

        let capability = UpdateInstaller.checkCapability()
        switch (update.asset, capability) {
        case (.some, .automatic):
            if updater.configuration.publicKey != nil {
                detailLabel.stringValue = "将从 GitHub 下载安装包，完成 SHA-256 与 Ed25519 签名校验后自动替换当前应用并重启。"
            } else {
                detailLabel.stringValue = "将从 GitHub 下载安装包，校验后自动替换当前应用并重启。"
            }
            primaryButton.title = "下载并安装"
            primaryButton.isHidden = false
            primaryButton.isEnabled = true
        case (.some, .manual(let reason)):
            detailLabel.stringValue = reason
            primaryButton.title = "下载并显示"
            primaryButton.isHidden = false
            primaryButton.isEnabled = true
        case (.none, _):
            detailLabel.stringValue = UpdateError.missingDownloadAsset.localizedDescription
            primaryButton.isHidden = true
        }

        skipButton.isHidden = false
        skipButton.isEnabled = true
        githubButton.isHidden = false
        closeButton.title = "稍后"
    }

    private func renderError(_ message: String) {
        lastError = message
        heading.stringValue = "更新检查失败"
        subtitle.stringValue = "当前版本 v\(updater.configuration.currentVersion)"
        notesScroll.isHidden = true
        progressBar.isHidden = true
        detailLabel.stringValue = message
        primaryButton.isHidden = false
        primaryButton.isEnabled = true
        primaryButton.title = "重试"
        skipButton.isHidden = true
        githubButton.isHidden = false
        closeButton.title = "关闭"
    }

    @objc private func primaryAction() {
        if isBusy { return }
        if lastError != nil || availableUpdate == nil {
            startCheck()
            return
        }
        guard let update = availableUpdate else { return }
        startDownloadAndInstall(update)
    }

    private func startDownloadAndInstall(_ update: AvailableUpdate) {
        activeTask?.cancel()
        isBusy = true
        lastError = nil
        primaryButton.isEnabled = false
        skipButton.isEnabled = false
        closeButton.title = "取消"
        progressBar.isHidden = false
        progressBar.isIndeterminate = true
        progressBar.startAnimation(nil)
        detailLabel.stringValue = "正在下载 \(update.asset?.name ?? "安装包")…"

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let staged = try await updater.downloadAndStage(update) { [weak self] received, expected in
                    Task { @MainActor [weak self] in
                        self?.updateProgress(received: received, expected: expected)
                    }
                }
                guard !Task.isCancelled else { return }
                stagedUpdate = staged
                isBusy = false
                progressBar.stopAnimation(nil)
                completeInstallation(staged)
            } catch {
                guard !Task.isCancelled else { return }
                isBusy = false
                progressBar.stopAnimation(nil)
                renderError(error.localizedDescription)
            }
        }
    }

    private func updateProgress(received: Int64, expected: Int64?) {
        guard isBusy else { return }
        let receivedText = byteFormatter.string(fromByteCount: received)
        if let expected, expected > 0 {
            progressBar.isIndeterminate = false
            progressBar.doubleValue = min(1, max(0, Double(received) / Double(expected)))
            let totalText = byteFormatter.string(fromByteCount: expected)
            detailLabel.stringValue = "正在下载… \(receivedText) / \(totalText)"
        } else {
            progressBar.isIndeterminate = true
            detailLabel.stringValue = "正在下载… \(receivedText)"
        }
    }

    private func completeInstallation(_ staged: StagedUpdate) {
        switch UpdateInstaller.checkCapability() {
        case .automatic(let targetAppURL):
            do {
                detailLabel.stringValue = "正在安装更新并重启 Mibivu…"
                try UpdateInstaller.launchReplacementScript(stagedAppURL: staged.appURL,
                                                            targetAppURL: targetAppURL,
                                                            stagingRootURL: staged.stagingRootURL)
                closeSheet()
                NSApp.terminate(nil)
            } catch {
                renderError(error.localizedDescription)
            }
        case .manual(let reason):
            NSWorkspace.shared.activateFileViewerSelecting([staged.appURL])
            progressBar.isHidden = true
            detailLabel.stringValue = "\(reason) 已在访达中显示新版本，请手动替换。"
            primaryButton.isHidden = true
            closeButton.title = "关闭"
        }
    }

    @objc private func openGitHub() {
        let url = availableUpdate?.releaseURL ?? updater.releasesPageURL
        NSWorkspace.shared.open(url)
    }

    @objc private func skipVersion() {
        if let version = availableUpdate?.version {
            preferences.skippedVersion = version.description
            onAvailableChange(nil)
        }
        closeSheet()
    }

    @objc private func closeSheet() {
        activeTask?.cancel()
        activeTask = nil
        isBusy = false
        progressBar.stopAnimation(nil)
        if let window, let parent = window.sheetParent {
            parent.endSheet(window)
        }
    }
}

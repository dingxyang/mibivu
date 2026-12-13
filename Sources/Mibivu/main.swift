import AppKit
import AppUpdater

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var portMenu: PortMenu?
    private var recorder: RecorderWindow?
    private var waitingForHistory = false
    private let updatePreferences = UpdatePreferences()
    private var autoCheckMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        let window = RecorderWindow()
        recorder = window
        portMenu = PortMenu { [weak self] in self?.openRecorder() }
        window.showWindow(nil)
        window.window?.makeKeyAndOrderFront(nil)
        Task {
            try? await Task.sleep(for: .seconds(2))
            window.checkForUpdatesInBackground()
        }
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        // 1. App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 Mibivu", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let checkItem = NSMenuItem(title: "检查更新…", action: #selector(checkForUpdates), keyEquivalent: "")
        checkItem.target = self
        appMenu.addItem(checkItem)
        let autoItem = NSMenuItem(title: "启动时自动检查更新", action: #selector(toggleAutoCheck(_:)), keyEquivalent: "")
        autoItem.target = self
        autoItem.state = updatePreferences.autoCheckEnabled ? .on : .off
        autoCheckMenuItem = autoItem
        appMenu.addItem(autoItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 Mibivu", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Mibivu", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // 2. File menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // 3. Edit menu
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        let findItem = editMenu.addItem(withTitle: "查找", action: #selector(focusSearch(_:)), keyEquivalent: "f")
        findItem.target = self
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // 4. View / Navigation menu
        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "视图")
        let moduleTitles = ["性能录制", "磁盘清理", "软件管理", "空间透视", "AI Agent 检查", "本地开发工具"]
        for (index, title) in moduleTitles.enumerated() {
            let item = viewMenu.addItem(withTitle: title, action: #selector(selectModule(_:)), keyEquivalent: "\(index + 1)")
            item.tag = index
            item.target = self
        }
        viewMenu.addItem(.separator())
        let refreshItem = viewMenu.addItem(withTitle: "刷新 / 重新扫描", action: #selector(refreshActiveModule(_:)), keyEquivalent: "r")
        refreshItem.target = self
        viewMenu.addItem(.separator())
        let fullScreenItem = viewMenu.addItem(withTitle: "进入全屏幕", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreenItem.keyEquivalentModifierMask = [.command, .control]
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // 5. Window menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "前置全部窗口", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    @objc private func checkForUpdates() {
        recorder?.showWindow(nil)
        recorder?.window?.makeKeyAndOrderFront(nil)
        recorder?.showUpdates(forceCheck: true)
    }

    @objc private func toggleAutoCheck(_ sender: NSMenuItem) {
        let enabled = !updatePreferences.autoCheckEnabled
        updatePreferences.autoCheckEnabled = enabled
        sender.state = enabled ? .on : .off
    }

    @objc private func selectModule(_ sender: NSMenuItem) {
        recorder?.selectModule(at: sender.tag)
    }

    @objc private func refreshActiveModule(_ sender: Any?) {
        recorder?.refreshActiveModule()
    }

    @objc private func focusSearch(_ sender: Any?) {
        recorder?.focusSearchField()
    }

    private func openRecorder() {
        recorder?.showWindow(nil)
        recorder?.window?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openRecorder()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if waitingForHistory { return .terminateLater }
        guard let recorder, recorder.needsHistoryFlush else { return .terminateNow }
        waitingForHistory = true
        Task {
            let saved = await recorder.finishForTermination()
            var shouldQuit = saved
            if !saved {
                let alert = NSAlert()
                alert.messageText = "最后一次录制未能保存"
                alert.informativeText = "可返回工作区导出当前录制。退出后这次录制将丢失。"
                alert.addButton(withTitle: "返回工作区")
                alert.addButton(withTitle: "仍然退出").hasDestructiveAction = true
                shouldQuit = alert.runModal() == .alertSecondButtonReturn
                if !shouldQuit { recorder.showWindow(nil) }
            }
            waitingForHistory = false
            sender.reply(toApplicationShouldTerminate: shouldQuit)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { recorder?.dispose() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()

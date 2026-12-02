import AppKit
import AppUpdater

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var recorder: RecorderWindow?
    private var waitingForHistory = false
    private let updatePreferences = UpdatePreferences()
    private var autoCheckMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let appMenu = NSMenu()
        let root = NSMenuItem()
        let items = NSMenu()
        items.addItem(withTitle: "关于 Mibivu", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let checkItem = NSMenuItem(title: "检查更新…", action: #selector(checkForUpdates), keyEquivalent: "")
        checkItem.target = self
        items.addItem(checkItem)
        let autoItem = NSMenuItem(title: "启动时自动检查更新", action: #selector(toggleAutoCheck(_:)), keyEquivalent: "")
        autoItem.target = self
        autoItem.state = updatePreferences.autoCheckEnabled ? .on : .off
        autoCheckMenuItem = autoItem
        items.addItem(autoItem)
        items.addItem(.separator())
        items.addItem(withTitle: "退出 Mibivu", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenu.addItem(root)
        root.submenu = items
        NSApp.mainMenu = appMenu
        let window = RecorderWindow()
        recorder = window
        window.showWindow(nil)
        window.window?.makeKeyAndOrderFront(nil)
        Task {
            try? await Task.sleep(for: .seconds(2))
            window.checkForUpdatesInBackground()
        }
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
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

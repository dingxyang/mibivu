import AppKit
import RecorderCore
import SwiftUI

@MainActor
final class PortMenu: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let openWindow: () -> Void

    init(openWindow: @escaping () -> Void) {
        self.openWindow = openWindow
        super.init()
        let button = item.button
        button?.image = NSImage(systemSymbolName: "network", accessibilityDescription: "Mibivu 本地端口")
        button?.toolTip = "本地端口与 Docker"
        button?.target = self
        button?.action = #selector(toggle)
        popover.behavior = .transient
    }

    @objc private func toggle(_ sender: NSStatusBarButton) {
        if popover.isShown { popover.performClose(nil); return }
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController = NSHostingController(rootView: PortPanel { [weak self] in
            self?.popover.performClose(nil)
            self?.openWindow()
        })
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }
}

private struct PortPanel: View {
    let openWindow: () -> Void
    @State private var docker = false
    @State private var query = ""
    @State private var listeners: [Listener] = []
    @State private var containers: [LocalServices.Container] = []
    @State private var failure: String?
    @State private var actionError: String?
    @State private var loading = false
    @State private var busy = false
    @State private var revision = 0
    @State private var forceTarget: Listener?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("本地服务", selection: $docker) {
                    Text("TCP 端口").tag(false)
                    Text("Docker").tag(true)
                }.labelsHidden().pickerStyle(.segmented)
                Button { revision += 1 } label: {
                    Image(systemName: "arrow.clockwise")
                }.help("刷新").disabled(loading || busy)
            }
            TextField(docker ? "搜索容器名称" : "搜索端口、进程或 PID", text: $query)
                .textFieldStyle(.roundedBorder)
            if let actionError {
                Text(actionError).foregroundStyle(.red).lineLimit(3).help(actionError)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if let failure {
                        Text(failure).foregroundStyle(.secondary).textSelection(.enabled)
                    } else if docker {
                        containerRows
                    } else {
                        portRows
                    }
                }.disabled(busy)
            }.frame(height: 300)
            Divider()
            HStack {
                Button("打开 Mibivu", action: openWindow)
                Spacer()
                if busy || loading { ProgressView().controlSize(.small) }
                Button("退出") { NSApp.terminate(nil) }
            }
        }
        .padding(16).frame(width: 410)
        .onChange(of: docker) { _ in query = ""; actionError = nil; failure = nil }
        .task(id: revision) {
            while !Task.isCancelled {
                if !busy { await refresh() }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
        .onChange(of: docker) { _ in revision += 1 }
        .alert("强制结束 \(forceTarget?.name ?? "")？", isPresented: Binding(
            get: { forceTarget != nil }, set: { if !$0 { forceTarget = nil } }
        ), presenting: forceTarget) { row in
            Button("强制结束", role: .destructive) { perform { try row.stop(force: true) } }
            Button("取消", role: .cancel) {}
        } message: { row in
            Text("PID \(String(row.pid)) 的所有端口都会关闭，未保存的数据可能丢失。")
        }
    }

    @ViewBuilder private var portRows: some View {
        let rows = listeners.filter { query.isEmpty || "\($0.port) \($0.name) \($0.pid)".localizedCaseInsensitiveContains(query) }
        if rows.isEmpty && !loading { Text(query.isEmpty ? "暂无 TCP 监听端口" : "没有匹配的端口") }
        ForEach(rows, id: \.self) { row in
            HStack {
                Text(String(row.port)).monospacedDigit().bold().frame(width: 54, alignment: .leading)
                Text(row.name).lineLimit(1).help(row.name)
                Spacer()
                Text("PID " + String(row.pid)).font(.caption).foregroundStyle(.secondary)
                Button("结束") { perform { try row.stop(force: false) } }
                    .disabled(!row.canStop)
                    .help(row.canStop ? "发送 SIGTERM，结束整个进程。右键可强制结束" : "仅能结束当前用户的其他进程")
            }
            .frame(height: 36).contentShape(Rectangle())
            .contextMenu {
                Button("强制结束…", role: .destructive) { forceTarget = row }.disabled(!row.canStop)
            }
            Divider()
        }
    }

    @ViewBuilder private var containerRows: some View {
        let rows = containers.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        if rows.isEmpty && !loading { Text(query.isEmpty ? "暂无容器" : "没有匹配的容器") }
        ForEach(rows) { row in
            HStack {
                Circle().fill(row.state == "running" ? Color.green : .gray).frame(width: 7, height: 7)
                Text(row.name).lineLimit(1).help(row.name)
                Spacer()
                Text(row.state).font(.caption).foregroundStyle(.secondary)
                Button(row.state == "running" ? "停止" : "启动") { perform { try row.toggle() } }
                    .disabled(!["running", "exited", "created"].contains(row.state))
            }.frame(height: 36)
            Divider()
        }
    }

    private func refresh() async {
        loading = true
        let showingDocker = docker
        do {
            if showingDocker {
                let result = try await Task.detached { try LocalServices.containers() }.value
                guard !Task.isCancelled else { return }
                containers = result
            } else {
                let result = try await Task.detached { try LocalServices.listeners() }.value
                guard !Task.isCancelled else { return }
                listeners = result
            }
            failure = nil
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
        }
        loading = false
    }

    private func perform(_ operation: @escaping @Sendable () throws -> Void) {
        busy = true
        actionError = nil
        Task {
            do {
                try await Task.detached(operation: operation).value
                try await Task.sleep(for: .milliseconds(300))
            } catch { actionError = error.localizedDescription }
            busy = false
            revision += 1
        }
    }
}

import AppKit
import DiskCore

@MainActor
final class DeveloperToolsView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var initialFocus: NSView { table }

    private let snapshotStore = ScanSnapshotStore.shared
    private let snapshotKey = "developer-tools"
    private let table = NSTableView()
    private let status = label("", size: 12, color: .secondaryLabelColor)
    private var entries: [DeveloperToolEntry] = []
    private var scan: Task<[DeveloperToolEntry], Never>?

    init() {
        super.init(frame: .zero)
        let refresh = makeActionButton("刷新", symbol: "arrow.clockwise", target: self, action: #selector(rescan))
        let header = horizontal([label("本地开发工具", size: MibivuTheme.pageTitleSize, weight: .semibold), spacer(), status, refresh], spacing: 12)
        configureDataTable(table, delegate: self, dataSource: self, columns: [
            ("tool", "工具", 96, false), ("version", "版本", 160, true),
            ("relationship", "管理来源与用途", 168, true), ("path", "位置", 265, true)
        ])
        let content = stack([header, makeScrollableTable(table)], spacing: 16)
        stretchHorizontally(content)
        pin(content, inset: 20)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func activateIfNeeded() {
        guard entries.isEmpty else { return }
        if let snapshot = snapshotStore.load([DeveloperToolEntry].self, key: snapshotKey),
           !snapshot.payload.isEmpty {
            entries = snapshot.payload
            table.reloadData()
            let installedCount = entries.filter { $0.path != "—" }.count
            status.stringValue = "检测到 \(installedCount) 项安装 · 历史记录（\(Format.snapshotTime(snapshot.updatedAt))）"
        } else {
            rescan()
        }
    }

    func cancel() {
        scan?.cancel()
        scan = nil
    }

    @objc func rescan() {
        guard scan == nil else { return }
        status.stringValue = entries.isEmpty ? "正在查询版本…" : "正在后台刷新版本…"
        let task = Task.detached(priority: .utility) { await DeveloperToolInventory.scan() }
        scan = task
        Task { [weak self] in
            let rows = await task.value
            guard let self, !task.isCancelled else { return }
            let now = Date()
            entries = rows
            table.reloadData()
            let installedCount = rows.filter { $0.path != "—" }.count
            status.stringValue = "检测到 \(installedCount) 项安装 · 更新于 \(Format.snapshotTime(now))"
            snapshotStore.saveInBackground(rows, key: snapshotKey, updatedAt: now)
            scan = nil
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = entries[row]
        let value: String
        switch tableColumn?.identifier.rawValue {
        case "tool": value = entry.name
        case "version": value = entry.version
        case "relationship": value = entry.relationship
        default: value = entry.path
        }
        let field = label(value, size: 12)
        field.lineBreakMode = .byTruncatingMiddle
        field.toolTip = value
        field.isSelectable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return centeredCell(field)
    }
}

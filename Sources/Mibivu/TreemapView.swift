import AppKit
import DiskCore

@MainActor
final class TreemapView: NSView {
    var currentNode: SpaceNode? {
        didSet {
            hoveredIndex = nil
            recomputeTiles()
            syncTooltip()
            needsDisplay = true
        }
    }

    var isScanning: Bool = false {
        didSet {
            syncTooltip()
            needsDisplay = true
        }
    }

    var onDrillDown: ((SpaceNode) -> Void)?
    var onReveal: ((SpaceNode) -> Void)?
    var onTrash: ((SpaceNode) -> Void)?

    private var tiles: [TreemapTile] = []
    private var hoveredIndex: Int?
    private var mouseLocation: CGPoint = .zero
    private var tracking: NSTrackingArea?
    private var contextMenuNode: SpaceNode?
    private let tooltipView = TreemapTooltipView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        tooltipView.isHidden = true
        addSubview(tooltipView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static let tilePalette: [NSColor] = [
        NSColor(srgbRed: 0.14, green: 0.52, blue: 0.46, alpha: 1), // teal
        NSColor(srgbRed: 0.22, green: 0.44, blue: 0.72, alpha: 1), // ocean
        NSColor(srgbRed: 0.68, green: 0.42, blue: 0.22, alpha: 1), // amber
        NSColor(srgbRed: 0.48, green: 0.34, blue: 0.68, alpha: 1), // violet
        NSColor(srgbRed: 0.70, green: 0.30, blue: 0.42, alpha: 1), // rose
        NSColor(srgbRed: 0.20, green: 0.56, blue: 0.64, alpha: 1), // cyan
        NSColor(srgbRed: 0.44, green: 0.58, blue: 0.26, alpha: 1), // olive
        NSColor(srgbRed: 0.64, green: 0.52, blue: 0.20, alpha: 1)  // ochre
    ]

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        recomputeTiles()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    private var contentRect: CGRect {
        bounds.insetBy(dx: 10, dy: 10)
    }

    private func recomputeTiles() {
        let rect = contentRect
        guard let node = currentNode, rect.width > 20, rect.height > 20 else {
            tiles = []
            return
        }
        tiles = TreemapLayout.compute(
            nodes: node.children,
            width: Double(rect.width),
            height: Double(rect.height),
            maxTiles: 36
        )
    }

    private func tileRect(for tile: TreemapTile) -> CGRect {
        let origin = contentRect.origin
        let raw = CGRect(
            x: origin.x + tile.x,
            y: origin.y + tile.y,
            width: tile.width,
            height: tile.height
        )
        return raw.insetBy(dx: 1.5, dy: 1.5)
    }

    private func tileIndex(at point: CGPoint) -> Int? {
        for (index, tile) in tiles.enumerated() {
            if tileRect(for: tile).contains(point) {
                return index
            }
        }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        mouseLocation = point
        let next = tileIndex(at: point)
        if next != hoveredIndex {
            hoveredIndex = next
            needsDisplay = true
            syncTooltip(redrawContent: true)
        } else if next != nil {
            positionTooltip()
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            syncTooltip()
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let idx = tileIndex(at: point), tiles.indices.contains(idx) else { return }
        let tile = tiles[idx]
        guard !tile.isAggregatedOther else { return }
        if tile.node.isDirectory && !tile.node.children.isEmpty {
            onDrillDown?(tile.node)
        } else if event.clickCount == 2 {
            onReveal?(tile.node)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let idx = tileIndex(at: point), tiles.indices.contains(idx) else { return nil }
        let tile = tiles[idx]
        guard !tile.isAggregatedOther else { return nil }
        contextMenuNode = tile.node

        let menu = NSMenu()
        if tile.node.isDirectory && !tile.node.children.isEmpty {
            let open = NSMenuItem(title: "进入目录", action: #selector(menuDrillDown), keyEquivalent: "")
            open.target = self
            menu.addItem(open)
        }
        let reveal = NSMenuItem(title: "在访达中显示", action: #selector(menuReveal), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)
        menu.addItem(.separator())
        let trash = NSMenuItem(title: "移到废纸篓", action: #selector(menuTrash), keyEquivalent: "")
        trash.target = self
        menu.addItem(trash)
        return menu
    }

    @objc private func menuDrillDown() {
        if let node = contextMenuNode { onDrillDown?(node) }
    }

    @objc private func menuReveal() {
        if let node = contextMenuNode { onReveal?(node) }
    }

    @objc private func menuTrash() {
        if let node = contextMenuNode { onTrash?(node) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let bg = NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11)
        MibivuTheme.canvasBackground.setFill()
        bg.fill()

        if tiles.isEmpty {
            let message: String
            if isScanning {
                message = "正在扫描目录空间占用，请稍候…"
            } else if let node = currentNode, node.skippedCount > 0 {
                message = "部分内容无法读取，请检查路径和访问权限后重新扫描"
            } else if currentNode == nil {
                message = "选择一个目录开始空间透视分析"
            } else {
                message = "当前目录为空或没有可显示的子项"
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor(srgbRed: 0.62, green: 0.69, blue: 0.75, alpha: 1)
            ]
            let str = NSAttributedString(string: message, attributes: attrs)
            let size = str.size()
            str.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
            return
        }

        for (index, tile) in tiles.enumerated() {
            let rect = tileRect(for: tile)
            guard rect.width >= 2, rect.height >= 2 else { continue }
            let isHovered = hoveredIndex == index

            let baseColor: NSColor
            if tile.isAggregatedOther {
                baseColor = NSColor(srgbRed: 0.25, green: 0.30, blue: 0.35, alpha: 1)
            } else {
                baseColor = Self.tilePalette[tile.colorIndex % Self.tilePalette.count]
            }

            let fillColor = isHovered ? (baseColor.blended(withFraction: 0.18, of: .white) ?? baseColor) : baseColor
            let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
            fillColor.setFill()
            path.fill()

            if isHovered {
                NSColor.white.withAlphaComponent(0.85).setStroke()
                path.lineWidth = 1.6
                path.stroke()
            } else {
                NSColor.white.withAlphaComponent(0.10).setStroke()
                path.lineWidth = 0.7
                path.stroke()
            }

            // Draw labels inside tiles that have enough space
            if rect.width >= 56 && rect.height >= 24 {
                NSGraphicsContext.saveGraphicsState()
                path.addClip()

                let nameStyle = NSMutableParagraphStyle()
                nameStyle.lineBreakMode = .byTruncatingTail
                let nameAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: rect.width >= 110 ? 11.5 : 10, weight: .semibold),
                    .foregroundColor: NSColor.white.withAlphaComponent(0.95),
                    .paragraphStyle: nameStyle
                ]
                let prefix = tile.node.isDirectory && !tile.isAggregatedOther ? "▸ " : ""
                let titleRect = CGRect(x: rect.minX + 6, y: rect.minY + 5, width: rect.width - 12, height: 16)
                NSString(string: prefix + tile.node.name).draw(in: titleRect, withAttributes: nameAttrs)

                if rect.height >= 38 {
                    let sizeAttrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                        .foregroundColor: NSColor.white.withAlphaComponent(0.78),
                        .paragraphStyle: nameStyle
                    ]
                    let sizeRect = CGRect(x: rect.minX + 6, y: rect.minY + 21, width: rect.width - 12, height: 14)
                    NSString(string: Format.diskSize(tile.node.sizeBytes)).draw(in: sizeRect, withAttributes: sizeAttrs)
                }

                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }

    private func syncTooltip(redrawContent: Bool = false) {
        guard !isScanning, let hoveredIndex, tiles.indices.contains(hoveredIndex) else {
            tooltipView.isHidden = true
            return
        }
        let tile = tiles[hoveredIndex]
        let total = max(1, currentNode?.sizeBytes ?? tile.node.sizeBytes)
        if redrawContent || tooltipView.tile != tile || tooltipView.totalBytes != total {
            tooltipView.configure(tile: tile, totalBytes: total)
        }
        tooltipView.isHidden = false
        positionTooltip()
    }

    private func positionTooltip() {
        let size = tooltipView.preferredSize
        var tx = mouseLocation.x + 14
        var ty = mouseLocation.y + 14
        if tx + size.width > bounds.maxX - 8 { tx = mouseLocation.x - size.width - 14 }
        if ty + size.height > bounds.maxY - 8 { ty = mouseLocation.y - size.height - 14 }
        tx = max(8, tx)
        ty = max(8, ty)
        tooltipView.frame = CGRect(origin: CGPoint(x: tx, y: ty), size: size)
    }
}

@MainActor
private final class TreemapTooltipView: NSView {
    private(set) var tile: TreemapTile?
    private(set) var totalBytes: UInt64 = 1
    private(set) var preferredSize: CGSize = CGSize(width: 220, height: 62)

    private var s1 = NSAttributedString()
    private var s2 = NSAttributedString()
    private var s3 = NSAttributedString()

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(tile: TreemapTile, totalBytes: UInt64) {
        self.tile = tile
        self.totalBytes = max(1, totalBytes)
        let ratio = Double(tile.node.sizeBytes) / Double(self.totalBytes)

        let line1 = tile.node.name
        let line2 = "\(Format.diskSize(tile.node.sizeBytes))  ·  占比 \(Format.percent(ratio))  ·  \(tile.node.fileCount) 个文件"
        let line3: String
        if tile.isAggregatedOther {
            line3 = "下方列表可查看全部明细"
        } else if tile.node.isDirectory && !tile.node.children.isEmpty {
            line3 = "单击进入目录  ·  右键访达/删除"
        } else {
            line3 = "双击在访达中显示  ·  右键删除"
        }

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let metaAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor(srgbRed: 0.78, green: 0.85, blue: 0.90, alpha: 1)
        ]
        let hintAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor(srgbRed: 0.56, green: 0.65, blue: 0.72, alpha: 1)
        ]

        s1 = NSAttributedString(string: line1, attributes: titleAttrs)
        s2 = NSAttributedString(string: line2, attributes: metaAttrs)
        s3 = NSAttributedString(string: line3, attributes: hintAttrs)

        let boxW = min(320, max(s1.size().width, max(s2.size().width, s3.size().width)) + 20)
        preferredSize = CGSize(width: boxW, height: 62)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let boxRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: boxRect, xRadius: 8, yRadius: 8)
        NSColor(srgbRed: 0.06, green: 0.08, blue: 0.11, alpha: 0.94).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        path.lineWidth = 1
        path.stroke()

        s1.draw(in: CGRect(x: 10, y: 7, width: bounds.width - 20, height: 16))
        s2.draw(in: CGRect(x: 10, y: 25, width: bounds.width - 20, height: 15))
        s3.draw(in: CGRect(x: 10, y: 42, width: bounds.width - 20, height: 14))
    }
}

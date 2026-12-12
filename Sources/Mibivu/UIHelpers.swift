import AppKit

@MainActor
enum MibivuTheme {
    static let accent = NSColor(srgbRed: 0.06, green: 0.40, blue: 0.35, alpha: 1)
    static let accentBright = NSColor(srgbRed: 0.20, green: 0.78, blue: 0.65, alpha: 1)
    static let canvasBackground = NSColor(srgbRed: 0.076, green: 0.106, blue: 0.137, alpha: 1)
    static let danger = NSColor(srgbRed: 0.78, green: 0.24, blue: 0.22, alpha: 1)
    static let warning = NSColor(srgbRed: 0.85, green: 0.56, blue: 0.16, alpha: 1)
}

@MainActor
final class ScrollDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class MetricCard: NSBox {
    let valueLabel = label("—", size: 24, weight: .semibold, monospaced: true)
    let detailLabel: NSTextField

    init(_ title: String, detail: String) {
        self.detailLabel = label(detail, size: 10, color: .tertiaryLabelColor)
        super.init(frame: .zero)
        applyPanelStyle(self)
        let titleLabel = label(title, size: 11, weight: .semibold, color: .secondaryLabelColor)
        valueLabel.lineBreakMode = .byTruncatingTail
        detailLabel.lineBreakMode = .byTruncatingTail
        let content = stack([titleLabel, valueLabel, detailLabel], spacing: 3)
        (contentView ?? self).pin(content, inset: 12)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class CapacityBarView: NSView {
    var ratio: Double = 0 {
        didSet { needsDisplay = true }
    }
    var fillColor: NSColor = MibivuTheme.accentBright {
        didSet { needsDisplay = true }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 8)
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.separatorColor.withAlphaComponent(0.35).setFill()
        track.fill()

        let clamped = min(1.0, max(0.0, ratio))
        guard clamped > 0 else { return }
        let width = max(bounds.height, bounds.width * clamped)
        let fillRect = NSRect(x: 0, y: 0, width: min(bounds.width, width), height: bounds.height)
        let bar = NSBezierPath(roundedRect: fillRect, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        fillColor.setFill()
        bar.fill()
    }
}

@MainActor
func applyPanelStyle(_ box: NSBox) {
    box.boxType = .custom
    box.borderWidth = 1
    box.borderColor = .separatorColor
    box.fillColor = .controlBackgroundColor
    box.cornerRadius = 10
    box.contentViewMargins = .zero
}

@MainActor
func panelBox(_ child: NSView, inset: CGFloat = 12) -> NSBox {
    let box = NSBox()
    applyPanelStyle(box)
    (box.contentView ?? box).pin(child, inset: inset)
    return box
}

@MainActor
func makeActionButton(_ title: String, symbol: String? = nil, primary: Bool = false, destructive: Bool = false, target: AnyObject, action: Selector) -> NSButton {
    let button = NSButton(title: title, target: target, action: action)
    button.bezelStyle = .rounded
    button.controlSize = .large
    button.setContentHuggingPriority(.required, for: .horizontal)
    if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
        button.image = img
        button.imagePosition = .imageLeading
    }
    if primary {
        button.bezelColor = MibivuTheme.accent
    } else if destructive {
        button.bezelColor = MibivuTheme.danger
    }
    return button
}

@MainActor
func makeInlineButton(_ title: String, symbol: String? = nil, target: AnyObject, action: Selector) -> NSButton {
    let button = NSButton(title: title, target: target, action: action)
    button.bezelStyle = .accessoryBarAction
    button.controlSize = .small
    button.setContentHuggingPriority(.required, for: .horizontal)
    if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
        button.image = img
        button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
    }
    return button
}

@MainActor
func makeScrollableTable(_ table: NSTableView, height: CGFloat? = nil, minHeight: CGFloat? = nil) -> NSScrollView {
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

@MainActor
func centeredCell(_ child: NSView, trailing: Bool = false, centerX: Bool = false) -> NSView {
    let container = NSView()
    container.addSubview(child)
    child.translatesAutoresizingMaskIntoConstraints = false
    var constraints: [NSLayoutConstraint] = [
        child.centerYAnchor.constraint(equalTo: container.centerYAnchor)
    ]
    if centerX {
        constraints.append(child.centerXAnchor.constraint(equalTo: container.centerXAnchor))
    } else if trailing {
        constraints.append(child.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor))
        constraints.append(child.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4))
    } else {
        constraints.append(child.leadingAnchor.constraint(equalTo: container.leadingAnchor))
        constraints.append(child.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor))
    }
    NSLayoutConstraint.activate(constraints)
    return container
}

@MainActor
func configureDataTable(
    _ table: NSTableView,
    delegate: NSTableViewDelegate,
    dataSource: NSTableViewDataSource,
    columns: [(id: String, title: String, width: CGFloat, flex: Bool)],
    rowHeight: CGFloat = 30
) {
    table.delegate = delegate
    table.dataSource = dataSource
    table.rowHeight = rowHeight
    table.usesAlternatingRowBackgroundColors = true
    table.style = .inset
    table.allowsColumnReordering = false
    table.allowsColumnSelection = false
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    for col in columns {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(col.id))
        column.title = col.title
        column.width = col.width
        column.minWidth = col.flex ? 110 : min(col.width, 60)
        column.resizingMask = col.flex ? [.autoresizingMask, .userResizingMask] : [.userResizingMask]
        table.addTableColumn(column)
    }
}

@MainActor
func makeBadge(_ text: String, color: NSColor) -> NSView {
    let container = NSBox()
    container.boxType = .custom
    container.borderWidth = 0
    container.fillColor = color.withAlphaComponent(0.16)
    container.cornerRadius = 5
    container.contentViewMargins = .zero
    let field = label(text, size: 10, weight: .medium, color: color)
    field.setContentHuggingPriority(.required, for: .horizontal)
    (container.contentView ?? container).pin(field, inset: 4)
    return container
}

@MainActor
final class SidebarNavButton: NSView {
    private let onClick: () -> Void
    private let iconView = NSImageView()
    private let titleLabel: NSTextField
    private var tracking: NSTrackingArea?
    private var isHovered = false { didSet { needsDisplay = true } }
    var isSelected = false {
        didSet {
            updateAppearance()
            needsDisplay = true
        }
    }

    init(title: String, symbol: String, onClick: @escaping () -> Void) {
        self.onClick = onClick
        self.titleLabel = label(title, size: 13, weight: .medium)
        super.init(frame: .zero)

        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        iconView.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        iconView.widthAnchor.constraint(equalToConstant: 18).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 18).isActive = true

        let row = horizontal([iconView, titleLabel, spacer()], spacing: 8)
        pin(row, inset: 7)
        heightAnchor.constraint(equalToConstant: 32).isActive = true
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func updateAppearance() {
        if isSelected {
            iconView.contentTintColor = MibivuTheme.accentBright
            titleLabel.textColor = .labelColor
            titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        } else {
            iconView.contentTintColor = .secondaryLabelColor
            titleLabel.textColor = .secondaryLabelColor
            titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            onClick()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isSelected {
            NSColor.systemTeal.withAlphaComponent(0.20).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        } else if isHovered {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
    }
}

@MainActor
func revealInFinder(_ path: String) {
    let url = URL(fileURLWithPath: path)
    NSWorkspace.shared.activateFileViewerSelecting([url])
}

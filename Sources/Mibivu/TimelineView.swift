import AppKit
import RecorderCore

final class TimelineView: NSView {
    enum Metric: Int { case footprint, resident }

    weak var recorder: RecorderController?
    var metric = Metric.footprint { didSet { needsDisplay = true } }
    private(set) var hoveredFrame: Frame?
    private var tracking: NSTrackingArea?

    static let totalColor = NSColor(srgbRed: 0.38, green: 0.97, blue: 0.79, alpha: 1)
    static let mainColor = NSColor(srgbRed: 0.53, green: 0.67, blue: 1, alpha: 1)
    static let webColor = NSColor(srgbRed: 1, green: 0.70, blue: 0.48, alpha: 1)

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let plot = plotRect
        guard plot.contains(local), let frames = recorder?.recording?.frames, !frames.isEmpty else {
            clearHover()
            return
        }
        let position = (local.x - plot.minX) / plot.width * duration
        var lo = 0
        var hi = frames.count - 1
        while lo < hi {
            let midpoint = (lo + hi) / 2
            if frames[midpoint].seconds < position { lo = midpoint + 1 } else { hi = midpoint }
        }
        if lo > 0, abs(frames[lo - 1].seconds - position) < abs(frames[lo].seconds - position) { lo -= 1 }
        hoveredFrame = frames[lo]
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) { clearHover() }

    func clearHover() {
        if hoveredFrame != nil {
            hoveredFrame = nil
            needsDisplay = true
        }
    }

    private var plotRect: CGRect { CGRect(x: 64, y: 20, width: bounds.width - 92, height: bounds.height - 54) }
    private var duration: Double { max(10, recorder?.recording?.endSeconds ?? recorder?.latest?.seconds ?? 0) }

    override func draw(_ dirtyRect: NSRect) {
        let background = NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11)
        NSColor(srgbRed: 0.076, green: 0.106, blue: 0.137, alpha: 1).setFill()
        background.fill()

        let plot = plotRect
        guard plot.width > 30, plot.height > 30 else { return }
        let frames = recorder?.recording?.frames ?? []
        let maxReading = metric == .footprint ? recorder?.recording?.graphPeakFootprint : recorder?.recording?.graphPeakRSS
        let peak = Double(maxReading ?? 0) / 1_048_576
        let top = max(64, ceil(peak / 64) * 64)
        let span = duration
        let axis = NSColor(srgbRed: 0.57, green: 0.64, blue: 0.70, alpha: 1)
        let grid = NSColor(srgbRed: 0.19, green: 0.24, blue: 0.29, alpha: 1)

        for tick in 0...4 {
            let percent = Double(tick) / 4
            let y = plot.maxY - percent * plot.height
            line(from: .init(x: plot.minX, y: y), to: .init(x: plot.maxX, y: y), color: grid)
            text("\(Int(top * percent))", x: 12, y: y - 7, color: axis, size: 11)
            let x = plot.minX + percent * plot.width
            line(from: .init(x: x, y: plot.minY), to: .init(x: x, y: plot.maxY), color: grid)
            text(Format.time(span * percent), x: x - 15, y: plot.maxY + 8, color: axis, size: 11)
        }
        text("MiB", x: 12, y: 4, color: axis, size: 9)

        if frames.isEmpty {
            let message = recorder?.active == true ? "等待第一个读数" : "开始录制后显示内存曲线"
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: axis]
            let label = NSAttributedString(string: message, attributes: attributes)
            label.draw(at: .init(x: plot.midX - label.size().width / 2, y: plot.midY - 8))
            return
        }

        let series: [(KeyPath<Frame, UInt64?>, NSColor)] = metric == .footprint
            ? [(\.webFootprintBytes, Self.webColor), (\.mainFootprintBytes, Self.mainColor), (\.footprintBytes, Self.totalColor)]
            : [(\.webRSSBytes, Self.webColor), (\.mainRSSBytes, Self.mainColor), (\.rssBytes, Self.totalColor)]
        let x = { (seconds: Double) in plot.minX + min(1, max(0, seconds / span)) * plot.width }
        let y = { (bytes: UInt64) in plot.maxY - min(1, Double(bytes) / (top * 1_048_576)) * plot.height }

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: plot.insetBy(dx: -2, dy: -2)).addClip()
        for event in recorder?.recording?.events ?? [] where event.kind == .stage {
            let position = x(event.seconds)
            line(from: .init(x: position, y: plot.minY), to: .init(x: position, y: plot.maxY),
                 color: Self.webColor.withAlphaComponent(0.65), dashed: true)
        }
        for (key, color) in series {
            let path = NSBezierPath()
            path.lineWidth = key == series.last?.0 ? 2.25 : 1.55
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            if key != series.last?.0 {
                let pattern: [CGFloat] = key == series.first?.0 ? [2, 3] : [5, 3]
                path.setLineDash(pattern, count: pattern.count, phase: 0)
            }
            var previous: Double?
            for frame in frames {
                guard let value = frame[keyPath: key] else { previous = nil; continue }
                let point = NSPoint(x: x(frame.seconds), y: y(value))
                if let previous, frame.seconds - previous <= 3.1 { path.line(to: point) }
                else { path.move(to: point) }
                previous = frame.seconds
            }
            color.setStroke()
            path.stroke()
            if let last = frames.last, let value = last[keyPath: key] {
                color.setFill()
                NSBezierPath(ovalIn: .init(x: x(last.seconds) - 2.5, y: y(value) - 2.5, width: 5, height: 5)).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        if let frame = hoveredFrame {
            let position = x(frame.seconds)
            line(from: .init(x: position, y: plot.minY), to: .init(x: position, y: plot.maxY),
                 color: axis, dashed: true)
            let total = metric == .footprint ? frame.footprintBytes : frame.rssBytes
            let label = "\(Format.time(frame.seconds))  ·  \(Format.memory(total))"
            let infoX = min(plot.maxX - 125, max(plot.minX, position + 7))
            let box = NSBezierPath(roundedRect: .init(x: infoX, y: plot.minY + 4, width: 125, height: 23), xRadius: 5, yRadius: 5)
            NSColor(srgbRed: 0.18, green: 0.23, blue: 0.29, alpha: 1).setFill()
            box.fill()
            text(label, x: infoX + 7, y: plot.minY + 9, color: .white, size: 10)
        }
    }

    private func text(_ text: String, x: CGFloat, y: CGFloat, color: NSColor, size: CGFloat) {
        (text as NSString).draw(at: .init(x: x, y: y), withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium), .foregroundColor: color
        ])
    }

    private func line(from: NSPoint, to: NSPoint, color: NSColor, dashed: Bool = false) {
        let path = NSBezierPath()
        path.lineWidth = 1
        if dashed { path.setLineDash([3, 4], count: 2, phase: 0) }
        path.move(to: from)
        path.line(to: to)
        color.setStroke()
        path.stroke()
    }
}

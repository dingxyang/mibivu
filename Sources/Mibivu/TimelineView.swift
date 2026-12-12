import AppKit
import RecorderCore

final class TimelineView: NSView {
    enum Metric: Int { case footprint, resident, cpu }

    weak var recorder: RecorderController?
    var metric = Metric.footprint {
        didSet {
            needsDisplay = true
            hoverOverlay.needsDisplay = true
        }
    }
    private var hoveredSeconds: Double? {
        didSet {
            if hoveredSeconds != oldValue {
                hoverOverlay.needsDisplay = true
            }
        }
    }
    private var tracking: NSTrackingArea?
    private let hoverOverlay = TimelineHoverOverlayView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hoverOverlay.timeline = self
        hoverOverlay.autoresizingMask = [.width, .height]
        hoverOverlay.frame = bounds
        addSubview(hoverOverlay)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var needsDisplay: Bool {
        didSet {
            if needsDisplay {
                hoverOverlay.needsDisplay = true
            }
        }
    }

    static let totalColor = NSColor(srgbRed: 0.38, green: 0.97, blue: 0.79, alpha: 1)
    static let mainColor = NSColor(srgbRed: 0.53, green: 0.67, blue: 1, alpha: 1)
    static let webColor = NSColor(srgbRed: 1, green: 0.70, blue: 0.48, alpha: 1)

    static let palette: [NSColor] = [
        NSColor(srgbRed: 0.38, green: 0.97, blue: 0.79, alpha: 1), // mint
        NSColor(srgbRed: 0.49, green: 0.70, blue: 1.00, alpha: 1), // sky
        NSColor(srgbRed: 1.00, green: 0.68, blue: 0.44, alpha: 1), // amber
        NSColor(srgbRed: 0.83, green: 0.56, blue: 1.00, alpha: 1), // violet
        NSColor(srgbRed: 1.00, green: 0.48, blue: 0.62, alpha: 1), // rose
        NSColor(srgbRed: 0.98, green: 0.87, blue: 0.42, alpha: 1), // gold
        NSColor(srgbRed: 0.38, green: 0.88, blue: 0.98, alpha: 1), // cyan
        NSColor(srgbRed: 0.69, green: 0.95, blue: 0.45, alpha: 1)  // lime
    ]

    static func seriesColor(at index: Int) -> NSColor {
        palette[index % palette.count]
    }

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
        guard plot.contains(local), recorder?.hasSamples == true else {
            clearHover()
            return
        }
        let position = (local.x - plot.minX) / plot.width * duration
        hoveredSeconds = max(0, min(duration, position))
    }

    override func mouseExited(with event: NSEvent) { clearHover() }

    func clearHover() {
        if hoveredSeconds != nil {
            hoveredSeconds = nil
        }
    }

    private var plotRect: CGRect { CGRect(x: 64, y: 20, width: bounds.width - 92, height: bounds.height - 54) }
    private var duration: Double {
        let maxEnd = recorder?.sessions.compactMap { $0.recording.endSeconds ?? $0.recording.frames.last?.seconds }.max() ?? 0
        return max(10, maxEnd)
    }

    override func draw(_ dirtyRect: NSRect) {
        let background = NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11)
        NSColor(srgbRed: 0.076, green: 0.106, blue: 0.137, alpha: 1).setFill()
        background.fill()

        let plot = plotRect
        guard plot.width > 30, plot.height > 30 else { return }
        let sessions = recorder?.sessions ?? []
        let hasAnyFrames = sessions.contains { !$0.recording.frames.isEmpty }
        let top = computeTopScale(for: sessions)
        let span = duration
        let axis = NSColor(srgbRed: 0.57, green: 0.64, blue: 0.70, alpha: 1)
        let grid = NSColor(srgbRed: 0.19, green: 0.24, blue: 0.29, alpha: 1)

        for tick in 0...4 {
            let percent = Double(tick) / 4
            let y = plot.maxY - percent * plot.height
            line(from: .init(x: plot.minX, y: y), to: .init(x: plot.maxX, y: y), color: grid)
            let tickLabel = metric == .cpu ? "\(Int(top * percent))%" : "\(Int(top * percent))"
            text(tickLabel, x: 10, y: y - 7, color: axis, size: 11)
            let x = plot.minX + percent * plot.width
            line(from: .init(x: x, y: plot.minY), to: .init(x: x, y: plot.maxY), color: grid)
            text(Format.time(span * percent), x: x - 15, y: plot.maxY + 8, color: axis, size: 11)
        }
        text(metric == .cpu ? "CPU" : "MiB", x: 10, y: 4, color: axis, size: 9)

        if !hasAnyFrames {
            let message: String
            if recorder?.active == true {
                message = "等待第一个读数"
            } else if recorder?.isCompareSelection == true {
                message = "点击「开始对比」后显示多应用性能曲线"
            } else {
                message = metric == .cpu ? "开始录制后显示 CPU 曲线" : "开始录制后显示内存曲线"
            }
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: axis]
            let label = NSAttributedString(string: message, attributes: attributes)
            label.draw(at: .init(x: plot.midX - label.size().width / 2, y: plot.midY - 8))
            return
        }

        let x: (Double) -> CGFloat = { seconds in plot.minX + CGFloat(min(1, max(0, seconds / span))) * plot.width }
        let yMemory: (UInt64) -> CGFloat = { bytes in plot.maxY - CGFloat(min(1, Double(bytes) / (top * 1_048_576))) * plot.height }
        let yCPU: (Double) -> CGFloat = { percent in plot.maxY - CGFloat(min(1, max(0, percent) / top)) * plot.height }

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: plot.insetBy(dx: -2, dy: -2)).addClip()

        // Draw stage markers (deduplicated by rounded tenth of a second)
        var drawnMarkers: Set<Int> = []
        for session in sessions {
            for event in session.recording.events where event.kind == .stage {
                let bucket = Int((event.seconds * 10).rounded())
                guard drawnMarkers.insert(bucket).inserted else { continue }
                let position = x(event.seconds)
                line(from: .init(x: position, y: plot.minY), to: .init(x: position, y: plot.maxY),
                     color: Self.webColor.withAlphaComponent(0.65), dashed: true)
            }
        }

        if sessions.count > 1 {
            drawMultiApp(sessions: sessions, x: x, yMemory: yMemory, yCPU: yCPU)
        } else if let recording = sessions.first?.recording {
            drawSingleApp(recording: recording, x: x, yMemory: yMemory, yCPU: yCPU)
        }

        NSGraphicsContext.restoreGraphicsState()
    }

    fileprivate func drawHoverOverlay() {
        let plot = plotRect
        guard plot.width > 30, plot.height > 30, let hoveredSeconds else { return }
        let sessions = recorder?.sessions ?? []
        guard sessions.contains(where: { !$0.recording.frames.isEmpty }) else { return }
        let span = duration
        let axis = NSColor(srgbRed: 0.57, green: 0.64, blue: 0.70, alpha: 1)
        let x: (Double) -> CGFloat = { seconds in plot.minX + CGFloat(min(1, max(0, seconds / span))) * plot.width }
        if sessions.count > 1 {
            drawMultiHover(at: hoveredSeconds, sessions: sessions, plot: plot, x: x, axis: axis)
        } else if let frames = sessions.first?.recording.frames, let frame = nearestFrame(in: frames, to: hoveredSeconds) {
            drawSingleHover(frame: frame, plot: plot, x: x, axis: axis)
        }
    }

    private func computeTopScale(for sessions: [RecordingSession]) -> Double {
        switch metric {
        case .footprint:
            let peakBytes = sessions.compactMap { $0.recording.graphPeakFootprint }.max() ?? 0
            let peak = Double(peakBytes) / 1_048_576
            return max(64, ceil(peak / 64) * 64)
        case .resident:
            let peakBytes = sessions.compactMap { $0.recording.graphPeakRSS }.max() ?? 0
            let peak = Double(peakBytes) / 1_048_576
            return max(64, ceil(peak / 64) * 64)
        case .cpu:
            let peak = sessions.compactMap { $0.recording.peakCPU }.max() ?? 0
            return max(100, ceil(peak / 50) * 50)
        }
    }

    private func drawSingleApp(recording: Recording, x: (Double) -> CGFloat,
                               yMemory: (UInt64) -> CGFloat, yCPU: (Double) -> CGFloat) {
        let frames = recording.frames
        if metric == .cpu {
            strokeSeries(frames: frames, color: Self.totalColor, lineWidth: 2.25, dash: nil, x: x) { frame in
                frame.cpuPercent.map(yCPU)
            }
            return
        }
        let series: [(KeyPath<Frame, UInt64?>, NSColor, CGFloat, [CGFloat]?)] = metric == .footprint
            ? [(\.webFootprintBytes, Self.webColor, 1.55, [2, 3]),
               (\.mainFootprintBytes, Self.mainColor, 1.55, [5, 3]),
               (\.footprintBytes, Self.totalColor, 2.25, nil)]
            : [(\.webRSSBytes, Self.webColor, 1.55, [2, 3]),
               (\.mainRSSBytes, Self.mainColor, 1.55, [5, 3]),
               (\.rssBytes, Self.totalColor, 2.25, nil)]
        for (key, color, width, dash) in series {
            strokeSeries(frames: frames, color: color, lineWidth: width, dash: dash, x: x) { frame in
                frame[keyPath: key].map(yMemory)
            }
        }
    }

    private func drawMultiApp(sessions: [RecordingSession], x: (Double) -> CGFloat,
                              yMemory: (UInt64) -> CGFloat, yCPU: (Double) -> CGFloat) {
        let inspectedID = recorder?.inspectedSessionID
        // Draw non-inspected sessions first so the inspected curve renders on top
        let ordered = sessions.enumerated().sorted { lhs, rhs in
            let leftInspected = lhs.element.id == inspectedID
            let rightInspected = rhs.element.id == inspectedID
            if leftInspected != rightInspected { return !leftInspected }
            return lhs.offset < rhs.offset
        }
        for (index, session) in ordered {
            let color = Self.seriesColor(at: index)
            let isInspected = session.id == inspectedID
            let width: CGFloat = isInspected ? 2.6 : 1.75
            strokeSeries(frames: session.recording.frames, color: color, lineWidth: width, dash: nil, x: x) { frame in
                switch metric {
                case .footprint:
                    return (frame.footprintBytes ?? frame.mainFootprintBytes).map(yMemory)
                case .resident:
                    return (frame.rssBytes ?? frame.mainRSSBytes).map(yMemory)
                case .cpu:
                    return frame.cpuPercent.map(yCPU)
                }
            }
        }
    }

    private func strokeSeries(frames: [Frame], color: NSColor, lineWidth: CGFloat, dash: [CGFloat]?,
                              x: (Double) -> CGFloat, yValue: (Frame) -> CGFloat?) {
        let path = NSBezierPath()
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        if let dash {
            path.setLineDash(dash, count: dash.count, phase: 0)
        }

        let maxBuckets = max(200, Int(plotRect.width))
        let sampledFrames: [Frame]
        if frames.count > maxBuckets * 2 {
            sampledFrames = downsample(frames: frames, bucketCount: maxBuckets, yValue: yValue)
        } else {
            sampledFrames = frames
        }

        var previous: Double?
        var lastPoint: NSPoint?
        for frame in sampledFrames {
            guard let yPos = yValue(frame) else { previous = nil; continue }
            let point = NSPoint(x: x(frame.seconds), y: yPos)
            let gapLimit = frames.count > maxBuckets * 2 ? max(3.1, (duration / Double(maxBuckets)) * 3.0) : 3.1
            if let previous, frame.seconds - previous <= gapLimit { path.line(to: point) }
            else { path.move(to: point) }
            previous = frame.seconds
            lastPoint = point
        }
        color.setStroke()
        path.stroke()
        if let lastPoint {
            color.setFill()
            NSBezierPath(ovalIn: .init(x: lastPoint.x - 2.5, y: lastPoint.y - 2.5, width: 5, height: 5)).fill()
        }
    }

    /// Preserves first, min, max, and last samples within each horizontal pixel bucket so peaks/spikes never disappear.
    private func downsample(frames: [Frame], bucketCount: Int, yValue: (Frame) -> CGFloat?) -> [Frame] {
        guard frames.count > bucketCount * 2, bucketCount > 0 else { return frames }
        let span = max(0.001, duration)
        var result: [Frame] = []
        result.reserveCapacity(bucketCount * 4)

        var idx = 0
        while idx < frames.count {
            let bucket = Int((frames[idx].seconds / span) * Double(bucketCount))
            var end = idx + 1
            while end < frames.count && Int((frames[end].seconds / span) * Double(bucketCount)) == bucket {
                end += 1
            }

            if end - idx <= 4 {
                for i in idx..<end { result.append(frames[i]) }
            } else {
                var minIdx: Int?
                var maxIdx: Int?
                var minY = CGFloat.infinity
                var maxY = -CGFloat.infinity
                for i in idx..<end {
                    if let y = yValue(frames[i]) {
                        if y < minY { minY = y; minIdx = i }
                        if y > maxY { maxY = y; maxIdx = i }
                    }
                }
                var chosen: [Int] = [idx, end - 1]
                if let minIdx, !chosen.contains(minIdx) { chosen.append(minIdx) }
                if let maxIdx, !chosen.contains(maxIdx) { chosen.append(maxIdx) }
                chosen.sort()
                for i in chosen { result.append(frames[i]) }
            }
            idx = end
        }
        return result
    }

    private func drawSingleHover(frame: Frame, plot: CGRect, x: (Double) -> CGFloat, axis: NSColor) {
        let position = x(frame.seconds)
        line(from: .init(x: position, y: plot.minY), to: .init(x: position, y: plot.maxY), color: axis, dashed: true)
        let valueText: String
        switch metric {
        case .footprint: valueText = Format.memory(frame.footprintBytes ?? frame.mainFootprintBytes)
        case .resident: valueText = Format.memory(frame.rssBytes ?? frame.mainRSSBytes)
        case .cpu: valueText = Format.cpu(frame.cpuPercent)
        }
        let label = "\(Format.time(frame.seconds))  ·  \(valueText)"
        let width: CGFloat = 132
        let infoX = min(plot.maxX - width, max(plot.minX, position + 7))
        let box = NSBezierPath(roundedRect: .init(x: infoX, y: plot.minY + 4, width: width, height: 23), xRadius: 5, yRadius: 5)
        NSColor(srgbRed: 0.18, green: 0.23, blue: 0.29, alpha: 0.96).setFill()
        box.fill()
        text(label, x: infoX + 7, y: plot.minY + 9, color: .white, size: 10)
    }

    private func drawMultiHover(at seconds: Double, sessions: [RecordingSession], plot: CGRect,
                                x: (Double) -> CGFloat, axis: NSColor) {
        let position = x(seconds)
        line(from: .init(x: position, y: plot.minY), to: .init(x: position, y: plot.maxY), color: axis, dashed: true)

        var rows: [(NSColor, String, String)] = []
        for (index, session) in sessions.enumerated() {
            let frame = nearestFrame(in: session.recording.frames, to: seconds, maxDistance: 2.5)
            let valueText: String
            switch metric {
            case .footprint: valueText = Format.memory(frame?.footprintBytes ?? frame?.mainFootprintBytes)
            case .resident: valueText = Format.memory(frame?.rssBytes ?? frame?.mainRSSBytes)
            case .cpu: valueText = Format.cpu(frame?.cpuPercent)
            }
            let name = session.recording.target.name
            let shortName = name.count > 12 ? String(name.prefix(11)) + "…" : name
            rows.append((Self.seriesColor(at: index), shortName, valueText))
        }

        let boxWidth: CGFloat = 186
        let rowHeight: CGFloat = 16
        let boxHeight: CGFloat = 24 + CGFloat(rows.count) * rowHeight + 4
        let preferredX = position + 10
        let infoX = preferredX + boxWidth <= plot.maxX ? preferredX : max(plot.minX, position - boxWidth - 10)
        let infoY = plot.minY + 4
        let box = NSBezierPath(roundedRect: .init(x: infoX, y: infoY, width: boxWidth, height: boxHeight), xRadius: 6, yRadius: 6)
        NSColor(srgbRed: 0.13, green: 0.17, blue: 0.22, alpha: 0.95).setFill()
        box.fill()
        NSColor(srgbRed: 0.28, green: 0.34, blue: 0.41, alpha: 1).setStroke()
        box.lineWidth = 1
        box.stroke()

        text(Format.time(seconds), x: infoX + 8, y: infoY + 6, color: axis, size: 10)
        for (idx, row) in rows.enumerated() {
            let yPos = infoY + 23 + CGFloat(idx) * rowHeight
            row.0.setFill()
            NSBezierPath(ovalIn: .init(x: infoX + 8, y: yPos + 3, width: 6, height: 6)).fill()
            text(row.1, x: infoX + 18, y: yPos, color: .white, size: 10)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                .foregroundColor: row.0
            ]
            let attrStr = NSAttributedString(string: row.2, attributes: attrs)
            attrStr.draw(at: .init(x: infoX + boxWidth - attrStr.size().width - 8, y: yPos))
        }
    }

    private func nearestFrame(in frames: [Frame], to seconds: Double, maxDistance: Double = .infinity) -> Frame? {
        guard !frames.isEmpty else { return nil }
        var lo = 0
        var hi = frames.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid].seconds < seconds { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(frames[lo - 1].seconds - seconds) < abs(frames[lo].seconds - seconds) { lo -= 1 }
        let candidate = frames[lo]
        return abs(candidate.seconds - seconds) <= maxDistance ? candidate : nil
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

private final class TimelineHoverOverlayView: NSView {
    weak var timeline: TimelineView?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        timeline?.drawHoverOverlay()
    }
}

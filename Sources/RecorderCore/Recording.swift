import Foundation

public struct AppTarget: Codable, Sendable {
    public let name: String
    public let bundleIdentifier: String?
    public let bundlePath: String
    public let process: TrackedProcess

    public init(name: String, bundleIdentifier: String?, bundlePath: String, process: TrackedProcess) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.bundlePath = bundlePath
        self.process = process
    }
}

public struct Frame: Codable, Sendable {
    public let seconds: Double
    public let processes: [ProcessSample]
    public let expectedProcessCount: Int
    public let complete: Bool
    public let unknownWebKitCount: Int?
    public let hasCoalitionEvidence: Bool
    public let footprintBytes: UInt64?
    public let rssBytes: UInt64?
    public let webFootprintBytes: UInt64?
    public let webRSSBytes: UInt64?
    public let mainFootprintBytes: UInt64?
    public let mainRSSBytes: UInt64?
    public let cpuPercent: Double?
    public let recorderFootprintBytes: UInt64?
    public let recorderCPUPercent: Double?

    init(seconds: Double, processes: [ProcessSample], expected: Int, complete: Bool,
         unknownWebKitCount: Int?, hasCoalitionEvidence: Bool, cpuPercent: Double?,
         recorder: ProcessSample?, recorderCPUPercent: Double?) {
        self.seconds = seconds
        self.processes = processes
        self.expectedProcessCount = expected
        self.complete = complete && processes.count == expected
        self.unknownWebKitCount = unknownWebKitCount
        self.hasCoalitionEvidence = hasCoalitionEvidence
        self.cpuPercent = cpuPercent
        self.recorderFootprintBytes = recorder?.footprintBytes
        self.recorderCPUPercent = recorderCPUPercent
        let main = processes.first { $0.process.role == .main }
        mainFootprintBytes = main?.footprintBytes
        mainRSSBytes = main?.rssBytes
        let web = processes.filter { $0.process.role.isWebKit }
        webFootprintBytes = self.complete ? Self.sum(web, \.footprintBytes) : nil
        webRSSBytes = self.complete ? Self.sum(web, \.rssBytes) : nil
        footprintBytes = self.complete ? Self.sum(processes, \.footprintBytes) : nil
        rssBytes = self.complete ? Self.sum(processes, \.rssBytes) : nil
    }

    public var processKeys: [ProcessKey] { processes.map(\.process.key).sorted { $0.pid < $1.pid } }

    private static func sum(_ processes: [ProcessSample], _ value: KeyPath<ProcessSample, UInt64?>) -> UInt64? {
        guard !processes.isEmpty else { return nil }
        var total: UInt64 = 0
        for process in processes {
            guard let bytes = process[keyPath: value] else { return nil }
            let (next, overflow) = total.addingReportingOverflow(bytes)
            guard !overflow else { return nil }
            total = next
        }
        return total
    }
}

public struct RecordingEvent: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case started, openedApp, stage, processAdded, processRemoved, stopped, exited, limitReached
    }
    public let seconds: Double
    public let kind: Kind
    public let label: String
    public let pid: Int32?

    public init(seconds: Double, kind: Kind, label: String, pid: Int32? = nil) {
        self.seconds = seconds
        self.kind = kind
        self.label = label
        self.pid = pid
    }
}

public struct Recording: Codable, Sendable {
    public static let currentSchemaVersion = 1
    public let schemaVersion: Int
    public let target: AppTarget
    public let startedAt: Date
    public var frames: [Frame] = []
    public var events: [RecordingEvent] = []
    public var endSeconds: Double?
    public private(set) var peakFootprint: UInt64?
    public private(set) var peakRSS: UInt64?
    public private(set) var peakCPU: Double?
    public private(set) var graphPeakFootprint: UInt64?
    public private(set) var graphPeakRSS: UInt64?

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, target, startedAt, frames, events, endSeconds, peakFootprint, peakRSS, peakCPU
        case graphPeakFootprint, graphPeakRSS
    }

    public init(target: AppTarget, startedAt: Date) {
        schemaVersion = Self.currentSchemaVersion
        self.target = target
        self.startedAt = startedAt
    }

    public mutating func append(_ frame: Frame) {
        frames.append(frame)
        if let value = frame.footprintBytes { peakFootprint = max(value, peakFootprint ?? 0) }
        if let value = frame.rssBytes { peakRSS = max(value, peakRSS ?? 0) }
        if let value = frame.cpuPercent { peakCPU = max(value, peakCPU ?? 0) }
        if let value = frame.footprintBytes ?? frame.mainFootprintBytes {
            graphPeakFootprint = max(value, graphPeakFootprint ?? 0)
        }
        if let value = frame.rssBytes ?? frame.mainRSSBytes {
            graphPeakRSS = max(value, graphPeakRSS ?? 0)
        }
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public func csv() -> Data {
        var output = "seconds,kind,label,pid,footprint_bytes,rss_bytes,cpu_percent,main_footprint_bytes,webkit_footprint_bytes,recorder_footprint_bytes,recorder_cpu_percent,unresolved_webkit,complete\n"
        var eventIndex = 0
        for frame in frames {
            while eventIndex < events.count, events[eventIndex].seconds <= frame.seconds {
                output += csvEvent(events[eventIndex])
                eventIndex += 1
            }
            output += [decimal(frame.seconds), "sample", "", "", string(frame.footprintBytes),
                       string(frame.rssBytes), frame.cpuPercent.map(decimal) ?? "", string(frame.mainFootprintBytes),
                       string(frame.webFootprintBytes), string(frame.recorderFootprintBytes),
                       frame.recorderCPUPercent.map(decimal) ?? "", string(frame.unknownWebKitCount),
                       String(frame.complete)].joined(separator: ",") + "\n"
        }
        for event in events.dropFirst(eventIndex) { output += csvEvent(event) }
        return Data(output.utf8)
    }

    private func csvEvent(_ event: RecordingEvent) -> String {
        var label = event.label
        if let first = label.first, "=+-@\t\r\n".contains(first) { label = "'" + label }
        let quoted = "\"" + label.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        return [decimal(event.seconds), event.kind.rawValue, quoted, string(event.pid),
                "", "", "", "", "", "", "", "", ""].joined(separator: ",") + "\n"
    }

    private func decimal(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private func string<T>(_ value: T?) -> String where T: LosslessStringConvertible {
        guard let value else { return "" }
        return String(value)
    }

    public static func comparisonCSV(_ recordings: [Recording]) -> Data {
        var output = "seconds,app,pid,footprint_bytes,rss_bytes,cpu_percent,main_footprint_bytes,webkit_footprint_bytes,process_count,complete\n"
        struct Row {
            let seconds: Double
            let order: Int
            let line: String
        }
        var rows: [Row] = []
        for (index, recording) in recordings.enumerated() {
            var name = recording.target.name
            if let first = name.first, "=+-@\t\r\n".contains(first) { name = "'" + name }
            let quotedApp = "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            let pidString = String(recording.target.process.key.pid)
            for frame in recording.frames {
                let sec = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), frame.seconds)
                let cpu = frame.cpuPercent.map { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? ""
                let fp = frame.footprintBytes.map(String.init) ?? ""
                let rss = frame.rssBytes.map(String.init) ?? ""
                let mainFP = frame.mainFootprintBytes.map(String.init) ?? ""
                let webFP = frame.webFootprintBytes.map(String.init) ?? ""
                let columns: [String] = [
                    sec, quotedApp, pidString, fp, rss, cpu, mainFP, webFP,
                    String(frame.processes.count), String(frame.complete)
                ]
                let line = columns.joined(separator: ",") + "\n"
                rows.append(Row(seconds: frame.seconds, order: index, line: line))
            }
        }
        rows.sort { $0.seconds == $1.seconds ? $0.order < $1.order : $0.seconds < $1.seconds }
        for row in rows { output += row.line }
        return Data(output.utf8)
    }
}

import Foundation

public struct HistoryEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let appName: String
    public let startedAt: Date
    public let duration: TimeInterval
    public let peakFootprint: UInt64?
    public let storedBytes: UInt64
}

public struct HistorySnapshot: Sendable {
    public let entries: [HistoryEntry]
    public let unreadable: Set<UUID>

    public var identifiers: Set<UUID> { Set(entries.map(\.id)).union(unreadable) }
}

public struct HistoryRemoval: Sendable {
    public let removed: Set<UUID>
    public let failed: Set<UUID>
}

public actor RecordingHistory {
    public static let defaultDirectory = URL.applicationSupportDirectory
        .appendingPathComponent("Mibivu", isDirectory: true)
        .appendingPathComponent("Recordings", isDirectory: true)

    private let directory: URL
    private let files = FileManager.default
    private let fileKeys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey]

    public init(directory: URL = defaultDirectory) {
        self.directory = directory
    }

    public func save(_ recording: Recording, id: UUID) throws {
        guard let duration = recording.endSeconds, duration.isFinite, duration >= 0, !recording.frames.isEmpty else {
            throw HistoryError.unfinished
        }
        if try !rootExists() { try files.createDirectory(at: directory, withIntermediateDirectories: true) }
        let data = try recording.json()
        let entry = HistoryEntry(id: id, appName: recording.target.name, startedAt: recording.startedAt,
                                 duration: duration, peakFootprint: recording.peakFootprint,
                                 storedBytes: UInt64(data.count))
        let pending = directory.appendingPathComponent(".\(UUID()).pending", isDirectory: true)
        try files.createDirectory(at: pending, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: pending) }
        try data.write(to: payload(in: pending))
        try JSONEncoder().encode(entry).write(to: summary(in: pending))
        try files.moveItem(at: pending, to: location(id))
    }

    public func list() throws -> HistorySnapshot {
        guard try rootExists() else { return .init(entries: [], unreadable: []) }
        let folders = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(fileKeys),
                                                     options: [.skipsHiddenFiles])
        var entries: [HistoryEntry] = []
        var unreadable: Set<UUID> = []
        for folder in folders where folder.pathExtension == "recording" {
            guard let id = UUID(uuidString: folder.deletingPathExtension().lastPathComponent),
                  folder.lastPathComponent == location(id).lastPathComponent,
                  (try? requireDirectory(at: folder)) != nil else { continue }
            do {
                entries.append(try readEntry(id, at: folder))
            } catch {
                unreadable.insert(id)
            }
        }
        entries.sort {
            $0.startedAt == $1.startedAt ? $0.id.uuidString < $1.id.uuidString : $0.startedAt > $1.startedAt
        }
        return .init(entries: entries, unreadable: unreadable)
    }

    public func load(_ id: UUID) throws -> Recording {
        guard try rootExists() else { throw HistoryError.unavailable }
        let folder = location(id)
        try requireDirectory(at: folder)
        let entry = try readEntry(id, at: folder)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let recording = try decoder.decode(Recording.self, from: Data(contentsOf: payload(in: folder), options: .mappedIfSafe))
        guard recording.schemaVersion == Recording.currentSchemaVersion, !recording.frames.isEmpty,
              recording.target.name == entry.appName, recording.endSeconds == entry.duration,
              entry.duration < Double(Int.max),
              validTimeline(recording.frames.map(\.seconds), end: entry.duration),
              validTimeline(recording.events.map(\.seconds), end: entry.duration) else { throw HistoryError.unavailable }
        return recording
    }

    public func remove(_ ids: Set<UUID>) throws -> HistoryRemoval {
        guard try rootExists() else { return .init(removed: [], failed: ids) }
        var removed: Set<UUID> = []
        var failed: Set<UUID> = []
        for id in ids {
            let folder = location(id)
            do {
                try requireDirectory(at: folder)
                try files.removeItem(at: folder)
                removed.insert(id)
            } catch {
                failed.insert(id)
            }
        }
        return .init(removed: removed, failed: failed)
    }

    private func validTimeline(_ samples: [Double], end: Double) -> Bool {
        var previous = 0.0
        for time in samples {
            guard time.isFinite, time >= previous, time <= end else { return false }
            previous = time
        }
        return true
    }

    private func readEntry(_ id: UUID, at folder: URL) throws -> HistoryEntry {
        let metadata = summary(in: folder)
        guard try regularSize(of: metadata) <= 64 * 1_024 else { throw HistoryError.unavailable }
        let entry = try JSONDecoder().decode(HistoryEntry.self, from: Data(contentsOf: metadata))
        guard entry.id == id, entry.duration.isFinite, entry.duration >= 0, entry.storedBytes > 0,
              try regularSize(of: payload(in: folder)) == entry.storedBytes else { throw HistoryError.unavailable }
        return entry
    }

    private func rootExists() throws -> Bool {
        do {
            try requireDirectory(at: directory)
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return false
        }
    }

    private func requireDirectory(at url: URL) throws {
        let values = try url.resourceValues(forKeys: fileKeys)
        guard values.isDirectory == true, values.isSymbolicLink == false else { throw HistoryError.unavailable }
    }

    private func regularSize(of url: URL) throws -> UInt64 {
        let values = try url.resourceValues(forKeys: fileKeys)
        guard values.isRegularFile == true, values.isSymbolicLink == false, let size = values.fileSize, size >= 0 else {
            throw HistoryError.unavailable
        }
        return UInt64(size)
    }

    private func location(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id).recording", isDirectory: true)
    }

    private func summary(in folder: URL) -> URL { folder.appendingPathComponent("summary.json") }
    private func payload(in folder: URL) -> URL { folder.appendingPathComponent("recording.json") }
}

private enum HistoryError: LocalizedError {
    case unfinished, unavailable

    var errorDescription: String? {
        switch self {
        case .unfinished: "录制尚未结束或没有读数。"
        case .unavailable: "录制文件缺失、损坏或格式不受支持。"
        }
    }
}

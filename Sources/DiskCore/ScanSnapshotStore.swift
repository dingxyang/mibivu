import CryptoKit
import Foundation

public struct CachedSnapshot<Payload: Codable & Sendable>: Codable, Sendable {
    public let schemaVersion: Int
    public let updatedAt: Date
    public let payload: Payload

    public init(schemaVersion: Int, updatedAt: Date, payload: Payload) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.payload = payload
    }
}

public struct ScanSnapshotStore: Sendable {
    public static let defaultDirectory = URL.applicationSupportDirectory
        .appendingPathComponent("Mibivu", isDirectory: true)
        .appendingPathComponent("Snapshots", isDirectory: true)

    public static let shared = ScanSnapshotStore()
    public static let maxSnapshotBytes: UInt64 = 32 * 1_048_576

    private static let writeQueue = DispatchQueue(label: "com.mibivu.scan-snapshot-store", qos: .utility)

    public let directory: URL

    public init(directory: URL = defaultDirectory) {
        self.directory = directory
    }

    public static func spaceLensKey(for path: String) -> String {
        let canonical = SpaceNode.canonicalPath(path)
        let digest = SHA256.hash(data: Data(canonical.utf8))
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "space-lens-\(hex)"
    }

    public func load<T: Codable & Sendable>(
        _ type: T.Type,
        key: String,
        schemaVersion: Int = 1
    ) -> CachedSnapshot<T>? {
        guard let url = fileURL(for: key) else { return nil }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys),
              values.isRegularFile == true,
              values.isSymbolicLink == false,
              let size = values.fileSize,
              size > 0,
              UInt64(size) <= Self.maxSnapshotBytes else {
            return nil
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(CachedSnapshot<T>.self, from: data),
              snapshot.schemaVersion == schemaVersion else {
            return nil
        }
        return snapshot
    }

    public func save<T: Codable & Sendable>(
        _ payload: T,
        key: String,
        updatedAt: Date = Date(),
        schemaVersion: Int = 1
    ) throws {
        guard let url = fileURL(for: key) else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let snapshot = CachedSnapshot(schemaVersion: schemaVersion, updatedAt: updatedAt, payload: payload)
        let data = try encoder.encode(snapshot)
        guard UInt64(data.count) <= Self.maxSnapshotBytes else { return }
        try data.write(to: url, options: .atomic)
    }

    public func saveInBackground<T: Codable & Sendable>(
        _ payload: T,
        key: String,
        updatedAt: Date = Date(),
        schemaVersion: Int = 1,
        prunePrefix: String? = nil,
        maxFilesForPrefix: Int = 8
    ) {
        let store = self
        Self.writeQueue.async {
            try? store.save(payload, key: key, updatedAt: updatedAt, schemaVersion: schemaVersion)
            if let prunePrefix {
                store.pruneSnapshots(withPrefix: prunePrefix, keepLatest: maxFilesForPrefix)
            }
        }
    }

    public func remove(key: String) {
        guard let url = fileURL(for: key) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    public func pruneSnapshots(withPrefix prefix: String, keepLatest: Int) {
        guard keepLatest >= 0 else { return }
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let matching = files.compactMap { url -> (URL, Date)? in
            let name = url.lastPathComponent
            guard name.hasPrefix(prefix), name.hasSuffix(".json") else { return nil }
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink == false else { return nil }
            return (url, values.contentModificationDate ?? .distantPast)
        }
        .sorted { $0.1 > $1.1 }

        guard matching.count > keepLatest else { return }
        for (url, _) in matching.dropFirst(keepLatest) {
            try? fm.removeItem(at: url)
        }
    }

    private func fileURL(for key: String) -> URL? {
        let sanitized = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitized.isEmpty,
              !sanitized.contains("/"),
              !sanitized.contains(".."),
              sanitized.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            return nil
        }
        return directory.appendingPathComponent("\(sanitized).json")
    }
}

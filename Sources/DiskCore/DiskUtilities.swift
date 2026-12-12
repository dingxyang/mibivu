import Foundation

public struct DiskVolumeInfo: Sendable, Equatable {
    public let volumeName: String
    public let volumePath: String
    public let totalBytes: UInt64
    public let availableBytes: UInt64

    public var usedBytes: UInt64 {
        totalBytes > availableBytes ? totalBytes - availableBytes : 0
    }

    public var usedRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    public init(volumeName: String, volumePath: String, totalBytes: UInt64, availableBytes: UInt64) {
        self.volumeName = volumeName
        self.volumePath = volumePath
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
    }

    public static func current(for url: URL = URL(fileURLWithPath: "/")) -> DiskVolumeInfo? {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0 else {
            return nil
        }
        let available: Int64
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            available = important
        } else {
            available = Int64(values.volumeAvailableCapacity ?? 0)
        }
        return DiskVolumeInfo(
            volumeName: values.volumeName ?? "Macintosh HD",
            volumePath: url.path,
            totalBytes: UInt64(max(0, total)),
            availableBytes: UInt64(max(0, available))
        )
    }
}

public enum FileSizeScanner {
    public struct Measurement: Sendable {
        public let bytes: UInt64
        public let itemCount: Int
        public let skippedCount: Int

        init(bytes: UInt64, itemCount: Int, skippedCount: Int = 0) {
            self.bytes = bytes
            self.itemCount = itemCount
            self.skippedCount = skippedCount
        }
    }

    private static let measureKeys: [URLResourceKey] = [
        .isRegularFileKey,
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .linkCountKey,
        .fileResourceIdentifierKey,
        .totalFileAllocatedSizeKey,
        .fileAllocatedSizeKey,
        .fileSizeKey
    ]
    private static let measureKeySet: Set<URLResourceKey> = Set(measureKeys)

    /// Computes allocated disk size (or logical file size fallback) for a file or directory.
    /// Does not follow symbolic links and deduplicates hard-linked files within the measured subtree.
    public static func measure(url: URL, checkCancellation: Bool = true) -> Measurement {
        let fm = FileManager.default
        guard let values = try? url.resourceValues(forKeys: measureKeySet) else {
            return Measurement(bytes: 0, itemCount: 0, skippedCount: 1)
        }
        if values.isSymbolicLink == true {
            return Measurement(bytes: 0, itemCount: 1)
        }
        if values.isDirectory != true {
            let size = allocatedSize(from: values)
            return Measurement(bytes: size, itemCount: 1)
        }

        var skipped = 0
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: measureKeys,
            options: [],
            errorHandler: { _, _ in skipped += 1; return true }
        ) else {
            return Measurement(bytes: 0, itemCount: 0, skippedCount: 1)
        }

        var totalBytes: UInt64 = 0
        var count = 0
        var seenHardlinks: Set<AnyHashable> = []
        while let next = enumerator.nextObject() as? URL {
            if checkCancellation && (count & 0xFF) == 0 && Task.isCancelled {
                break
            }
            guard let itemValues = try? next.resourceValues(forKeys: measureKeySet) else {
                skipped += 1
                continue
            }
            if itemValues.isSymbolicLink == true {
                if itemValues.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            if itemValues.isDirectory != true {
                count += 1
                if let links = itemValues.linkCount, links > 1,
                   let resourceID = itemValues.fileResourceIdentifier as? AnyHashable {
                    if !seenHardlinks.insert(resourceID).inserted {
                        continue
                    }
                }
                totalBytes &+= allocatedSize(from: itemValues)
            }
        }
        return Measurement(bytes: totalBytes, itemCount: skipped == 0 ? max(1, count) : count, skippedCount: skipped)
    }

    public static func allocatedSize(from values: URLResourceValues) -> UInt64 {
        if let allocated = values.totalFileAllocatedSize, allocated >= 0 {
            return UInt64(allocated)
        }
        if let allocated = values.fileAllocatedSize, allocated >= 0 {
            return UInt64(allocated)
        }
        if let size = values.fileSize, size >= 0 {
            return UInt64(size)
        }
        return 0
    }
}

public enum SafeTrashError: LocalizedError, Sendable {
    case protectedPath(String)
    case notFound(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .protectedPath(let path): "受保护的系统或根目录路径，不允许删除：\(path)"
        case .notFound(let path): "目标不存在：\(path)"
        case .failed(let message): message
        }
    }
}

public enum SafeTrash {
    private static let protectedPaths: Set<String> = [
        "/", "/System", "/usr", "/bin", "/sbin", "/etc", "/var", "/private",
        "/Library", "/Applications", "/Users", "/Volumes", "/Cores", "/dev"
    ]

    public static func isProtected(path: String, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if protectedPaths.contains(standardized) { return true }
        let home = homeDirectory.standardizedFileURL.path
        if standardized == home { return true }
        let homeProtected = [
            home + "/Library",
            home + "/Desktop",
            home + "/Documents",
            home + "/Downloads",
            home + "/Applications",
            home + "/.Trash"
        ]
        if homeProtected.contains(standardized) { return true }
        if standardized.hasPrefix("/System/") { return true }
        return false
    }

    /// Moves a file or directory to Trash, or removes it directly if `permanent` is true (e.g. inside ~/.Trash).
    public static func remove(
        path: String,
        permanent: Bool = false,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if isProtected(path: url.path, homeDirectory: homeDirectory) {
            throw SafeTrashError.protectedPath(url.path)
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw SafeTrashError.notFound(url.path)
        }
        do {
            if permanent {
                try fm.removeItem(at: url)
            } else {
                var resultingURL: NSURL?
                try fm.trashItem(at: url, resultingItemURL: &resultingURL)
            }
        } catch {
            throw SafeTrashError.failed(error.localizedDescription)
        }
    }
}

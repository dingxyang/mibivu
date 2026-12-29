import Foundation

public enum CleanupSafety: String, Sendable, Codable {
    case safe
    case caution

    public var label: String {
        switch self {
        case .safe: "安全清理"
        case .caution: "建议确认"
        }
    }
}

public enum CleanupCategory: String, CaseIterable, Sendable, Identifiable, Codable {
    case userCaches
    case appLogs
    case browserCaches
    case developerCaches
    case trash
    case largeDownloads

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .userCaches: "用户应用缓存"
        case .appLogs: "应用日志与崩溃报告"
        case .browserCaches: "浏览器缓存"
        case .developerCaches: "开发者与构建缓存"
        case .trash: "废纸篓"
        case .largeDownloads: "下载目录安装包与大文件"
        }
    }

    public var subtitle: String {
        switch self {
        case .userCaches: "~/Library/Caches 中的应用临时缓存，应用重启后可自动重建"
        case .appLogs: "应用运行日志与诊断崩溃报告，清理不影响应用功能"
        case .browserCaches: "主流浏览器本地网页缓存，不影响书签、历史与密码"
        case .developerCaches: "Xcode DerivedData、SwiftPM、Homebrew、npm 等构建缓存"
        case .trash: "已移入废纸篓的文件，默认不勾选（清理时将永久删除）"
        case .largeDownloads: "下载目录中的 .dmg/.pkg 安装包或大于 100 MB 的文件，默认不勾选"
        }
    }

    public var symbolName: String {
        switch self {
        case .userCaches: "internaldrive"
        case .appLogs: "doc.text"
        case .browserCaches: "globe"
        case .developerCaches: "hammer"
        case .trash: "trash"
        case .largeDownloads: "arrow.down.circle"
        }
    }

    public var safety: CleanupSafety {
        switch self {
        case .userCaches, .appLogs, .browserCaches: .safe
        case .developerCaches, .trash, .largeDownloads: .caution
        }
    }

    public var defaultSelected: Bool {
        switch self {
        case .userCaches, .appLogs, .browserCaches: true
        case .developerCaches, .trash, .largeDownloads: false
        }
    }
}

public struct CleanupItem: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let name: String
    public let path: String
    public let sizeBytes: UInt64
    public let itemCount: Int
    public let category: CleanupCategory
    public let modifiedDate: Date?
    public let permanentDelete: Bool
    public var isSelected: Bool

    public init(
        name: String,
        path: String,
        sizeBytes: UInt64,
        itemCount: Int,
        category: CleanupCategory,
        modifiedDate: Date?,
        permanentDelete: Bool = false,
        isSelected: Bool
    ) {
        self.id = path
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
        self.itemCount = itemCount
        self.category = category
        self.modifiedDate = modifiedDate
        self.permanentDelete = permanentDelete
        self.isSelected = isSelected
    }
}

public struct CleanupCategoryResult: Identifiable, Sendable, Equatable, Codable {
    public var id: CleanupCategory { category }
    public let category: CleanupCategory
    public var items: [CleanupItem]

    public var totalBytes: UInt64 {
        items.reduce(0) { $0 &+ $1.sizeBytes }
    }

    public var selectedBytes: UInt64 {
        items.reduce(0) { $0 &+ ($1.isSelected ? $1.sizeBytes : 0) }
    }

    public var selectedCount: Int {
        items.reduce(0) { $0 + ($1.isSelected ? 1 : 0) }
    }

    public init(category: CleanupCategory, items: [CleanupItem]) {
        self.category = category
        self.items = items
    }
}

public extension CleanupCategoryResult {
    /// Returns a copy with all item selections cleared (used when saving or restoring cached scan snapshots).
    func clearingSelections() -> CleanupCategoryResult {
        CleanupCategoryResult(
            category: category,
            items: items.map { item in
                var copy = item
                copy.isSelected = false
                return copy
            }
        )
    }
}

public extension Array where Element == CleanupCategoryResult {
    /// Returns a copy with every item's selection state cleared so cached snapshots never restore stale checkmarks.
    func clearingSelections() -> [CleanupCategoryResult] {
        map { $0.clearingSelections() }
    }
}

public struct CleanupFailure: Sendable, Equatable {
    public let item: CleanupItem
    public let reason: String

    public init(item: CleanupItem, reason: String) {
        self.item = item
        self.reason = reason
    }
}

public struct CleanupReport: Sendable, Equatable {
    /// Size of processed entries, not a measured change in available capacity.
    public let freedBytes: UInt64
    public let deletedBytes: UInt64
    public let deletedCount: Int
    public var movedCount: Int { removedCount - deletedCount }
    public var movedBytes: UInt64 { freedBytes - deletedBytes }
    public let removedCount: Int
    public let failures: [CleanupFailure]

    public init(freedBytes: UInt64, removedCount: Int, failures: [CleanupFailure], deletedBytes: UInt64 = 0, deletedCount: Int = 0) {
        self.deletedBytes = deletedBytes
        self.deletedCount = deletedCount
        self.freedBytes = freedBytes
        self.removedCount = removedCount
        self.failures = failures
    }
}

public struct DiskCleaner: Sendable {
    private static let browserCachePaths: [(String, String)] = [
        ("Google Chrome 缓存", "Library/Caches/Google/Chrome"),
        ("Google Chrome Canary 缓存", "Library/Caches/Google/Chrome Canary"),
        ("Microsoft Edge 缓存", "Library/Caches/Microsoft Edge"),
        ("Arc 浏览器缓存", "Library/Caches/company.thebrowser.Browser"),
        ("Brave 浏览器缓存", "Library/Caches/BraveSoftware/Brave-Browser"),
        ("Firefox 缓存", "Library/Caches/Firefox"),
        ("Safari 缓存", "Library/Caches/com.apple.Safari")
    ]

    private static let developerCachePaths: [(String, String)] = [
        ("Xcode DerivedData", "Library/Developer/Xcode/DerivedData"),
        ("Xcode Archives", "Library/Developer/Xcode/Archives"),
        ("Xcode iOS DeviceSupport", "Library/Developer/Xcode/iOS DeviceSupport"),
        ("CoreSimulator 缓存", "Library/Developer/CoreSimulator/Caches"),
        ("SwiftPM 缓存", "Library/Caches/org.swift.swiftpm"),
        ("Homebrew 缓存", "Library/Caches/Homebrew"),
        ("CocoaPods 缓存", "Library/Caches/CocoaPods"),
        ("pip 缓存", "Library/Caches/pip"),
        ("npm 缓存", ".npm/_cacache"),
        ("pnpm Store", "Library/pnpm/store"),
        ("Yarn 缓存", "Library/Caches/Yarn"),
        ("Gradle 缓存", ".gradle/caches")
    ]

    private static let installerExtensions: Set<String> = [
        "dmg", "pkg", "mpkg", "iso", "xip"
    ]

    /// Bundle/cache prefixes that are system-critical or TCC-protected and should be skipped from userCaches.
    private static let skippedUserCacheNames: Set<String> = [
        "CloudKit",
        "com.apple.HomeKit",
        "com.apple.Safari",
        "com.apple.ap.adprivacyd",
        "com.apple.bird",
        "com.apple.containermanagerd",
        "com.apple.icloud.fmfd",
        "com.apple.nsurlsessiond",
        "FamilyCircle",
        "Google",
        "Microsoft Edge",
        "BraveSoftware",
        "Firefox",
        "company.thebrowser.Browser",
        "org.swift.swiftpm",
        "Homebrew",
        "CocoaPods",
        "pip",
        "Yarn"
    ]

    public let largeDownloadThresholdBytes: UInt64

    public init(largeDownloadThresholdBytes: UInt64 = 100 * 1_048_576) {
        self.largeDownloadThresholdBytes = largeDownloadThresholdBytes
    }

    public func scan(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        progress: (@Sendable (CleanupCategory, String) -> Void)? = nil
    ) async -> [CleanupCategoryResult] {
        let allCategories = CleanupCategory.allCases
        let byCategory: [CleanupCategory: [CleanupItem]] = await withTaskGroup(of: (CleanupCategory, [CleanupItem])?.self) { group in
            for category in allCategories {
                group.addTask {
                    if Task.isCancelled { return nil }
                    progress?(category, "正在扫描 \(category.title)…")
                    let items = self.scanCategory(category, homeDirectory: homeDirectory)
                    return (category, items)
                }
            }
            var collected: [CleanupCategory: [CleanupItem]] = [:]
            for await entry in group {
                if let (category, items) = entry {
                    collected[category] = items
                }
            }
            return collected
        }

        return allCategories.map { category in
            CleanupCategoryResult(category: category, items: byCategory[category] ?? [])
        }
    }

    private func scanCategory(_ category: CleanupCategory, homeDirectory: URL) -> [CleanupItem] {
        switch category {
        case .userCaches:
            return scanDirectoryChildren(
                at: homeDirectory.appendingPathComponent("Library/Caches"),
                category: .userCaches,
                skipNames: Self.skippedUserCacheNames,
                permanentDelete: false
            )
        case .appLogs:
            return scanDirectoryChildren(
                at: homeDirectory.appendingPathComponent("Library/Logs"),
                category: .appLogs,
                skipNames: [],
                permanentDelete: false
            )
        case .browserCaches:
            return scanNamedPaths(Self.browserCachePaths, homeDirectory: homeDirectory, category: .browserCaches)
        case .developerCaches:
            return scanNamedPaths(Self.developerCachePaths, homeDirectory: homeDirectory, category: .developerCaches)
        case .trash:
            return scanDirectoryChildren(
                at: homeDirectory.appendingPathComponent(".Trash"),
                category: .trash,
                skipNames: [".DS_Store"],
                permanentDelete: true
            )
        case .largeDownloads:
            return scanLargeDownloads(at: homeDirectory.appendingPathComponent("Downloads"))
        }
    }

    private func scanDirectoryChildren(
        at dir: URL,
        category: CleanupCategory,
        skipNames: Set<String>,
        permanentDelete: Bool
    ) -> [CleanupItem] {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return []
        }

        var items: [CleanupItem] = []
        for child in children {
            if Task.isCancelled { break }
            let name = child.lastPathComponent
            if skipNames.contains(name) { continue }
            if name == ".DS_Store" || name == ".localized" { continue }
            let values = try? child.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }

            let measurement = FileSizeScanner.measure(url: child)
            guard measurement.bytes > 0 else { continue }
            items.append(CleanupItem(
                name: name,
                path: child.path,
                sizeBytes: measurement.bytes,
                itemCount: measurement.itemCount,
                category: category,
                modifiedDate: values?.contentModificationDate,
                permanentDelete: permanentDelete,
                isSelected: category.defaultSelected
            ))
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private func scanNamedPaths(
        _ entries: [(String, String)],
        homeDirectory: URL,
        category: CleanupCategory
    ) -> [CleanupItem] {
        let fm = FileManager.default
        var items: [CleanupItem] = []
        for (displayName, relativePath) in entries {
            if Task.isCancelled { break }
            let url = homeDirectory.appendingPathComponent(relativePath)
            guard fm.fileExists(atPath: url.path) else { continue }
            let measurement = FileSizeScanner.measure(url: url)
            guard measurement.bytes > 0 else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            items.append(CleanupItem(
                name: displayName,
                path: url.path,
                sizeBytes: measurement.bytes,
                itemCount: measurement.itemCount,
                category: category,
                modifiedDate: modified,
                permanentDelete: false,
                isSelected: category.defaultSelected
            ))
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private func scanLargeDownloads(at downloadsDir: URL) -> [CleanupItem] {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: downloadsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var items: [CleanupItem] = []
        for child in children {
            if Task.isCancelled { break }
            let values = try? child.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey, .isDirectoryKey])
            if values?.isSymbolicLink == true { continue }
            let ext = child.pathExtension.lowercased()
            let isInstaller = Self.installerExtensions.contains(ext)
            let measurement = FileSizeScanner.measure(url: child)
            guard isInstaller || measurement.bytes >= largeDownloadThresholdBytes else { continue }
            guard measurement.bytes > 0 else { continue }
            items.append(CleanupItem(
                name: child.lastPathComponent,
                path: child.path,
                sizeBytes: measurement.bytes,
                itemCount: measurement.itemCount,
                category: .largeDownloads,
                modifiedDate: values?.contentModificationDate,
                permanentDelete: false,
                isSelected: false
            ))
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    public func clean(
        items: [CleanupItem],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        progress: (@Sendable (Int, Int, CleanupItem) -> Void)? = nil
    ) async -> CleanupReport {
        var freedBytes: UInt64 = 0
        var removedCount = 0
        var deletedCount = 0
        var deletedBytes: UInt64 = 0
        var failures: [CleanupFailure] = []
        let total = items.count

        for (index, item) in items.enumerated() {
            if Task.isCancelled { break }
            progress?(index + 1, total, item)
            do {
                try SafeTrash.remove(
                    path: item.path,
                    permanent: item.permanentDelete,
                    homeDirectory: homeDirectory
                )
                freedBytes &+= item.sizeBytes
                removedCount += 1
                if item.permanentDelete {
                    deletedCount += 1
                    deletedBytes &+= item.sizeBytes
                }
            } catch {
                failures.append(CleanupFailure(item: item, reason: error.localizedDescription))
            }
        }
        return CleanupReport(freedBytes: freedBytes, removedCount: removedCount, failures: failures,
                             deletedBytes: deletedBytes, deletedCount: deletedCount)
    }
}

import Foundation

public enum AppRelatedFileKind: String, Sendable, CaseIterable, Codable {
    case bundle
    case appSupport
    case caches
    case preferences
    case containers
    case savedState
    case logs
    case webKit
    case httpStorages

    public var label: String {
        switch self {
        case .bundle: "应用本体"
        case .appSupport: "应用支持"
        case .caches: "缓存"
        case .preferences: "偏好设置"
        case .containers: "沙盒容器"
        case .savedState: "窗口状态"
        case .logs: "日志"
        case .webKit: "WebKit 数据"
        case .httpStorages: "网络存储"
        }
    }

    public var isCacheLike: Bool {
        switch self {
        case .caches, .savedState, .logs, .httpStorages: true
        case .bundle, .appSupport, .preferences, .containers, .webKit: false
        }
    }
}

public struct AppRelatedFile: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let kind: AppRelatedFileKind
    public let name: String
    public let path: String
    public let sizeBytes: UInt64
    public var isSelected: Bool

    public init(kind: AppRelatedFileKind, name: String, path: String, sizeBytes: UInt64, isSelected: Bool = true) {
        self.id = path
        self.kind = kind
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
        self.isSelected = isSelected
    }
}

public struct InstalledApp: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let name: String
    public let bundleIdentifier: String
    public let version: String
    public let bundlePath: String
    public let bundleSizeBytes: UInt64
    public var relatedFiles: [AppRelatedFile]
    public let modifiedDate: Date?
    public var isRunning: Bool
    public let isSystemApp: Bool

    public var relatedSizeBytes: UInt64 {
        relatedFiles.reduce(0) { $0 &+ $1.sizeBytes }
    }

    public var totalSizeBytes: UInt64 {
        bundleSizeBytes &+ relatedSizeBytes
    }

    public var cacheSizeBytes: UInt64 {
        relatedFiles.reduce(0) { $0 &+ ($1.kind.isCacheLike ? $1.sizeBytes : 0) }
    }

    public init(
        name: String,
        bundleIdentifier: String,
        version: String,
        bundlePath: String,
        bundleSizeBytes: UInt64,
        relatedFiles: [AppRelatedFile],
        modifiedDate: Date?,
        isRunning: Bool,
        isSystemApp: Bool
    ) {
        self.id = bundlePath
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.bundlePath = bundlePath
        self.bundleSizeBytes = bundleSizeBytes
        self.relatedFiles = relatedFiles
        self.modifiedDate = modifiedDate
        self.isRunning = isRunning
        self.isSystemApp = isSystemApp
    }
}

public struct AppActionReport: Sendable, Equatable {
    public let freedBytes: UInt64
    public let removedPaths: [String]
    public let failures: [(path: String, reason: String)]

    public static func == (lhs: AppActionReport, rhs: AppActionReport) -> Bool {
        lhs.freedBytes == rhs.freedBytes &&
        lhs.removedPaths == rhs.removedPaths &&
        lhs.failures.count == rhs.failures.count
    }

    public init(freedBytes: UInt64, removedPaths: [String], failures: [(path: String, reason: String)]) {
        self.freedBytes = freedBytes
        self.removedPaths = removedPaths
        self.failures = failures
    }
}

public struct AppManager: Sendable {
    public init() {}

    public static func defaultApplicationDirectories(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        [
            URL(fileURLWithPath: "/Applications"),
            homeDirectory.appendingPathComponent("Applications")
        ]
    }

    public func scanInstalledApps(
        applicationDirs: [URL]? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        runningBundleIDs: Set<String> = [],
        progress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async -> [InstalledApp] {
        let dirs = applicationDirs ?? Self.defaultApplicationDirectories(homeDirectory: homeDirectory)
        let bundleURLs = discoverAppBundles(in: dirs)
        let metadatas = bundleURLs.map { readAppMetadata(at: $0) }
        let allLowerBundleIDs = Set(metadatas.map { $0.bundleIdentifier.lowercased() }.filter { !$0.isEmpty })
        let libraryIndex = buildLibraryIndex(homeDirectory: homeDirectory)
        let sizeCache = LibrarySizeCache()
        let total = metadatas.count
        guard total > 0 else { return [] }

        let apps: [InstalledApp] = await withTaskGroup(of: InstalledApp?.self) { group in
            let maxConcurrent = 6
            var iterator = metadatas.makeIterator()
            var active = 0
            var completed = 0
            var collected: [InstalledApp] = []
            collected.reserveCapacity(total)

            while active < maxConcurrent, let meta = iterator.next() {
                active += 1
                group.addTask {
                    if Task.isCancelled { return nil }
                    return self.inspectAppBundle(
                        metadata: meta,
                        libraryIndex: libraryIndex,
                        allLowerBundleIDs: allLowerBundleIDs,
                        sizeCache: sizeCache,
                        runningBundleIDs: runningBundleIDs
                    )
                }
            }

            for await result in group {
                if let app = result {
                    completed += 1
                    progress?(completed, total, app.name)
                    collected.append(app)
                }
                if !Task.isCancelled, let next = iterator.next() {
                    group.addTask {
                        if Task.isCancelled { return nil }
                        return self.inspectAppBundle(
                            metadata: next,
                            libraryIndex: libraryIndex,
                            allLowerBundleIDs: allLowerBundleIDs,
                            sizeCache: sizeCache,
                            runningBundleIDs: runningBundleIDs
                        )
                    }
                }
            }
            return collected
        }

        return apps.sorted { $0.totalSizeBytes > $1.totalSizeBytes }
    }

    private func discoverAppBundles(in dirs: [URL]) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        var seen: Set<String> = []

        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for item in items {
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true { continue }
                if item.pathExtension.lowercased() == "app" {
                    let path = item.standardizedFileURL.path
                    if seen.insert(path).inserted {
                        found.append(item)
                    }
                } else if values?.isDirectory == true {
                    // Check one level deeper (e.g. /Applications/Setapp or vendor subfolders)
                    if let subItems = try? fm.contentsOfDirectory(
                        at: item,
                        includingPropertiesForKeys: [.isSymbolicLinkKey],
                        options: [.skipsHiddenFiles]
                    ) {
                        for sub in subItems where sub.pathExtension.lowercased() == "app" {
                            let subValues = try? sub.resourceValues(forKeys: [.isSymbolicLinkKey])
                            if subValues?.isSymbolicLink == true { continue }
                            let path = sub.standardizedFileURL.path
                            if seen.insert(path).inserted {
                                found.append(sub)
                            }
                        }
                    }
                }
            }
        }
        return found
    }

    private struct LibraryEntry: Sendable {
        let kind: AppRelatedFileKind
        let url: URL
        let lowerName: String
    }

    private struct AppMetadata: Sendable {
        let url: URL
        let name: String
        let fallbackName: String
        let bundleIdentifier: String
        let version: String
    }

    private final class LibrarySizeCache: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [String: UInt64] = [:]

        func size(for url: URL, path: String) -> UInt64 {
            lock.lock()
            if let existing = cache[path] {
                lock.unlock()
                return existing
            }
            lock.unlock()

            let measured = FileSizeScanner.measure(url: url).bytes
            lock.lock()
            cache[path] = measured
            lock.unlock()
            return measured
        }
    }

    private func buildLibraryIndex(homeDirectory: URL) -> [LibraryEntry] {
        let fm = FileManager.default
        let library = homeDirectory.appendingPathComponent("Library")
        let dirs: [(AppRelatedFileKind, String)] = [
            (.appSupport, "Application Support"),
            (.caches, "Caches"),
            (.preferences, "Preferences"),
            (.containers, "Containers"),
            (.savedState, "Saved Application State"),
            (.logs, "Logs"),
            (.webKit, "WebKit"),
            (.httpStorages, "HTTPStorages")
        ]

        var entries: [LibraryEntry] = []
        for (kind, sub) in dirs {
            let dirURL = library.appendingPathComponent(sub)
            guard let children = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children {
                let values = try? child.resourceValues(forKeys: [.isSymbolicLinkKey])
                if values?.isSymbolicLink == true { continue }
                entries.append(LibraryEntry(
                    kind: kind,
                    url: child,
                    lowerName: child.lastPathComponent.lowercased()
                ))
            }
        }
        return entries
    }

    private func readAppMetadata(at url: URL) -> AppMetadata {
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        let info = NSDictionary(contentsOf: infoURL) as? [String: Any] ?? [:]

        let fallbackName = url.deletingPathExtension().lastPathComponent
        let displayName = (info["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleName = (info["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (displayName?.isEmpty == false ? displayName : nil)
            ?? (bundleName?.isEmpty == false ? bundleName : nil)
            ?? fallbackName

        let bundleID = (info["CFBundleIdentifier"] as? String) ?? ""
        let shortVersion = info["CFBundleShortVersionString"] as? String
        let buildVersion = info["CFBundleVersion"] as? String
        let version = (shortVersion?.isEmpty == false ? shortVersion : buildVersion) ?? "—"

        return AppMetadata(
            url: url,
            name: name,
            fallbackName: fallbackName,
            bundleIdentifier: bundleID,
            version: version
        )
    }

    private func inspectAppBundle(
        metadata: AppMetadata,
        libraryIndex: [LibraryEntry],
        allLowerBundleIDs: Set<String>,
        sizeCache: LibrarySizeCache,
        runningBundleIDs: Set<String>
    ) -> InstalledApp {
        let url = metadata.url
        let bundleSize = FileSizeScanner.measure(url: url).bytes
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let isSystem = url.standardizedFileURL.path.hasPrefix("/System/")

        let related = findRelatedFiles(
            appName: metadata.name,
            fallbackName: metadata.fallbackName,
            bundleIdentifier: metadata.bundleIdentifier,
            libraryIndex: libraryIndex,
            allLowerBundleIDs: allLowerBundleIDs,
            sizeCache: sizeCache
        )

        return InstalledApp(
            name: metadata.name,
            bundleIdentifier: metadata.bundleIdentifier,
            version: metadata.version,
            bundlePath: url.standardizedFileURL.path,
            bundleSizeBytes: bundleSize,
            relatedFiles: related,
            modifiedDate: modified,
            isRunning: !metadata.bundleIdentifier.isEmpty && runningBundleIDs.contains(metadata.bundleIdentifier),
            isSystemApp: isSystem
        )
    }

    private static func belongsToMoreSpecificInstalledApp(
        entryLowerName: String,
        currentLowerBundleID: String,
        allLowerBundleIDs: Set<String>
    ) -> Bool {
        let prefix = "\(currentLowerBundleID)."
        for otherID in allLowerBundleIDs where otherID.count > currentLowerBundleID.count && otherID.hasPrefix(prefix) {
            if entryLowerName == otherID ||
                entryLowerName == "\(otherID).plist" ||
                entryLowerName == "\(otherID).savedstate" ||
                entryLowerName.hasPrefix("\(otherID).") {
                return true
            }
        }
        return false
    }

    private func findRelatedFiles(
        appName: String,
        fallbackName: String,
        bundleIdentifier: String,
        libraryIndex: [LibraryEntry],
        allLowerBundleIDs: Set<String>,
        sizeCache: LibrarySizeCache
    ) -> [AppRelatedFile] {
        let lowerBundleID = bundleIdentifier.lowercased()
        let candidateNames: Set<String> = Set(
            [appName, fallbackName]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { $0.count >= 3 }
        )

        var matched: [AppRelatedFile] = []
        var seenPaths: Set<String> = []

        for entry in libraryIndex {
            let isMatch: Bool
            if !lowerBundleID.isEmpty {
                if entry.lowerName == lowerBundleID ||
                    entry.lowerName == "\(lowerBundleID).plist" ||
                    entry.lowerName == "\(lowerBundleID).savedstate" {
                    isMatch = true
                } else if entry.lowerName.hasPrefix("\(lowerBundleID).") {
                    isMatch = !Self.belongsToMoreSpecificInstalledApp(
                        entryLowerName: entry.lowerName,
                        currentLowerBundleID: lowerBundleID,
                        allLowerBundleIDs: allLowerBundleIDs
                    )
                } else if entry.kind == .appSupport || entry.kind == .caches || entry.kind == .logs {
                    isMatch = candidateNames.contains(entry.lowerName)
                } else {
                    isMatch = false
                }
            } else {
                isMatch = (entry.kind == .appSupport || entry.kind == .caches || entry.kind == .logs)
                    && candidateNames.contains(entry.lowerName)
            }

            guard isMatch else { continue }
            let path = entry.url.standardizedFileURL.path
            guard seenPaths.insert(path).inserted else { continue }

            let size = sizeCache.size(for: entry.url, path: path)
            matched.append(AppRelatedFile(
                kind: entry.kind,
                name: entry.url.lastPathComponent,
                path: path,
                sizeBytes: size,
                isSelected: true
            ))
        }

        return matched.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    public func cleanCaches(
        for app: InstalledApp,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> AppActionReport {
        let cacheFiles = app.relatedFiles.filter { $0.kind.isCacheLike }
        return removeFiles(
            entries: cacheFiles.map { ($0.path, $0.sizeBytes) },
            homeDirectory: homeDirectory
        )
    }

    public func uninstall(
        app: InstalledApp,
        includeBundle: Bool = true,
        selectedRelatedFiles: [AppRelatedFile],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> AppActionReport {
        var entries: [(String, UInt64)] = []
        if includeBundle && !app.isSystemApp {
            entries.append((app.bundlePath, app.bundleSizeBytes))
        }
        for file in selectedRelatedFiles where file.isSelected {
            entries.append((file.path, file.sizeBytes))
        }
        return removeFiles(entries: entries, homeDirectory: homeDirectory)
    }

    private func removeFiles(
        entries: [(String, UInt64)],
        homeDirectory: URL
    ) -> AppActionReport {
        var freed: UInt64 = 0
        var removed: [String] = []
        var failures: [(String, String)] = []

        for (path, size) in entries {
            do {
                try SafeTrash.remove(path: path, permanent: false, homeDirectory: homeDirectory)
                freed &+= size
                removed.append(path)
            } catch {
                failures.append((path, error.localizedDescription))
            }
        }
        return AppActionReport(freedBytes: freed, removedPaths: removed, failures: failures)
    }
}

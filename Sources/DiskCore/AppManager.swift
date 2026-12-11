import Foundation

public enum AppRelatedFileKind: String, Sendable, CaseIterable {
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

public struct AppRelatedFile: Identifiable, Sendable, Equatable {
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

public struct InstalledApp: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let bundleIdentifier: String
    public let version: String
    public let bundlePath: String
    public let bundleSizeBytes: UInt64
    public var relatedFiles: [AppRelatedFile]
    public let modifiedDate: Date?
    public let isRunning: Bool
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
        let libraryIndex = buildLibraryIndex(homeDirectory: homeDirectory)
        let total = bundleURLs.count

        var apps: [InstalledApp] = []
        apps.reserveCapacity(total)

        for (index, url) in bundleURLs.enumerated() {
            if Task.isCancelled { break }
            let app = inspectAppBundle(
                at: url,
                libraryIndex: libraryIndex,
                runningBundleIDs: runningBundleIDs
            )
            progress?(index + 1, total, app.name)
            apps.append(app)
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

    private struct LibraryEntry {
        let kind: AppRelatedFileKind
        let url: URL
        let lowerName: String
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

    private func inspectAppBundle(
        at url: URL,
        libraryIndex: [LibraryEntry],
        runningBundleIDs: Set<String>
    ) -> InstalledApp {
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

        let bundleSize = FileSizeScanner.measure(url: url).bytes
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let isSystem = url.standardizedFileURL.path.hasPrefix("/System/")

        let related = findRelatedFiles(
            appName: name,
            fallbackName: fallbackName,
            bundleIdentifier: bundleID,
            libraryIndex: libraryIndex
        )

        return InstalledApp(
            name: name,
            bundleIdentifier: bundleID,
            version: version,
            bundlePath: url.standardizedFileURL.path,
            bundleSizeBytes: bundleSize,
            relatedFiles: related,
            modifiedDate: modified,
            isRunning: !bundleID.isEmpty && runningBundleIDs.contains(bundleID),
            isSystemApp: isSystem
        )
    }

    private func findRelatedFiles(
        appName: String,
        fallbackName: String,
        bundleIdentifier: String,
        libraryIndex: [LibraryEntry]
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
                    entry.lowerName == "\(lowerBundleID).savedstate" ||
                    entry.lowerName.hasPrefix("\(lowerBundleID).") {
                    isMatch = true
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

            let size = FileSizeScanner.measure(url: entry.url).bytes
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

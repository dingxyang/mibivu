import Foundation
import Testing
@testable import DiskCore

@Suite("DiskCoreTests")
struct DiskCoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mibivu-diskcore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeBytes(_ count: Int, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xAB, count: count).write(to: url)
    }

    @Test("SafeTrash blocks protected system and home directories")
    func safeTrashProtectsCriticalPaths() throws {
        let fakeHome = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        #expect(SafeTrash.isProtected(path: "/", homeDirectory: fakeHome))
        #expect(SafeTrash.isProtected(path: "/System", homeDirectory: fakeHome))
        #expect(SafeTrash.isProtected(path: "/System/Applications/Safari.app", homeDirectory: fakeHome))
        #expect(SafeTrash.isProtected(path: "/Applications", homeDirectory: fakeHome))
        #expect(SafeTrash.isProtected(path: fakeHome.path, homeDirectory: fakeHome))
        #expect(SafeTrash.isProtected(path: fakeHome.appendingPathComponent("Library").path, homeDirectory: fakeHome))
        #expect(!SafeTrash.isProtected(path: fakeHome.appendingPathComponent("Library/Caches/com.example.app").path, homeDirectory: fakeHome))
    }

    @Test("DiskCleaner scans mock home categories and permanently removes trash items")
    func diskCleanerScansAndCleansMockHome() async throws {
        let fakeHome = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        try writeBytes(16_384, to: fakeHome.appendingPathComponent("Library/Caches/com.example.demo/cache.bin"))
        try writeBytes(8_192, to: fakeHome.appendingPathComponent("Library/Logs/DemoApp/app.log"))
        try writeBytes(12_288, to: fakeHome.appendingPathComponent("Library/Caches/Google/Chrome/data.bin"))
        try writeBytes(20_480, to: fakeHome.appendingPathComponent("Library/Developer/Xcode/DerivedData/Build/a.o"))
        try writeBytes(4_096, to: fakeHome.appendingPathComponent(".Trash/old-file.txt"))
        try writeBytes(8_192, to: fakeHome.appendingPathComponent("Downloads/Installer.dmg"))

        let cleaner = DiskCleaner(largeDownloadThresholdBytes: 1_000_000)
        let categories = await cleaner.scan(homeDirectory: fakeHome)
        let byCategory = Dictionary(uniqueKeysWithValues: categories.map { ($0.category, $0) })

        #expect(byCategory[.userCaches]?.items.map(\.name) == ["com.example.demo"])
        #expect(byCategory[.userCaches]?.items.first?.isSelected == true)
        #expect(byCategory[.appLogs]?.items.map(\.name) == ["DemoApp"])
        #expect(byCategory[.appLogs]?.items.first?.isSelected == true)
        #expect(byCategory[.browserCaches]?.items.count == 1)
        #expect(byCategory[.browserCaches]?.items.first?.isSelected == true)
        #expect(byCategory[.developerCaches]?.items.count == 1)
        #expect(byCategory[.developerCaches]?.items.first?.isSelected == false)
        #expect(byCategory[.trash]?.items.map(\.name) == ["old-file.txt"])
        #expect(byCategory[.trash]?.items.first?.permanentDelete == true)
        #expect(byCategory[.trash]?.items.first?.isSelected == false)
        #expect(byCategory[.largeDownloads]?.items.map(\.name) == ["Installer.dmg"])
        #expect(byCategory[.largeDownloads]?.items.first?.isSelected == false)

        #expect(CleanupCategory.trash.defaultSelected == false)
        for category in CleanupCategory.allCases {
            #expect(category.defaultSelected == (category.safety == .safe))
        }

        // Clean only the trash item (permanent delete inside temp dir so it does not pollute real user Trash)
        let trashItems = byCategory[.trash]?.items ?? []
        let report = await cleaner.clean(items: trashItems, homeDirectory: fakeHome)
        #expect(report.removedCount == 1)
        #expect(report.failures.isEmpty)
        #expect(report.freedBytes > 0)
        #expect(report.deletedCount == 1)
        #expect(report.deletedBytes == report.freedBytes)
        #expect(report.movedBytes == 0)
        let retry = await cleaner.clean(items: trashItems, homeDirectory: fakeHome)
        #expect(retry.failures.count == 1)
        #expect(retry.deletedCount == 0 && retry.movedCount == 0)
        #expect(retry.deletedBytes == 0 && retry.movedBytes == 0)
        #expect(!FileManager.default.fileExists(atPath: fakeHome.appendingPathComponent(".Trash/old-file.txt").path))
    }

    @Test("AppManager discovers mock app bundle and associated Library files")
    func appManagerScansMockAppAndRelatedFiles() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        let appURL = appsDir.appendingPathComponent("DemoTool.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleDisplayName": "Demo Tool",
            "CFBundleIdentifier": "com.example.demotool",
            "CFBundleShortVersionString": "1.2.3"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))
        try writeBytes(32_768, to: contentsURL.appendingPathComponent("MacOS/DemoTool"))

        // Create associated Library files
        try writeBytes(16_384, to: fakeHome.appendingPathComponent("Library/Caches/com.example.demotool/c.dat"))
        try writeBytes(8_192, to: fakeHome.appendingPathComponent("Library/Application Support/Demo Tool/db.sqlite"))
        try writeBytes(4_096, to: fakeHome.appendingPathComponent("Library/Preferences/com.example.demotool.plist"))

        let manager = AppManager()
        let apps = await manager.scanInstalledApps(
            applicationDirs: [appsDir],
            homeDirectory: fakeHome,
            runningBundleIDs: ["com.example.demotool"]
        )

        #expect(apps.count == 1)
        let app = try #require(apps.first)
        #expect(app.name == "Demo Tool")
        #expect(app.bundleIdentifier == "com.example.demotool")
        #expect(app.version == "1.2.3")
        #expect(app.isRunning == true)
        #expect(app.bundleSizeBytes > 0)
        #expect(app.relatedFiles.count == 3)
        #expect(app.cacheSizeBytes > 0)
        #expect(app.totalSizeBytes == app.bundleSizeBytes + app.relatedSizeBytes)
    }

    @Test("Unreadable entries are distinct from empty folders and propagate to ancestors")
    func incompleteSpaceScan() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let empty = await SpaceScanner().scan(rootURL: root)
        #expect(!empty.isUnreadable && empty.skippedCount == 0)
        let missing = root.appendingPathComponent("missing")
        let failed = await SpaceScanner().scan(rootURL: missing)
        #expect(failed.isUnreadable && failed.skippedCount == 1)
        #expect(FileSizeScanner.measure(url: missing).skippedCount == 1)
        let partial = SpaceNode(name: "root", path: empty.path, sizeBytes: 0,
                                isDirectory: true, fileCount: 0, children: [failed])
        #expect(!partial.isUnreadable && partial.skippedCount == 1)
        #expect(partial.removing(path: failed.path)?.skippedCount == 0)
    }

    @Test("SpaceScanner builds hierarchy and removing(path:) updates ancestor totals")
    func spaceScannerBuildsTreeAndUpdatesOnRemoval() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let subA = root.appendingPathComponent("Alpha", isDirectory: true)
        let subB = root.appendingPathComponent("Beta", isDirectory: true)
        try writeBytes(40_960, to: subA.appendingPathComponent("large.bin"))
        try writeBytes(8_192, to: subA.appendingPathComponent("small.bin"))
        try writeBytes(16_384, to: subB.appendingPathComponent("mid.bin"))

        let scanner = SpaceScanner()
        let tree = await scanner.scan(rootURL: root)

        #expect(tree.isDirectory)
        #expect(tree.children.count == 2)
        #expect(tree.children.first?.name == "Alpha")
        #expect(tree.fileCount == 3)

        let alphaPath = subA.resolvingSymlinksInPath().standardizedFileURL.path
        let trail = tree.breadcrumbTrail(to: alphaPath)
        #expect(trail.count == 2)
        #expect(trail.last?.name == "Alpha")

        let largeFilePath = subA.appendingPathComponent("large.bin").resolvingSymlinksInPath().standardizedFileURL.path
        let updated = try #require(tree.removing(path: largeFilePath))
        #expect(updated.fileCount == 2)
        #expect(updated.sizeBytes < tree.sizeBytes)
        #expect(updated.children.first?.name == "Beta")
    }

    @Test("TreemapLayout fills bounds without overflow and aggregates excess nodes")
    func treemapLayoutFillsBoundsAndAggregates() {
        let nodes: [SpaceNode] = (1...50).map { (i: Int) -> SpaceNode in
            let size = UInt64((51 - i) * 1_000)
            return SpaceNode(
                name: "Item \(i)",
                path: "/tmp/item-\(i)",
                sizeBytes: size,
                isDirectory: i.isMultiple(of: 2),
                fileCount: 1
            )
        }

        let width = 800.0
        let height = 400.0
        let tiles = TreemapLayout.compute(nodes: nodes, width: width, height: height, maxTiles: 20)

        #expect(tiles.count == 20)
        #expect(tiles.last?.isAggregatedOther == true)

        var totalArea = 0.0
        for tile in tiles {
            #expect(tile.x >= -0.01)
            #expect(tile.y >= -0.01)
            #expect(tile.width >= 0)
            #expect(tile.height >= 0)
            #expect(tile.x + tile.width <= width + 0.5)
            #expect(tile.y + tile.height <= height + 0.5)
            totalArea += tile.width * tile.height
        }
        #expect(abs(totalArea - width * height) < width * height * 0.02)
    }

    @Test("Hard-linked files are deduplicated in FileSizeScanner and SpaceScanner")
    func hardlinkedFilesCountPhysicalBytesOnce() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let original = root.appendingPathComponent("original.bin")
        let hardlink = root.appendingPathComponent("hardlink.bin")
        try writeBytes(65_536, to: original)
        try FileManager.default.linkItem(at: original, to: hardlink)

        let singleSize = FileSizeScanner.measure(url: original).bytes
        let folderMeasurement = FileSizeScanner.measure(url: root)
        #expect(folderMeasurement.itemCount == 2)
        #expect(folderMeasurement.bytes == singleSize)

        let tree = await SpaceScanner().scan(rootURL: root)
        #expect(tree.fileCount == 2)
        #expect(tree.sizeBytes == singleSize)
    }

    @Test("AppManager excludes Library items belonging to a more specific installed peer Bundle ID")
    func appManagerExcludesMoreSpecificInstalledPeerBundleIDs() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)

        func createMockApp(folderName: String, displayName: String, bundleID: String) throws {
            let contents = appsDir.appendingPathComponent(folderName, isDirectory: true).appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleDisplayName": displayName,
                "CFBundleIdentifier": bundleID,
                "CFBundleShortVersionString": "1.0.0"
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            try writeBytes(16_384, to: contents.appendingPathComponent("MacOS/Bin"))
        }

        try createMockApp(folderName: "Studio.app", displayName: "Studio", bundleID: "com.example.studio")
        try createMockApp(folderName: "StudioCE.app", displayName: "Studio CE", bundleID: "com.example.studio.ce")

        try writeBytes(8_192, to: fakeHome.appendingPathComponent("Library/Preferences/com.example.studio.plist"))
        try writeBytes(8_192, to: fakeHome.appendingPathComponent("Library/Preferences/com.example.studio.helper.plist"))
        try writeBytes(8_192, to: fakeHome.appendingPathComponent("Library/Preferences/com.example.studio.ce.plist"))
        try writeBytes(16_384, to: fakeHome.appendingPathComponent("Library/Caches/com.example.studio.ce/cache.dat"))

        let apps = await AppManager().scanInstalledApps(applicationDirs: [appsDir], homeDirectory: fakeHome)
        let baseApp = try #require(apps.first { $0.bundleIdentifier == "com.example.studio" })
        let ceApp = try #require(apps.first { $0.bundleIdentifier == "com.example.studio.ce" })

        let baseRelatedNames = Set(baseApp.relatedFiles.map(\.name))
        let ceRelatedNames = Set(ceApp.relatedFiles.map(\.name))

        #expect(baseRelatedNames == ["com.example.studio.plist", "com.example.studio.helper.plist"])
        #expect(ceRelatedNames == ["com.example.studio.ce.plist", "com.example.studio.ce"])
    }

    @Test("ScanSnapshotStore round-trips payloads, rejects invalid keys/versions, and prunes old prefixed files")
    func scanSnapshotStoreRoundTripAndSafety() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ScanSnapshotStore(directory: dir)
        let now = Date(timeIntervalSince1970: 1_750_000_000)

        let apps = [
            InstalledApp(
                name: "Demo App",
                bundleIdentifier: "com.example.demo",
                version: "2.0.1",
                bundlePath: "/Applications/Demo App.app",
                bundleSizeBytes: 120_000_000,
                relatedFiles: [
                    AppRelatedFile(
                        kind: .caches,
                        name: "com.example.demo",
                        path: "/Users/test/Library/Caches/com.example.demo",
                        sizeBytes: 4_096_000,
                        isSelected: true
                    )
                ],
                modifiedDate: now,
                isRunning: true,
                isSystemApp: false
            )
        ]

        try store.save(apps, key: "app-manager", updatedAt: now)
        let loaded = try #require(store.load([InstalledApp].self, key: "app-manager"))
        #expect(loaded.payload == apps)
        #expect(loaded.updatedAt == now)

        // Schema mismatch returns nil
        #expect(store.load([InstalledApp].self, key: "app-manager", schemaVersion: 2) == nil)

        // Path traversal keys are ignored
        try store.save(apps, key: "../escape", updatedAt: now)
        #expect(store.load([InstalledApp].self, key: "../escape") == nil)

        // Corrupted JSON returns nil
        try Data("{broken".utf8).write(to: dir.appendingPathComponent("corrupt.json"))
        #expect(store.load([InstalledApp].self, key: "corrupt") == nil)

        // Prune keeps latest N files with matching prefix
        for index in 0..<5 {
            let key = "space-lens-item-\(index)"
            try store.save(index, key: key, updatedAt: now.addingTimeInterval(Double(index)))
            let url = dir.appendingPathComponent("\(key).json")
            try FileManager.default.setAttributes(
                [.modificationDate: now.addingTimeInterval(Double(index * 10))],
                ofItemAtPath: url.path
            )
        }
        store.pruneSnapshots(withPrefix: "space-lens-", keepLatest: 2)
        #expect(store.load(Int.self, key: "space-lens-item-4")?.payload == 4)
        #expect(store.load(Int.self, key: "space-lens-item-3")?.payload == 3)
        #expect(store.load(Int.self, key: "space-lens-item-0") == nil)
        #expect(store.load([InstalledApp].self, key: "app-manager") != nil)
    }

    @Test("SpaceNode prunedForSnapshot preserves size, file count, and skipped counts across depth and child limits")
    func spaceNodePrunedForSnapshotPreservesTotals() throws {
        let deepLeaf = SpaceNode(
            name: "deep.bin",
            path: "/root/a/b/deep.bin",
            sizeBytes: 500,
            isDirectory: false,
            fileCount: 1
        )
        let unreadableLeaf = SpaceNode(
            name: "locked",
            path: "/root/a/b/locked",
            sizeBytes: 0,
            isDirectory: true,
            fileCount: 0,
            skippedCount: 2
        )
        let dirB = SpaceNode(
            name: "b",
            path: "/root/a/b",
            sizeBytes: 500,
            isDirectory: true,
            fileCount: 1,
            children: [deepLeaf, unreadableLeaf]
        )
        let dirA = SpaceNode(
            name: "a",
            path: "/root/a",
            sizeBytes: 500,
            isDirectory: true,
            fileCount: 1,
            children: [dirB]
        )
        let extra = SpaceNode(
            name: "extra",
            path: "/root/extra",
            sizeBytes: 200,
            isDirectory: true,
            fileCount: 1,
            skippedCount: 3
        )
        let root = SpaceNode(
            name: "root",
            path: "/root",
            sizeBytes: 700,
            isDirectory: true,
            fileCount: 2,
            children: [dirA, extra]
        )

        let pruned = root.prunedForSnapshot(maxDepth: 1, maxChildrenPerDirectory: 1)
        #expect(pruned.sizeBytes == root.sizeBytes)
        #expect(pruned.fileCount == root.fileCount)
        #expect(pruned.skippedCount == root.skippedCount)
        #expect(pruned.children.count == 1)
        #expect(pruned.children[0].children.isEmpty)
        #expect(pruned.children[0].skippedCount == dirA.skippedCount)

        // Ensure JSON round-trip preserves exact fields
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ScanSnapshotStore(directory: dir)
        let key = ScanSnapshotStore.spaceLensKey(for: root.path)
        try store.save(pruned, key: key)
        let decoded = try #require(store.load(SpaceNode.self, key: key))
        #expect(decoded.payload == pruned)
    }

    @Test("DiskCleaner snapshots clear item selections without losing metadata")
    func diskCleanerSnapshotClearingSelections() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ScanSnapshotStore(directory: dir)
        let now = Date(timeIntervalSince1970: 1_750_000_000)

        let cacheItem = CleanupItem(
            name: "com.example.cache",
            path: "/Users/test/Library/Caches/com.example.cache",
            sizeBytes: 4_096,
            itemCount: 3,
            category: .userCaches,
            modifiedDate: now,
            permanentDelete: false,
            isSelected: true
        )
        let trashItem = CleanupItem(
            name: "old-archive.zip",
            path: "/Users/test/.Trash/old-archive.zip",
            sizeBytes: 8_192,
            itemCount: 1,
            category: .trash,
            modifiedDate: now.addingTimeInterval(-60),
            permanentDelete: true,
            isSelected: true
        )
        let legacyResults = [
            CleanupCategoryResult(category: .userCaches, items: [cacheItem]),
            CleanupCategoryResult(category: .trash, items: [trashItem])
        ]

        // Simulate loading a legacy snapshot that still has selections enabled.
        try store.save(legacyResults, key: "disk-cleaner", updatedAt: now)
        let loadedLegacy = try #require(store.load([CleanupCategoryResult].self, key: "disk-cleaner"))
        let restored = loadedLegacy.payload.clearingSelections()

        #expect(restored.count == 2)
        for result in restored {
            #expect(result.selectedCount == 0)
            #expect(result.selectedBytes == 0)
            #expect(result.items.allSatisfy { !$0.isSelected })
        }

        let restoredCache = try #require(restored[0].items.first)
        #expect(restoredCache.name == cacheItem.name)
        #expect(restoredCache.path == cacheItem.path)
        #expect(restoredCache.sizeBytes == cacheItem.sizeBytes)
        #expect(restoredCache.itemCount == cacheItem.itemCount)
        #expect(restoredCache.category == cacheItem.category)
        #expect(restoredCache.modifiedDate == cacheItem.modifiedDate)
        #expect(restoredCache.permanentDelete == false)

        let restoredTrash = try #require(restored[1].items.first)
        #expect(restoredTrash.name == trashItem.name)
        #expect(restoredTrash.path == trashItem.path)
        #expect(restoredTrash.sizeBytes == trashItem.sizeBytes)
        #expect(restoredTrash.itemCount == trashItem.itemCount)
        #expect(restoredTrash.category == trashItem.category)
        #expect(restoredTrash.modifiedDate == trashItem.modifiedDate)
        #expect(restoredTrash.permanentDelete == true)

        // Saving cleared results round-trips with every item unselected.
        try store.save(legacyResults.clearingSelections(), key: "disk-cleaner", updatedAt: now)
        let reloaded = try #require(store.load([CleanupCategoryResult].self, key: "disk-cleaner"))
        #expect(reloaded.payload.allSatisfy { $0.selectedCount == 0 && $0.selectedBytes == 0 })
    }
}

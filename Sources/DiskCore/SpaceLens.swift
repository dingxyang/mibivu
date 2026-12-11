import Foundation

public struct SpaceNode: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let path: String
    public let sizeBytes: UInt64
    public let isDirectory: Bool
    public let fileCount: Int
    public let fileExtension: String
    public let children: [SpaceNode]

    public init(
        name: String,
        path: String,
        sizeBytes: UInt64,
        isDirectory: Bool,
        fileCount: Int,
        fileExtension: String = "",
        children: [SpaceNode] = []
    ) {
        self.id = path
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
        self.isDirectory = isDirectory
        self.fileCount = fileCount
        self.fileExtension = fileExtension
        self.children = children
    }

    public static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    public func findNode(at targetPath: String) -> SpaceNode? {
        let normalized = Self.canonicalPath(targetPath)
        if path == normalized { return self }
        guard isDirectory else { return nil }
        for child in children {
            if normalized == child.path { return child }
            if child.isDirectory && (normalized.hasPrefix(child.path + "/") || child.path == "/") {
                if let found = child.findNode(at: normalized) {
                    return found
                }
            }
        }
        return nil
    }

    public func breadcrumbTrail(to targetPath: String) -> [SpaceNode] {
        let normalized = Self.canonicalPath(targetPath)
        if path == normalized { return [self] }
        guard isDirectory else { return [] }
        for child in children {
            if normalized == child.path {
                return [self, child]
            }
            if child.isDirectory && (normalized.hasPrefix(child.path + "/") || child.path == "/") {
                let sub = child.breadcrumbTrail(to: normalized)
                if !sub.isEmpty {
                    return [self] + sub
                }
            }
        }
        return [self]
    }

    /// Returns a new tree with the node at `removedPath` removed and ancestor sizes/counts updated.
    public func removing(path removedPath: String) -> SpaceNode? {
        let normalized = Self.canonicalPath(removedPath)
        if path == normalized { return nil }
        guard isDirectory else { return self }

        var newChildren: [SpaceNode] = []
        newChildren.reserveCapacity(children.count)
        var changed = false

        for child in children {
            if child.path == normalized {
                changed = true
                continue
            }
            if child.isDirectory && normalized.hasPrefix(child.path + "/") {
                if let updated = child.removing(path: normalized) {
                    if updated != child { changed = true }
                    newChildren.append(updated)
                } else {
                    changed = true
                }
            } else {
                newChildren.append(child)
            }
        }

        guard changed else { return self }
        let sorted = newChildren.sorted { $0.sizeBytes > $1.sizeBytes }
        let newSize = sorted.reduce(0) { $0 &+ $1.sizeBytes }
        let newCount = sorted.reduce(0) { $0 + $1.fileCount }
        return SpaceNode(
            name: name,
            path: path,
            sizeBytes: newSize,
            isDirectory: true,
            fileCount: newCount,
            fileExtension: fileExtension,
            children: sorted
        )
    }
}

public struct SpaceScanProgress: Sendable {
    public let scannedFiles: Int
    public let scannedBytes: UInt64
    public let currentPath: String

    public init(scannedFiles: Int, scannedBytes: UInt64, currentPath: String) {
        self.scannedFiles = scannedFiles
        self.scannedBytes = scannedBytes
        self.currentPath = currentPath
    }
}

private final class ScanCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var files = 0
    private var bytes: UInt64 = 0
    private var lastReportTime = CFAbsoluteTimeGetCurrent()

    func record(bytes addedBytes: UInt64, path: String, progress: (@Sendable (SpaceScanProgress) -> Void)?) {
        guard let progress else { return }
        lock.lock()
        files += 1
        bytes &+= addedBytes
        let now = CFAbsoluteTimeGetCurrent()
        var snapshot: SpaceScanProgress?
        if now - lastReportTime >= 0.08 {
            lastReportTime = now
            snapshot = SpaceScanProgress(scannedFiles: files, scannedBytes: bytes, currentPath: path)
        }
        lock.unlock()
        if let snapshot {
            progress(snapshot)
        }
    }

    func finalSnapshot(path: String) -> SpaceScanProgress {
        lock.lock()
        defer { lock.unlock() }
        return SpaceScanProgress(scannedFiles: files, scannedBytes: bytes, currentPath: path)
    }
}

public struct SpaceScanner: Sendable {
    public let maxDepth: Int

    public init(maxDepth: Int = 10) {
        self.maxDepth = maxDepth
    }

    public func scan(
        rootURL: URL,
        progress: (@Sendable (SpaceScanProgress) -> Void)? = nil
    ) async -> SpaceNode {
        let standardized = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let counter = ScanCounter()
        let node = await scanDirectoryConcurrent(url: standardized, depth: 0, counter: counter, progress: progress)
        progress?(counter.finalSnapshot(path: standardized.path))
        return node
    }

    private func scanDirectoryConcurrent(
        url: URL,
        depth: Int,
        counter: ScanCounter,
        progress: (@Sendable (SpaceScanProgress) -> Void)?
    ) async -> SpaceNode {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .isPackageKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey
        ]

        guard let entries = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: []
        ) else {
            return SpaceNode(name: displayName(for: url), path: url.path, sizeBytes: 0, isDirectory: true, fileCount: 0)
        }

        // Parallelize top-level children for fast scanning on multi-core Macs
        if depth == 0 && entries.count > 1 {
            let children: [SpaceNode] = await withTaskGroup(of: SpaceNode?.self) { group in
                let maxConcurrent = 6
                var iterator = entries.makeIterator()
                var active = 0
                var collected: [SpaceNode] = []

                while active < maxConcurrent, let entry = iterator.next() {
                    active += 1
                    group.addTask {
                        if Task.isCancelled { return nil }
                        return self.scanEntrySync(url: entry, depth: depth + 1, keys: keys, counter: counter, progress: progress)
                    }
                }

                for await result in group {
                    if let node = result {
                        collected.append(node)
                    }
                    if !Task.isCancelled, let next = iterator.next() {
                        group.addTask {
                            if Task.isCancelled { return nil }
                            return self.scanEntrySync(url: next, depth: depth + 1, keys: keys, counter: counter, progress: progress)
                        }
                    }
                }
                return collected
            }

            let sorted = children.sorted { $0.sizeBytes > $1.sizeBytes }
            let totalSize = sorted.reduce(0) { $0 &+ $1.sizeBytes }
            let totalFiles = sorted.reduce(0) { $0 + $1.fileCount }
            return SpaceNode(
                name: displayName(for: url),
                path: SpaceNode.canonicalPath(url.path),
                sizeBytes: totalSize,
                isDirectory: true,
                fileCount: totalFiles,
                children: sorted
            )
        }

        return scanDirectorySync(url: url, depth: depth, keys: keys, counter: counter, progress: progress)
    }

    private func scanEntrySync(
        url: URL,
        depth: Int,
        keys: [URLResourceKey],
        counter: ScanCounter,
        progress: (@Sendable (SpaceScanProgress) -> Void)?
    ) -> SpaceNode? {
        if Task.isCancelled { return nil }
        guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
        if values.isSymbolicLink == true { return nil }

        if values.isDirectory == true {
            // Treat .app / packages or deep folders as leaf measurements to keep tree fast & responsive
            if values.isPackage == true || depth >= maxDepth {
                let measurement = FileSizeScanner.measure(url: url)
                let cpath = SpaceNode.canonicalPath(url.path)
                counter.record(bytes: measurement.bytes, path: cpath, progress: progress)
                return SpaceNode(
                    name: url.lastPathComponent,
                    path: cpath,
                    sizeBytes: measurement.bytes,
                    isDirectory: values.isPackage != true,
                    fileCount: measurement.itemCount,
                    fileExtension: url.pathExtension.lowercased(),
                    children: []
                )
            }
            return scanDirectorySync(url: url, depth: depth, keys: keys, counter: counter, progress: progress)
        }

        let size = FileSizeScanner.allocatedSize(from: values)
        let cpath = SpaceNode.canonicalPath(url.path)
        counter.record(bytes: size, path: cpath, progress: progress)
        return SpaceNode(
            name: url.lastPathComponent,
            path: cpath,
            sizeBytes: size,
            isDirectory: false,
            fileCount: 1,
            fileExtension: url.pathExtension.lowercased(),
            children: []
        )
    }

    private func scanDirectorySync(
        url: URL,
        depth: Int,
        keys: [URLResourceKey],
        counter: ScanCounter,
        progress: (@Sendable (SpaceScanProgress) -> Void)?
    ) -> SpaceNode {
        let fm = FileManager.default
        let cpath = SpaceNode.canonicalPath(url.path)
        guard let entries = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: []
        ) else {
            return SpaceNode(name: displayName(for: url), path: cpath, sizeBytes: 0, isDirectory: true, fileCount: 0)
        }

        var children: [SpaceNode] = []
        children.reserveCapacity(entries.count)
        for entry in entries {
            if Task.isCancelled { break }
            if let child = scanEntrySync(url: entry, depth: depth + 1, keys: keys, counter: counter, progress: progress) {
                children.append(child)
            }
        }

        let sorted = children.sorted { $0.sizeBytes > $1.sizeBytes }
        let totalSize = sorted.reduce(0) { $0 &+ $1.sizeBytes }
        let totalFiles = sorted.reduce(0) { $0 + $1.fileCount }
        return SpaceNode(
            name: displayName(for: url),
            path: cpath,
            sizeBytes: totalSize,
            isDirectory: true,
            fileCount: totalFiles,
            children: sorted
        )
    }

    private func displayName(for url: URL) -> String {
        let name = url.lastPathComponent
        return name.isEmpty ? url.path : name
    }
}

// MARK: - Squarified Treemap Layout

public struct TreemapTile: Sendable, Equatable {
    public let node: SpaceNode
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let colorIndex: Int
    public let isAggregatedOther: Bool

    public init(
        node: SpaceNode,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        colorIndex: Int,
        isAggregatedOther: Bool = false
    ) {
        self.node = node
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.colorIndex = colorIndex
        self.isAggregatedOther = isAggregatedOther
    }
}

public enum TreemapLayout {
    /// Computes a squarified treemap layout for `nodes` inside a rectangle of `(width, height)`.
    /// Nodes with zero bytes are omitted. If there are more than `maxTiles`, smaller items are aggregated.
    public static func compute(
        nodes: [SpaceNode],
        width: Double,
        height: Double,
        maxTiles: Int = 36
    ) -> [TreemapTile] {
        guard width > 1, height > 1 else { return [] }
        let nonEmpty = nodes.filter { $0.sizeBytes > 0 }.sorted { $0.sizeBytes > $1.sizeBytes }
        guard !nonEmpty.isEmpty else { return [] }

        var items: [(node: SpaceNode, isOther: Bool)] = []
        if nonEmpty.count > maxTiles && maxTiles > 1 {
            let head = nonEmpty.prefix(maxTiles - 1)
            let tail = nonEmpty.dropFirst(maxTiles - 1)
            items = head.map { ($0, false) }
            let otherBytes = tail.reduce(0) { $0 &+ $1.sizeBytes }
            let otherFiles = tail.reduce(0) { $0 + $1.fileCount }
            if otherBytes > 0 {
                let otherNode = SpaceNode(
                    name: "其他 \(tail.count) 项",
                    path: "__other__",
                    sizeBytes: otherBytes,
                    isDirectory: false,
                    fileCount: otherFiles
                )
                items.append((otherNode, true))
            }
        } else {
            items = nonEmpty.map { ($0, false) }
        }

        let totalBytes = Double(items.reduce(0) { $0 &+ $1.node.sizeBytes })
        guard totalBytes > 0 else { return [] }
        let totalArea = width * height

        struct WeightedItem {
            let node: SpaceNode
            let area: Double
            let colorIndex: Int
            let isOther: Bool
        }

        let weighted = items.enumerated().map { idx, item in
            WeightedItem(
                node: item.node,
                area: Double(item.node.sizeBytes) / totalBytes * totalArea,
                colorIndex: idx,
                isOther: item.isOther
            )
        }

        var tiles: [TreemapTile] = []
        tiles.reserveCapacity(weighted.count)

        var rx = 0.0
        var ry = 0.0
        var rw = width
        var rh = height

        var remaining = weighted[...]

        func worstAspectRatio(_ row: [WeightedItem], sideLength: Double) -> Double {
            guard !row.isEmpty, sideLength > 0 else { return .infinity }
            let sum = row.reduce(0.0) { $0 + $1.area }
            guard sum > 0 else { return .infinity }
            let s2 = sideLength * sideLength
            let sum2 = sum * sum
            var worst = 0.0
            for item in row {
                let r1 = (s2 * item.area) / sum2
                let r2 = sum2 / (s2 * max(item.area, 1e-9))
                worst = max(worst, max(r1, r2))
            }
            return worst
        }

        func layoutRow(_ row: [WeightedItem]) {
            let rowArea = row.reduce(0.0) { $0 + $1.area }
            guard rowArea > 0, rw > 0, rh > 0 else { return }

            if rw >= rh {
                // Lay out vertically along the left edge (height = rh, strip width = rowArea / rh)
                let stripWidth = min(rw, rowArea / rh)
                var cy = ry
                for item in row {
                    let h = min(ry + rh - cy, stripWidth > 0 ? item.area / stripWidth : 0)
                    tiles.append(TreemapTile(
                        node: item.node,
                        x: rx,
                        y: cy,
                        width: stripWidth,
                        height: max(0, h),
                        colorIndex: item.colorIndex,
                        isAggregatedOther: item.isOther
                    ))
                    cy += h
                }
                rx += stripWidth
                rw = max(0, rw - stripWidth)
            } else {
                // Lay out horizontally along the top edge (width = rw, strip height = rowArea / rw)
                let stripHeight = min(rh, rowArea / rw)
                var cx = rx
                for item in row {
                    let w = min(rx + rw - cx, stripHeight > 0 ? item.area / stripHeight : 0)
                    tiles.append(TreemapTile(
                        node: item.node,
                        x: cx,
                        y: ry,
                        width: max(0, w),
                        height: stripHeight,
                        colorIndex: item.colorIndex,
                        isAggregatedOther: item.isOther
                    ))
                    cx += w
                }
                ry += stripHeight
                rh = max(0, rh - stripHeight)
            }
        }

        while !remaining.isEmpty {
            let shortSide = min(rw, rh)
            var row: [WeightedItem] = [remaining.removeFirst()]
            var currentWorst = worstAspectRatio(row, sideLength: shortSide)

            while let next = remaining.first {
                let candidate = row + [next]
                let candidateWorst = worstAspectRatio(candidate, sideLength: shortSide)
                if candidateWorst <= currentWorst {
                    row = candidate
                    currentWorst = candidateWorst
                    remaining.removeFirst()
                } else {
                    break
                }
            }
            layoutRow(row)
        }

        return tiles
    }
}

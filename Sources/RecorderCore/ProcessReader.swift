import Darwin
import DarwinSampling
import Foundation

public struct ProcessKey: Hashable, Codable, Sendable {
    public let pid: Int32
    public let uid: UInt32
    public let startedSeconds: UInt64
    public let startedMicroseconds: UInt64

    init(_ process: MBProcess) {
        pid = process.pid
        uid = process.uid
        startedSeconds = process.start_sec
        startedMicroseconds = process.start_usec
    }

    public init(pid: Int32, uid: UInt32, startedSeconds: UInt64, startedMicroseconds: UInt64 = 0) {
        self.pid = pid
        self.uid = uid
        self.startedSeconds = startedSeconds
        self.startedMicroseconds = startedMicroseconds
    }

    func startedNoEarlier(than other: Self) -> Bool {
        (startedSeconds, startedMicroseconds) >= (other.startedSeconds, other.startedMicroseconds)
    }
}

public enum ProcessRole: String, Codable, Sendable {
    case main, helper, webContent, webNetwork, webGPU

    init(executable: String) {
        let system = executable.hasPrefix("/System/Library/") ||
                     executable.hasPrefix("/System/Volumes/Preboot/Cryptexes/OS/System/Library/")
        guard system, executable.contains("/WebKit.framework/") else {
            self = .helper
            return
        }
        switch (executable as NSString).lastPathComponent {
        case "com.apple.WebKit.WebContent": self = .webContent
        case "com.apple.WebKit.Networking": self = .webNetwork
        case "com.apple.WebKit.GPU": self = .webGPU
        default: self = .helper
        }
    }

    var isWebKit: Bool {
        self == .webContent || self == .webNetwork || self == .webGPU
    }
}

public enum Attribution: String, Codable, Sendable {
    case selectedApp, verifiedAncestor, resourceCoalition, recorder
}

public struct TrackedProcess: Equatable, Codable, Sendable {
    public let key: ProcessKey
    public let executable: String
    public let role: ProcessRole
    public let attribution: Attribution

    public var name: String { (executable as NSString).lastPathComponent }
}

public struct ProcessSample: Codable, Sendable {
    public let process: TrackedProcess
    public let footprintBytes: UInt64?
    public let rssBytes: UInt64?
    public let cpuSeconds: Double?
}

struct ProcessTopology: Sendable {
    let members: [TrackedProcess]
    let ancestorLinks: [Int32: Int32]
    let unknownWebKitCount: Int?
    let hasCoalitionEvidence: Bool
    let complete: Bool
}

struct ProcessNode: Sendable {
    let key: ProcessKey
    let parent: Int32
    let possibleWebKit: Bool
}

public struct ProcessSnapshot: Sendable {
    let uid: UInt32
    let nodes: [ProcessNode]
    let coalitions: [Int32: UInt64]
}

public struct ProcessReader: Sendable {
    public init() {}

    public func target(pid: Int32, executableURL: URL) -> TrackedProcess? {
        guard let row = row(pid), row.uid == getuid(),
              let path = executable(pid), self.row(pid).map(ProcessKey.init) == ProcessKey(row),
              URL(fileURLWithPath: path).resolvingSymlinksInPath().path == executableURL.resolvingSymlinksInPath().path
        else { return nil }
        return .init(key: ProcessKey(row), executable: path, role: .main, attribution: .selectedApp)
    }

    public func recorder() -> TrackedProcess? {
        let pid = getpid()
        guard let row = row(pid), let path = executable(pid) else { return nil }
        return .init(key: ProcessKey(row), executable: path, role: .main, attribution: .recorder)
    }

    public func matches(_ process: TrackedProcess) -> Bool {
        row(process.key.pid).map(ProcessKey.init) == process.key && executable(process.key.pid) == process.executable
    }

    public func sample(_ process: TrackedProcess, expectedParent: Int32? = nil) -> ProcessSample? {
        let pid = process.key.pid
        guard let before = row(pid), ProcessKey(before) == process.key,
              executable(pid) == process.executable,
              expectedParent == nil || before.parent == expectedParent else { return nil }
        let usage = mb_usage(pid)
        guard let after = row(pid), ProcessKey(after) == process.key,
              executable(pid) == process.executable,
              expectedParent == nil || after.parent == expectedParent else { return nil }
        return .init(process: process, footprintBytes: usage.has_footprint ? usage.footprint : nil,
                     rssBytes: usage.has_resident ? usage.resident : nil,
                     cpuSeconds: usage.has_footprint ? mb_cpu_seconds(usage.cpu_ticks) : nil)
    }

    public func snapshot(uid: UInt32, applications: Set<Int32>) -> ProcessSnapshot? {
        var count = 0
        guard let rows = mb_processes(uid, &count) else { return nil }
        defer { mb_free_processes(rows) }
        let nodes = UnsafeBufferPointer(start: rows, count: count).map {
            ProcessNode(key: ProcessKey($0), parent: $0.parent, possibleWebKit: $0.possible_webkit)
        }
        var coalitions: [Int32: UInt64] = [:]
        coalitions.reserveCapacity(applications.count)
        for pid in applications {
            coalitions[pid] = mb_resource_coalition(pid)
        }
        return ProcessSnapshot(uid: uid, nodes: nodes, coalitions: coalitions)
    }

    func topology(target: TrackedProcess, applications: Set<Int32>, previous: ProcessTopology?,
                  snapshot: ProcessSnapshot? = nil) -> ProcessTopology {
        let nodes: [ProcessNode]
        let targetCoalition: UInt64
        let peers = applications.subtracting([target.key.pid])
        let peerCoalitions: Set<UInt64>
        if let snapshot, snapshot.uid == target.key.uid {
            nodes = snapshot.nodes
            targetCoalition = snapshot.coalitions[target.key.pid] ?? mb_resource_coalition(target.key.pid)
            peerCoalitions = Set(peers.compactMap { pid -> UInt64? in
                let value = snapshot.coalitions[pid] ?? mb_resource_coalition(pid)
                return value != 0 ? value : nil
            })
        } else {
            var count = 0
            guard let rows = mb_processes(target.key.uid, &count) else {
                return .init(members: previous?.members ?? [target], ancestorLinks: previous?.ancestorLinks ?? [:],
                             unknownWebKitCount: nil, hasCoalitionEvidence: false, complete: false)
            }
            defer { mb_free_processes(rows) }
            nodes = UnsafeBufferPointer(start: rows, count: count).map {
                ProcessNode(key: ProcessKey($0), parent: $0.parent, possibleWebKit: $0.possible_webkit)
            }
            targetCoalition = mb_resource_coalition(target.key.pid)
            peerCoalitions = Set(peers.map { mb_resource_coalition($0) }.filter { $0 != 0 })
        }
        return Self.resolve(target: target, nodes: nodes, peers: peers,
                            targetCoalition: targetCoalition, peerCoalitions: peerCoalitions) { node in
            guard let path = executable(node.key.pid), let current = row(node.key.pid),
                  ProcessKey(current) == node.key, current.parent == node.parent else { return nil }
            return (path, mb_resource_coalition(node.key.pid))
        }
    }

    static func resolve(
        target: TrackedProcess, nodes: [ProcessNode], peers: Set<Int32>,
        targetCoalition: UInt64, peerCoalitions: Set<UInt64>,
        identify: (ProcessNode) -> (executable: String, coalition: UInt64)?
    ) -> ProcessTopology {
        guard nodes.contains(where: { $0.key == target.key }) else {
            return .init(members: [target], ancestorLinks: [:], unknownWebKitCount: nil,
                         hasCoalitionEvidence: false, complete: false)
        }
        let supportsCoalition = targetCoalition > 1 && !peerCoalitions.contains(targetCoalition)
        let byParent = Dictionary(grouping: nodes, by: \.parent)
        var members = [target]
        var included: Set<Int32> = [target.key.pid]
        var links: [Int32: Int32] = [:]
        var complete = true
        var index = 0
        while index < members.count {
            let parent = members[index].key
            index += 1
            for node in byParent[parent.pid, default: []] {
                guard node.key.uid == target.key.uid, node.key.startedNoEarlier(than: parent),
                      !included.contains(node.key.pid), !peers.contains(node.key.pid) else { continue }
                guard let identity = identify(node) else { complete = false; continue }
                included.insert(node.key.pid)
                links[node.key.pid] = parent.pid
                members.append(.init(key: node.key, executable: identity.executable,
                                     role: .init(executable: identity.executable), attribution: .verifiedAncestor))
            }
        }

        var unknown = 0
        for node in nodes where node.possibleWebKit && node.key.uid == target.key.uid &&
            !included.contains(node.key.pid) && !peers.contains(node.key.pid) {
            guard let identity = identify(node) else { unknown += 1; complete = false; continue }
            let role = ProcessRole(executable: identity.executable)
            guard role.isWebKit else { continue }
            if supportsCoalition && identity.coalition == targetCoalition &&
                node.key.startedNoEarlier(than: target.key) {
                members.append(.init(key: node.key, executable: identity.executable,
                                     role: role, attribution: .resourceCoalition))
            } else if identity.coalition == targetCoalition || !peerCoalitions.contains(identity.coalition) {
                unknown += 1
            }
        }
        let head = members.removeFirst()
        return .init(members: [head] + members.sorted {
            ($0.role.rawValue, $0.key.pid) < ($1.role.rawValue, $1.key.pid)
        }, ancestorLinks: links, unknownWebKitCount: unknown,
                     hasCoalitionEvidence: supportsCoalition, complete: complete)
    }

    private func row(_ pid: Int32) -> MBProcess? {
        var result = MBProcess()
        return mb_process(pid, &result) ? result : nil
    }

    private func executable(_ pid: Int32) -> String? {
        var bytes = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard mb_executable(pid, &bytes, UInt32(bytes.count)) > 0 else { return nil }
        return String(bytes: bytes.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), encoding: .utf8)
    }
}

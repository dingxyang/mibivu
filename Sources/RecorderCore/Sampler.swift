import Foundation

public struct SampleResult: Sendable {
    public let frame: Frame?
    public let events: [RecordingEvent]
    public let targetEnded: Bool
}

/// One instance is confined to the recorder's serial sampling queue.
public final class Sampler {
    private let reader = ProcessReader()
    private let target: TrackedProcess
    private let recorder: TrackedProcess?
    private var topology: ProcessTopology?
    private var previousMembers: [TrackedProcess]?
    private var nextTopology: Double = 0
    private var previousTime: Double?
    private var previousPeerPIDs: Set<Int32> = []
    private var previousTargetKeys: Set<ProcessKey> = []
    private var previousCPU: [ProcessKey: Double] = [:]

    public init(target: TrackedProcess, sampleRecorder: Bool = true) {
        self.target = target
        self.recorder = sampleRecorder ? reader.recorder() : nil
    }

    public func needsTopologyRefresh(at seconds: Double, applicationPIDs: Set<Int32>) -> Bool {
        seconds >= nextTopology || topology == nil || previousPeerPIDs != applicationPIDs
    }

    public func collect(seconds: Double, applicationPIDs: Set<Int32>, snapshot: ProcessSnapshot? = nil) -> SampleResult {
        guard reader.matches(target) else {
            return .init(frame: nil, events: [], targetEnded: true)
        }
        if needsTopologyRefresh(at: seconds, applicationPIDs: applicationPIDs) {
            previousPeerPIDs = applicationPIDs
            topology = reader.topology(target: target, applications: applicationPIDs, previous: topology, snapshot: snapshot)
            nextTopology = seconds + 3
        }
        guard let topology else { return .init(frame: nil, events: [], targetEnded: false) }

        var samples: [ProcessSample] = []
        var observedPIDs: Set<Int32> = []
        for member in topology.members {
            let parent = topology.ancestorLinks[member.key.pid]
            if let parent, !observedPIDs.contains(parent) {
                // The display order can differ from the ancestry order. Recheck the live path to the root.
                guard ancestorsStillMatch(parent, in: topology) else { continue }
            }
            guard let sample = reader.sample(member, expectedParent: parent) else { continue }
            samples.append(sample)
            observedPIDs.insert(member.key.pid)
        }
        guard samples.contains(where: { $0.process.key == target.key }) else {
            return .init(frame: nil, events: [], targetEnded: !reader.matches(target))
        }

        let selfSample = recorder.flatMap { reader.sample($0) }
        let elapsed = previousTime.map { seconds - $0 } ?? 0
        let complete = topology.complete && samples.count == topology.members.count
        let knownCPU = samples.compactMap { sample -> Double? in
            guard let now = sample.cpuSeconds, let before = previousCPU[sample.process.key], now >= before else {
                return nil
            }
            return now - before
        }
        let targetKeys = Set(samples.map(\.process.key))
        let cpu = elapsed > 0 && elapsed <= 5 && complete && knownCPU.count == samples.count && targetKeys == previousTargetKeys
            ? knownCPU.reduce(0, +) * 100 / elapsed : nil
        let selfCPU: Double?
        if elapsed > 0, elapsed <= 5, let selfSample, let now = selfSample.cpuSeconds,
           let before = previousCPU[selfSample.process.key], now >= before {
            selfCPU = (now - before) * 100 / elapsed
        } else { selfCPU = nil }

        previousTime = seconds
        previousTargetKeys = targetKeys
        previousCPU.removeAll(keepingCapacity: true)
        for sample in samples {
            previousCPU[sample.process.key] = sample.cpuSeconds
        }
        if let selfSample { previousCPU[selfSample.process.key] = selfSample.cpuSeconds }

        var events: [RecordingEvent] = []
        if complete {
            let members = samples.map(\.process)
            let before = Set((previousMembers ?? [target]).map(\.key))
            let now = Set(members.map(\.key))
            for removed in previousMembers ?? [] where !now.contains(removed.key) {
                events.append(.init(seconds: seconds, kind: .processRemoved, label: removed.name, pid: removed.key.pid))
            }
            for added in members where !before.contains(added.key) {
                events.append(.init(seconds: seconds, kind: .processAdded, label: added.name, pid: added.key.pid))
            }
            previousMembers = members
        } else {
            nextTopology = seconds
        }
        return .init(frame: .init(seconds: seconds, processes: samples, expected: topology.members.count,
                                  complete: complete, unknownWebKitCount: topology.unknownWebKitCount,
                                  hasCoalitionEvidence: topology.hasCoalitionEvidence, cpuPercent: cpu,
                                  recorder: selfSample, recorderCPUPercent: selfCPU), events: events, targetEnded: false)
    }

    private func ancestorsStillMatch(_ start: Int32, in topology: ProcessTopology) -> Bool {
        var pid = start
        while pid != target.key.pid {
            guard let parent = topology.ancestorLinks[pid],
                  let process = topology.members.first(where: { $0.key.pid == pid }),
                  reader.sample(process, expectedParent: parent) != nil else { return false }
            pid = parent
        }
        return reader.matches(target)
    }
}

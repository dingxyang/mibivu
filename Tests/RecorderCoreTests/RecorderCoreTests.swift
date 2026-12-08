import Foundation
import Testing
@testable import RecorderCore

struct RecorderCoreTests {
    private let uid: UInt32 = 501
    private let webPath = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent"

    private func node(_ pid: Int32, parent: Int32, started: UInt64, web: Bool = false) -> ProcessNode {
        .init(key: .init(pid: pid, uid: uid, startedSeconds: started), parent: parent, possibleWebKit: web)
    }

    private func target(_ pid: Int32 = 10) -> TrackedProcess {
        .init(key: node(pid, parent: 1, started: 100).key,
              executable: "/Applications/Fixture.app/Contents/MacOS/Fixture",
              role: .main, attribution: .selectedApp)
    }

    @Test func attributionRespectsPeerAppAndCoalition() {
        let main = node(10, parent: 1, started: 100)
        let helper = node(11, parent: 10, started: 101)
        let ownWeb = node(12, parent: 1, started: 102, web: true)
        let otherWeb = node(13, parent: 1, started: 102, web: true)
        let unknownWeb = node(14, parent: 1, started: 102, web: true)
        let unrelatedOlderProcess = node(15, parent: 10, started: 99)
        let otherApp = node(20, parent: 10, started: 101)
        let itsHelper = node(21, parent: 20, started: 103)
        let nodes = [main, helper, ownWeb, otherWeb, unknownWeb, unrelatedOlderProcess, otherApp, itsHelper]
        let topology = ProcessReader.resolve(target: target(), nodes: nodes, peers: [20],
                                             targetCoalition: 44, peerCoalitions: [55]) { node in
            switch node.key.pid {
            case 12: return (webPath, 44)
            case 13: return (webPath, 55)
            case 14: return (webPath, 0)
            default: return ("/usr/bin/fixture", 0)
            }
        }
        #expect(topology.members.map(\.key.pid) == [10, 11, 12])
        #expect(topology.members.last?.attribution == .resourceCoalition)
        #expect(topology.unknownWebKitCount == 1)
        #expect(topology.ancestorLinks == [11: 10])
    }

    @Test func sharedCoalitionAndReusedPIDDoNotBecomeAttribution() {
        let web = node(12, parent: 1, started: 102, web: true)
        let topology = ProcessReader.resolve(target: target(),
                                             nodes: [node(10, parent: 1, started: 100), web],
                                             peers: [20], targetCoalition: 44, peerCoalitions: [44]) { _ in (webPath, 44) }
        #expect(topology.members.map(\.key.pid) == [10])
        #expect(topology.unknownWebKitCount == 1)

        let reused = ProcessReader.resolve(target: target(),
                                           nodes: [node(10, parent: 1, started: 105), web],
                                           peers: [], targetCoalition: 44, peerCoalitions: []) { _ in (webPath, 44) }
        #expect(!reused.complete)
        #expect(reused.unknownWebKitCount == nil)
    }

    @Test func unknownFootprintDoesNotMixWithRSSAndExportRetainsStages() throws {
        let main = target()
        let helper = TrackedProcess(key: node(11, parent: 10, started: 101).key, executable: webPath,
                                    role: .webContent, attribution: .verifiedAncestor)
        let a = ProcessSample(process: main, footprintBytes: 20_000, rssBytes: 10_000, cpuSeconds: 1)
        let b = ProcessSample(process: helper, footprintBytes: nil, rssBytes: 40_000, cpuSeconds: nil)
        let frame = Frame(seconds: 1, processes: [a, b], expected: 2, complete: true, unknownWebKitCount: 0,
                          hasCoalitionEvidence: false, cpuPercent: nil, recorder: nil, recorderCPUPercent: nil)
        #expect(frame.footprintBytes == nil)
        #expect(frame.rssBytes == 50_000)
        #expect(frame.mainFootprintBytes == 20_000)
        let app = AppTarget(name: "Fixture", bundleIdentifier: "dev.fixture", bundlePath: "/Fixture.app", process: main)
        var recording = Recording(target: app, startedAt: Date(timeIntervalSince1970: 0))
        recording.events = [.init(seconds: 0.5, kind: .stage, label: "回到空闲")]
        recording.append(frame)
        let json = try JSONSerialization.jsonObject(with: recording.json()) as? [String: Any]
        #expect(json?["schemaVersion"] as? Int == 1)
        #expect(recording.peakRSS == 50_000)
        #expect(recording.peakFootprint == nil)
        let csv = String(decoding: recording.csv(), as: UTF8.self)
        #expect(csv.contains("0.500,stage,\"回到空闲\""))
        #expect(csv.contains("1.000,sample,,,,50000,"))
    }

    @Test func nativeReaderSamplesItsOwnProcess() throws {
        let reader = ProcessReader()
        let process = try #require(reader.recorder())
        let sample = try #require(reader.sample(process))
        #expect(sample.process.key.pid == getpid())
        #expect((sample.footprintBytes ?? 0) > 0)
        #expect((sample.rssBytes ?? 0) > 0)
        #expect(sample.cpuSeconds != nil)
    }

    @Test func recordsAnotherLiveProcessAndStopsFollowingItWhenItExits() throws {
        let task = Process()
        let url = URL(fileURLWithPath: "/bin/sleep")
        task.executableURL = url
        task.arguments = ["12"]
        try task.run()
        defer {
            if task.isRunning { task.terminate() }
            task.waitUntilExit()
        }
        let reader = ProcessReader()
        let target = try #require(reader.target(pid: task.processIdentifier, executableURL: url))
        let sampler = Sampler(target: target)
        let first = sampler.collect(seconds: 0, applicationPIDs: [task.processIdentifier])
        let frame = try #require(first.frame)
        #expect(frame.processes.first?.process.key == target.key)
        #expect((frame.mainFootprintBytes ?? 0) > 0)
        #expect((frame.recorderFootprintBytes ?? 0) > 0)

        task.terminate()
        task.waitUntilExit()
        let last = sampler.collect(seconds: 1, applicationPIDs: [])
        #expect(last.targetEnded)
        #expect(last.frame == nil)
    }

    @Test func sharedSnapshotSamplesMultipleLiveProcessesAndExportsComparisonCSV() throws {
        let url = URL(fileURLWithPath: "/bin/sleep")
        let firstTask = Process()
        firstTask.executableURL = url
        firstTask.arguments = ["12"]
        let secondTask = Process()
        secondTask.executableURL = url
        secondTask.arguments = ["12"]
        try firstTask.run()
        try secondTask.run()
        defer {
            for task in [firstTask, secondTask] {
                if task.isRunning { task.terminate() }
                task.waitUntilExit()
            }
        }

        let reader = ProcessReader()
        let firstTarget = try #require(reader.target(pid: firstTask.processIdentifier, executableURL: url))
        let secondTarget = try #require(reader.target(pid: secondTask.processIdentifier, executableURL: url))
        let appPIDs: Set<Int32> = [firstTask.processIdentifier, secondTask.processIdentifier]
        let snapshot = try #require(reader.snapshot(uid: getuid(), applications: appPIDs))

        let firstSampler = Sampler(target: firstTarget, sampleRecorder: true)
        let secondSampler = Sampler(target: secondTarget, sampleRecorder: false)
        let firstResult = firstSampler.collect(seconds: 0, applicationPIDs: appPIDs, snapshot: snapshot)
        let secondResult = secondSampler.collect(seconds: 0, applicationPIDs: appPIDs, snapshot: snapshot)

        let firstFrame = try #require(firstResult.frame)
        let secondFrame = try #require(secondResult.frame)
        #expect(firstFrame.recorderFootprintBytes != nil)
        #expect(secondFrame.recorderFootprintBytes == nil)
        #expect((firstFrame.mainFootprintBytes ?? 0) > 0)
        #expect((secondFrame.mainFootprintBytes ?? 0) > 0)

        var recA = Recording(target: .init(name: "AppA", bundleIdentifier: "dev.a", bundlePath: "/A.app", process: firstTarget),
                             startedAt: Date(timeIntervalSince1970: 0))
        var recB = Recording(target: .init(name: "=AppB", bundleIdentifier: "dev.b", bundlePath: "/B.app", process: secondTarget),
                             startedAt: Date(timeIntervalSince1970: 0))
        recA.append(Frame(seconds: 1, processes: firstFrame.processes, expected: 1, complete: true,
                          unknownWebKitCount: 0, hasCoalitionEvidence: false, cpuPercent: 12.5,
                          recorder: nil, recorderCPUPercent: nil))
        recB.append(Frame(seconds: 1, processes: secondFrame.processes, expected: 1, complete: true,
                          unknownWebKitCount: 0, hasCoalitionEvidence: false, cpuPercent: 34.0,
                          recorder: nil, recorderCPUPercent: nil))
        #expect(recA.peakCPU == 12.5)
        #expect(recB.peakCPU == 34.0)

        let csv = String(decoding: Recording.comparisonCSV([recA, recB]), as: UTF8.self)
        #expect(csv.contains("seconds,app,pid,footprint_bytes,rss_bytes,cpu_percent"))
        #expect(csv.contains("\"AppA\""))
        #expect(csv.contains("\"'=AppB\""))
        #expect(csv.contains("12.500"))
        #expect(csv.contains("34.000"))
    }
}

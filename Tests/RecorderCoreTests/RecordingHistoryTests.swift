import Foundation
import Testing
@testable import RecorderCore

struct RecordingHistoryTests {
    @Test func savesReopensAndRemovesOnlyTheSelectedSession() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = UUID()
        let second = UUID()
        let store = RecordingHistory(directory: directory)
        try await store.save(sample(name: "First", at: 100), id: first)
        try await store.save(sample(name: "Second", at: 101), id: second)

        let reopened = RecordingHistory(directory: directory)
        let snapshot = try await reopened.list()
        #expect(snapshot.entries.map(\.id) == [second, first])
        #expect(snapshot.entries.map(\.duration) == [4, 4])
        #expect(snapshot.entries.allSatisfy { $0.peakFootprint == 50_000 && $0.storedBytes > 0 })
        let recording = try await reopened.load(first)
        #expect(recording.frames.count == 1)
        #expect(recording.target.name == "First")
        #expect(recording.events.map(\.label) == ["打开页面", "停止录制"])
        #expect(String(decoding: recording.csv(), as: UTF8.self).contains("打开页面"))

        let removal = try await reopened.remove([first])
        #expect(removal.removed == [first])
        #expect(removal.failed.isEmpty)
        #expect(try await reopened.list().identifiers == [second])
        #expect(FileManager.default.fileExists(atPath: entry(second, in: directory).path))
    }

    @Test func corruptSessionCanBeClearedWithoutFollowingOtherPaths() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let external = directory.appendingPathComponent("unrelated", isDirectory: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: false)
        let marker = external.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: marker)

        let store = RecordingHistory(directory: directory)
        let damaged = UUID()
        let linked = UUID()
        try await store.save(sample(name: "Damaged", at: 100), id: damaged)
        let body = entry(damaged, in: directory).appendingPathComponent("recording.json")
        try Data("corrupt".utf8).write(to: body)
        try FileManager.default.createSymbolicLink(at: entry(linked, in: directory), withDestinationURL: external)

        let snapshot = try await store.list()
        #expect(snapshot.entries.isEmpty)
        #expect(snapshot.unreadable == [damaged])
        await #expect(throws: (any Error).self) { try await store.load(damaged) }
        let removal = try await store.remove(snapshot.identifiers.union([linked]))
        #expect(removal.removed == [damaged])
        #expect(removal.failed == [linked])
        #expect(FileManager.default.fileExists(atPath: marker.path))
        #expect(try await store.list().identifiers.isEmpty)
    }

    @Test func failedReplacementDoesNotOverwriteExistingSession() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RecordingHistory(directory: directory)
        let id = UUID()
        try await store.save(sample(name: "Original", at: 100), id: id)
        await #expect(throws: (any Error).self) { try await store.save(sample(name: "Replacement", at: 101), id: id) }
        #expect(try await store.load(id).target.name == "Original")
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(files == ["\(id).recording"])
    }

    private func sample(name: String, at seconds: Double) -> Recording {
        let process = TrackedProcess(key: .init(pid: 42, uid: 501, startedSeconds: 50),
                                     executable: "/Fixture.app/Contents/MacOS/Fixture", role: .main,
                                     attribution: .selectedApp)
        let target = AppTarget(name: name, bundleIdentifier: "local.fixture", bundlePath: "/Fixture.app", process: process)
        let sample = ProcessSample(process: process, footprintBytes: 50_000, rssBytes: 30_000, cpuSeconds: 0)
        var recording = Recording(target: target, startedAt: Date(timeIntervalSince1970: seconds))
        recording.append(Frame(seconds: 2, processes: [sample], expected: 1, complete: true,
                               unknownWebKitCount: 0, hasCoalitionEvidence: false, cpuPercent: nil,
                               recorder: nil, recorderCPUPercent: nil))
        recording.events = [.init(seconds: 1, kind: .stage, label: "打开页面"),
                            .init(seconds: 4, kind: .stopped, label: "停止录制")]
        recording.endSeconds = 4
        return recording
    }

    private func makeDirectory() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("mibivu-tests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        return path
    }

    private func entry(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("\(id).recording", isDirectory: true)
    }
}

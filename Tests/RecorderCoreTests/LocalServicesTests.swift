import Foundation
import Testing
@testable import RecorderCore

struct LocalServicesTests {
    @Test func groupsByPortAndProcess() {
        let rows = LocalServices.parse("""
        p21
        cnode
        f10
        n*:8080
        n[::1]:8080
        n127.0.0.1:3000
        p22
        cOther App
        n*:3000
        n*:65536
        p0
        cinvalid
        n*:8000
        """)
        #expect(rows.map(\.port) == [3000, 3000, 8080])
        #expect(rows.map(\.name) == ["node", "Other App", "node"])
        #expect(rows.map(\.pid) == [21, 22, 21])
    }

    @Test func containerList() {
        let id = String(repeating: "a", count: 64)
        let rows = LocalServices.parseContainers("warning\n\(id)\tweb\trunning\n-bad\tx\texited",
                                                 executable: "docker", host: "unix:///var/run/docker.sock")
        #expect(rows.map(\.id) == [id])
        #expect(rows.first?.state == "running")
        #expect(rows.first?.name == "web")
    }

    @Test func stopTemporaryListener() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        process.arguments = ["-l", "127.0.0.1", String(Int.random(in: 49152...65535))]
        process.standardInput = Pipe()
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let pid = process.processIdentifier
        try await Task.sleep(for: .milliseconds(150))
        let row = try #require(try LocalServices.listeners().first { $0.pid == pid })
        #expect(row.canStop)
        try row.stop(force: false)
        for _ in 0..<20 where process.isRunning {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!process.isRunning)
        #expect(throws: (any Error).self) { try row.stop(force: true) }
    }
}

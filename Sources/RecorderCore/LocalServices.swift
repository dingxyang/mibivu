import Darwin
import DarwinSampling
import Foundation

public struct Listener: Hashable, Sendable {
    public let pid: Int32
    public let name: String
    public let port: UInt16
    fileprivate let key: ProcessKey?

    public var canStop: Bool {
        pid > 1 && pid != getpid() && key?.uid == getuid()
    }

    public func stop(force: Bool) throws {
        guard canStop, try LocalServices.listeners().contains(self),
              LocalServices.identity(pid) == key else {
            throw ServiceError("进程或端口已变化，请刷新后重试。")
        }
        guard kill(pid, force ? SIGKILL : SIGTERM) == 0 else {
            throw ServiceError("无法结束进程：\(String(cString: strerror(errno)))")
        }
    }
}

private struct ServiceError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

public enum LocalServices {
    static func identity(_ pid: Int32) -> ProcessKey? {
        var info = MBProcess()
        return mb_process(pid, &info) ? ProcessKey(info) : nil
    }

    static func parse(_ output: String) -> [Listener] {
        var rows = Set<Listener>()
        var pid: Int32?
        var name = ""
        var key: ProcessKey?
        for line in output.split(separator: "\n") {
            let value = line.dropFirst()
            switch line.first {
            case "p":
                pid = Int32(value)
                key = pid.flatMap(identity)
                name = ""
            case "c": name = String(value)
            case "n":
                guard let pid, pid > 0, !name.isEmpty, let separator = value.lastIndex(of: ":"),
                      let port = UInt16(value[value.index(after: separator)...]), port > 0 else { continue }
                rows.insert(Listener(pid: pid, name: name, port: port, key: key))
            default: continue
            }
        }
        return rows.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    public static func listeners() throws -> [Listener] {
        try parse(run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"], emptyAllowed: true))
    }

    public struct Container: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let state: String
        let executable: String
        let host: String

        public func toggle() throws {
            _ = try run(executable, ["--host", host, state == "running" ? "stop" : "start", id], timeout: 30)
        }
    }

    public static func containers() throws -> [Container] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = ["/opt/homebrew/bin", "/usr/local/bin", home + "/.docker/bin",
                     "/Applications/Docker.app/Contents/Resources/bin"]
        guard let cli = paths.map({ $0 + "/docker" }).first(where: FileManager.default.isExecutableFile) else {
            throw ServiceError("未找到 Docker CLI")
        }
        let host = try run(cli, ["context", "inspect", "--format", "{{.Endpoints.docker.Host}}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard host.hasPrefix("unix:///") else { throw ServiceError("仅支持本机 Docker 套接字") }
        let output = try run(cli, ["--host", host, "ps", "-a", "--no-trunc", "--format", "{{.ID}}\t{{.Names}}\t{{.State}}"])
        return parseContainers(output, executable: cli, host: host)
    }

    static func parseContainers(_ output: String, executable: String, host: String) -> [Container] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t").map(String.init)
            guard fields.count == 3, fields[0].count == 64, fields[0].allSatisfy(\.isHexDigit) else { return nil }
            return Container(id: fields[0], name: fields[1], state: fields[2], executable: executable, host: host)
        }
    }

    private static func run(_ path: String, _ arguments: [String], timeout: Double = 5,
                            emptyAllowed: Bool = false) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        if arguments.first == "--host" {
            environment.removeValue(forKey: "DOCKER_CONTEXT")
            environment.removeValue(forKey: "DOCKER_HOST")
        }
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if process.isRunning { process.terminate() }
        }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 ||
                (emptyAllowed && process.terminationStatus == 1 && output.isEmpty) else {
            throw ServiceError(output.isEmpty ? "命令超时或执行失败" : String(output.prefix(240)))
        }
        return output
    }
}

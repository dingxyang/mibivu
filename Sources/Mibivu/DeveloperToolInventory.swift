import Darwin
import Foundation

struct DeveloperToolEntry: Sendable {
    let name: String
    let version: String
    let relationship: String
    let path: String
}

enum DeveloperToolInventory {
    static func scan() -> [DeveloperToolEntry] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let env = ProcessInfo.processInfo.environment
        let mise = env["MISE_DATA_DIR"] ?? (env["XDG_DATA_HOME"] ?? home + "/.local/share") + "/mise"
        let nvm = env["NVM_DIR"] ?? home + "/.nvm"
        let cargo = env["CARGO_HOME"] ?? home + "/.cargo"
        let pathDirs = (env["PATH"] ?? "").components(separatedBy: ":").filter { $0.hasPrefix("/") }
        let common = pathDirs + [home + "/.local/bin", cargo + "/bin", "/opt/homebrew/bin",
                                 "/usr/local/bin", "/usr/local/go/bin", "/usr/bin"]
        var rows: [DeveloperToolEntry] = []

        func installedBins(_ root: String) -> [String] {
            let names = (try? fm.contentsOfDirectory(atPath: root)) ?? []
            return names.sorted().compactMap { name in
                let directory = root + "/" + name
                guard (try? fm.attributesOfItem(atPath: directory)[.type]) as? FileAttributeType == .typeDirectory else { return nil }
                return directory + "/bin"
            }
        }

        let specs = [
            ("mise", ["mise"], "mise", "版本管理器"),
            ("nvm", ["nvm"], "nvm", "Node.js 版本管理器"),
            ("Node.js", ["node"], "node", "JavaScript 运行时"),
            ("npm", ["npm"], "node", "Node.js 包管理器"),
            ("Go", ["go"], "go", "Go 工具链"),
            ("Rust", ["rustc"], "rust", "Rust 编译器"),
            ("Cargo", ["cargo"], "rust", "Rust 包管理器"),
            ("rustup", ["rustup"], "rustup", "Rust 工具链管理器"),
            ("Python", ["python3", "python"], "python", "Python 解释器")
        ]
        for (name, commands, family, role) in specs {
            if Task.isCancelled { break }
            var seen = Set<String>()
            var dirs = installedBins(mise + "/installs/" + family)
            if family == "node" { dirs += installedBins(nvm + "/versions/node") }
            for dir in dirs + common {
                if Task.isCancelled { break }
                for command in commands {
                    let path = dir + "/" + command
                    guard fm.isExecutableFile(atPath: path) else { continue }
                    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
                    // Inspect mise installations directly instead of invoking a project-dependent shim.
                    guard !path.hasPrefix(mise + "/shims/"), seen.insert(resolved).inserted else { continue }
                    let owner: String
                    if resolved.hasPrefix(mise + "/installs/") { owner = "mise" }
                    else if resolved.hasPrefix(nvm + "/versions/node/") { owner = "nvm" }
                    else if resolved.contains("/Cellar/") { owner = "Homebrew" }
                    else if resolved == cargo + "/bin/rustup", command != "rustup" { owner = "rustup" }
                    else { owner = "" }
                    let args = command == "go" ? ["version"] : ["--version"]
                    let version = probe(path, args, pathDirs: [dir] + common)
                    rows.append(.init(name: name, version: version, relationship: owner.isEmpty ? role : owner + " · " + role, path: path))
                }
            }
            // nvm is normally a shell function provided by nvm.sh.
            if name == "nvm", seen.isEmpty,
               let script = [nvm, "/opt/homebrew/opt/nvm", "/usr/local/opt/nvm"]
                .map({ $0 + "/nvm.sh" }).first(where: fm.isReadableFile(atPath:)) {
                let version = probe("/bin/bash", ["--noprofile", "--norc", "-c",
                    "source \"$1\" --no-use && nvm --version", "nvm", script], pathDirs: common)
                rows.append(.init(name: name, version: version, relationship: role, path: script))
            } else if seen.isEmpty {
                rows.append(.init(name: name, version: "未检测到", relationship: role, path: "—"))
            }
        }
        return rows
    }

    private static func probe(_ path: String, _ arguments: [String], pathDirs: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = pathDirs.joined(separator: ":")
        env["GOTOOLCHAIN"] = "local"
        env["RUSTUP_AUTO_INSTALL"] = "0"
        env.removeValue(forKey: "BASH_ENV")
        env.removeValue(forKey: "NODE_OPTIONS")
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "无法启动" }
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while process.isRunning {
            if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline {
                kill(process.processIdentifier, SIGKILL)
                return "查询超时"
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        guard process.terminationStatus == 0 else { return "查询失败" }
        let handle = pipe.fileHandleForReading
        _ = fcntl(handle.fileDescriptor, F_SETFL, O_NONBLOCK)
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = read(handle.fileDescriptor, &bytes, bytes.count)
        guard count > 0, let first = String(decoding: bytes.prefix(count), as: UTF8.self)
            .split(whereSeparator: \.isNewline).first else { return "未返回版本" }
        return String(first)
    }
}

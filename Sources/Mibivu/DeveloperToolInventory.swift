import Darwin
import Foundation

struct DeveloperToolEntry: Sendable, Equatable, Codable {
    let name: String
    let version: String
    let relationship: String
    let path: String
}

enum DeveloperToolInventory {
    private struct ToolSpec {
        let name: String
        let commands: [String]
        let miseFamilies: [String]
        let includeNvmNode: Bool
        let extraDirs: [String]
        let skipCommon: Bool
        let role: String

        init(
            name: String,
            commands: [String],
            miseFamilies: [String] = [],
            includeNvmNode: Bool = false,
            extraDirs: [String] = [],
            skipCommon: Bool = false,
            role: String
        ) {
            self.name = name
            self.commands = commands
            self.miseFamilies = miseFamilies
            self.includeNvmNode = includeNvmNode
            self.extraDirs = extraDirs
            self.skipCommon = skipCommon
            self.role = role
        }
    }

    private enum PendingRow: Sendable {
        case missing(DeveloperToolEntry)
        case probe(
            name: String,
            relationship: String,
            displayPath: String,
            execPath: String,
            arguments: [String],
            pathDirs: [String],
            extraEnv: [String: String]
        )
    }

    static func scan() async -> [DeveloperToolEntry] {
        let pending = discoverCandidates()
        guard !pending.isEmpty else { return [] }
        var results = [DeveloperToolEntry?](repeating: nil, count: pending.count)
        let maxConcurrency = 6

        await withTaskGroup(of: (Int, DeveloperToolEntry).self) { group in
            var nextIndex = 0
            func enqueueNext() {
                while nextIndex < pending.count {
                    let idx = nextIndex
                    nextIndex += 1
                    switch pending[idx] {
                    case .missing(let entry):
                        results[idx] = entry
                    case .probe(let name, let relationship, let displayPath, let execPath, let arguments, let pathDirs, let extraEnv):
                        group.addTask {
                            let version = await probe(execPath, arguments, pathDirs: pathDirs, extraEnv: extraEnv)
                            return (idx, DeveloperToolEntry(name: name, version: version, relationship: relationship, path: displayPath))
                        }
                        return
                    }
                }
            }
            for _ in 0..<maxConcurrency {
                enqueueNext()
            }
            while let (idx, entry) = await group.next() {
                results[idx] = entry
                if !Task.isCancelled {
                    enqueueNext()
                }
            }
        }
        return results.compactMap { $0 }
    }

    private static func discoverCandidates() -> [PendingRow] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let env = ProcessInfo.processInfo.environment
        let mise = env["MISE_DATA_DIR"] ?? (env["XDG_DATA_HOME"] ?? home + "/.local/share") + "/mise"
        let nvm = env["NVM_DIR"] ?? home + "/.nvm"
        let cargo = env["CARGO_HOME"] ?? home + "/.cargo"
        let bun = env["BUN_INSTALL"] ?? home + "/.bun"
        let pnpm = env["PNPM_HOME"] ?? home + "/Library/pnpm"
        let sdkman = env["SDKMAN_DIR"] ?? home + "/.sdkman"
        let rbenv = env["RBENV_ROOT"] ?? home + "/.rbenv"
        let jenv = env["JENV_ROOT"] ?? home + "/.jenv"
        let asdf = env["ASDF_DATA_DIR"] ?? home + "/.asdf"
        let fvm = env["FVM_CACHE_PATH"] ?? env["FVM_HOME"] ?? home + "/fvm"

        let pathDirs = (env["PATH"] ?? "").components(separatedBy: ":").filter { $0.hasPrefix("/") }
        let common = pathDirs + [
            home + "/.local/bin",
            home + "/.npm-global/bin",
            bun + "/bin",
            pnpm,
            cargo + "/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/local/go/bin",
            "/usr/bin"
        ]

        func isDirectory(_ path: String) -> Bool {
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }

        func installedBins(_ root: String) -> [String] {
            let names = (try? fm.contentsOfDirectory(atPath: root)) ?? []
            return names.sorted().compactMap { name in
                guard name != "current", name != "default" else { return nil }
                let bin = root + "/" + name + "/bin"
                return isDirectory(bin) ? bin : nil
            }
        }

        func installedJVMBins(_ root: String) -> [String] {
            let names = (try? fm.contentsOfDirectory(atPath: root)) ?? []
            return names.sorted().compactMap { name in
                let bin = root + "/" + name + "/Contents/Home/bin"
                return isDirectory(bin) ? bin : nil
            }
        }

        func homebrewOpenJDKBins(_ optRoot: String) -> [String] {
            let names = (try? fm.contentsOfDirectory(atPath: optRoot)) ?? []
            return names.sorted().compactMap { name in
                guard name == "openjdk" || name.hasPrefix("openjdk@") else { return nil }
                let bin = optRoot + "/" + name + "/bin"
                return isDirectory(bin) ? bin : nil
            }
        }

        let activeDeveloperDir: String? = {
            if let dir = env["DEVELOPER_DIR"], !dir.isEmpty {
                return URL(fileURLWithPath: dir).resolvingSymlinksInPath().standardizedFileURL.path
            }
            if let link = try? fm.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link") {
                return URL(fileURLWithPath: link).resolvingSymlinksInPath().standardizedFileURL.path
            }
            return nil
        }()

        let xcodeBins: [String] = {
            var bins: [String] = []
            if let activeDeveloperDir, activeDeveloperDir.contains(".app/Contents/Developer") {
                bins.append(activeDeveloperDir + "/usr/bin")
            }
            for appRoot in ["/Applications", home + "/Applications"] {
                let names = (try? fm.contentsOfDirectory(atPath: appRoot)) ?? []
                for name in names.sorted() where name.hasPrefix("Xcode") && name.hasSuffix(".app") {
                    let bin = appRoot + "/" + name + "/Contents/Developer/usr/bin"
                    if isDirectory(bin) { bins.append(bin) }
                }
            }
            return bins
        }()

        let javaDirs: [String] = {
            var bins: [String] = []
            if let javaHome = env["JAVA_HOME"], !javaHome.isEmpty {
                bins.append(javaHome + "/bin")
            }
            bins += installedBins(sdkman + "/candidates/java")
            bins += installedBins(asdf + "/installs/java")
            bins += installedJVMBins("/Library/Java/JavaVirtualMachines")
            bins += installedJVMBins(home + "/Library/Java/JavaVirtualMachines")
            bins += homebrewOpenJDKBins("/opt/homebrew/opt")
            bins += homebrewOpenJDKBins("/usr/local/opt")
            bins += [
                "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin",
                "/Applications/Android Studio Preview.app/Contents/jbr/Contents/Home/bin",
                home + "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin",
                home + "/Applications/Android Studio Preview.app/Contents/jbr/Contents/Home/bin"
            ]
            return bins
        }()

        let androidRoots = [
            env["ANDROID_HOME"],
            env["ANDROID_SDK_ROOT"],
            home + "/Library/Android/sdk",
            "/opt/homebrew/share/android-commandlinetools",
            "/usr/local/share/android-commandlinetools",
            "/usr/local/share/android-sdk",
            "/Library/Android/sdk"
        ].compactMap { $0 }.filter { !$0.isEmpty }

        let adbDirs = androidRoots.map { $0 + "/platform-tools" }
        let sdkManagerDirs = androidRoots.flatMap { root -> [String] in
            var dirs = [root + "/cmdline-tools/latest/bin"]
            dirs += installedBins(root + "/cmdline-tools")
            dirs.append(root + "/tools/bin")
            return dirs
        }

        let rubyGemBins = installedBins(rbenv + "/versions")
            + installedBins(asdf + "/installs/ruby")
            + installedBins(home + "/.rvm/gems")
            + installedBins(home + "/.gem/ruby")
            + installedBins("/opt/homebrew/lib/ruby/gems")
            + installedBins("/usr/local/lib/ruby/gems")
            + installedBins("/Library/Ruby/Gems")

        let flutterDirs: [String] = {
            var bins: [String] = []
            if let flutterRoot = env["FLUTTER_ROOT"], !flutterRoot.isEmpty {
                bins.append(flutterRoot + "/bin")
            }
            bins += installedBins(fvm + "/versions")
            bins += installedBins(home + "/.fvm/versions")
            bins += installedBins(asdf + "/installs/flutter")
            bins += [
                home + "/development/flutter/bin",
                home + "/Developer/flutter/bin",
                home + "/flutter/bin",
                "/opt/homebrew/share/flutter/bin",
                "/usr/local/share/flutter/bin"
            ]
            return bins
        }()

        let dartDirs = installedBins(asdf + "/installs/dart") + flutterDirs

        let miseNodeBins = installedBins(mise + "/installs/node")
        let nvmNodeBins = installedBins(nvm + "/versions/node")
        let fallbackNodeBins = Array((miseNodeBins + nvmNodeBins).reversed())

        let specs: [ToolSpec] = [
            .init(name: "mise", commands: ["mise"], miseFamilies: ["mise"], role: "版本管理器"),
            .init(name: "nvm", commands: ["nvm"], miseFamilies: ["nvm"], role: "Node.js 版本管理器"),
            .init(name: "Node.js", commands: ["node"], miseFamilies: ["node"], includeNvmNode: true, role: "JavaScript 运行时"),
            .init(name: "npm", commands: ["npm"], miseFamilies: ["node"], includeNvmNode: true, role: "Node.js 包管理器"),
            .init(name: "Go", commands: ["go"], miseFamilies: ["go"], role: "Go 工具链"),
            .init(name: "Rust", commands: ["rustc"], miseFamilies: ["rust"], role: "Rust 编译器"),
            .init(name: "Cargo", commands: ["cargo"], miseFamilies: ["rust"], role: "Rust 包管理器"),
            .init(name: "rustup", commands: ["rustup"], miseFamilies: ["rustup"], role: "Rust 工具链管理器"),
            .init(name: "Python", commands: ["python3", "python"], miseFamilies: ["python"], role: "Python 解释器"),
            .init(name: "Java", commands: ["java"], miseFamilies: ["java"], extraDirs: javaDirs, role: "Java 运行时 / JDK"),
            .init(
                name: "Gradle",
                commands: ["gradle"],
                miseFamilies: ["gradle"],
                extraDirs: installedBins(sdkman + "/candidates/gradle") + installedBins(asdf + "/installs/gradle"),
                role: "Java / Android 构建工具"
            ),
            .init(name: "Xcode", commands: ["xcodebuild"], extraDirs: xcodeBins, skipCommon: true, role: "iOS / macOS 开发工具链"),
            .init(name: "CocoaPods", commands: ["pod"], miseFamilies: ["ruby"], extraDirs: rubyGemBins, role: "iOS 依赖管理器"),
            .init(name: "adb", commands: ["adb"], extraDirs: adbDirs, role: "Android 调试桥"),
            .init(name: "sdkmanager", commands: ["sdkmanager"], extraDirs: sdkManagerDirs, role: "Android SDK 命令行工具"),
            .init(name: "Flutter", commands: ["flutter"], miseFamilies: ["flutter"], extraDirs: flutterDirs, role: "跨平台移动开发框架"),
            .init(name: "Dart", commands: ["dart"], miseFamilies: ["dart"], extraDirs: dartDirs, role: "Dart SDK"),
            .init(name: "Watchman", commands: ["watchman"], role: "React Native 文件监听"),
            .init(
                name: "codex",
                commands: ["codex"],
                miseFamilies: ["codex", "npm-openai-codex", "npm-@openai-codex", "node"],
                includeNvmNode: true,
                extraDirs: [
                    home + "/.codex/bin",
                    "/Applications/Codex.app/Contents/Resources",
                    home + "/Applications/Codex.app/Contents/Resources"
                ],
                role: "Codex CLI"
            ),
            .init(
                name: "claude",
                commands: ["claude"],
                miseFamilies: ["claude", "claude-code", "npm-anthropic-ai-claude-code", "npm-@anthropic-ai-claude-code", "node"],
                includeNvmNode: true,
                extraDirs: [
                    home + "/.claude/local",
                    home + "/.claude/bin"
                ],
                role: "Claude Code CLI"
            ),
            .init(
                name: "agy",
                commands: ["agy"],
                miseFamilies: ["agy", "node"],
                includeNvmNode: true,
                extraDirs: [
                    home + "/.antigravity/bin",
                    "/Applications/Antigravity.app/Contents/Resources/app/bin",
                    home + "/Applications/Antigravity.app/Contents/Resources/app/bin"
                ],
                role: "Antigravity CLI"
            )
        ]

        var rows: [PendingRow] = []
        var detectedJavaHome: String? = env["JAVA_HOME"]

        for spec in specs {
            if Task.isCancelled { break }
            var seen = Set<String>()
            var dirs = spec.miseFamilies.flatMap { family in
                family == "node" ? miseNodeBins : installedBins(mise + "/installs/" + family)
            }
            if spec.includeNvmNode { dirs += nvmNodeBins }
            let searchDirs: [String]
            if spec.skipCommon {
                searchDirs = dirs + spec.extraDirs
            } else if spec.name == "Java" {
                // Scan explicit JDK bundles before PATH so /usr/bin/java system stub is never chosen.
                searchDirs = dirs + spec.extraDirs + common
            } else {
                searchDirs = dirs + common + spec.extraDirs
            }

            for dir in searchDirs {
                if Task.isCancelled { break }
                for command in spec.commands {
                    let path = dir + "/" + command
                    guard fm.isExecutableFile(atPath: path) else { continue }
                    let isShim = path.hasPrefix(mise + "/shims/")
                        || path.hasPrefix(rbenv + "/shims/")
                        || path.hasPrefix(asdf + "/shims/")
                        || path.hasPrefix(jenv + "/shims/")
                    let isSystemStub = (command == "java" && path == "/usr/bin/java")
                        || (command == "xcodebuild" && path == "/usr/bin/xcodebuild")
                    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
                    guard !isShim, !isSystemStub, seen.insert(resolved).inserted else { continue }

                    if spec.name == "Java", detectedJavaHome == nil {
                        detectedJavaHome = URL(fileURLWithPath: resolved)
                            .deletingLastPathComponent()
                            .deletingLastPathComponent()
                            .path
                    }

                    let owner: String
                    if spec.name == "Xcode" {
                        if let activeDeveloperDir, resolved.hasPrefix(activeDeveloperDir + "/") {
                            owner = "当前激活"
                        } else {
                            owner = ""
                        }
                    } else if resolved.hasPrefix(mise + "/installs/") { owner = "mise" }
                    else if resolved.hasPrefix(nvm + "/versions/node/") { owner = "nvm" }
                    else if resolved.hasPrefix(sdkman + "/candidates/") { owner = "SDKMAN" }
                    else if resolved.hasPrefix(fvm + "/versions/") || resolved.hasPrefix(home + "/.fvm/versions/") { owner = "FVM" }
                    else if resolved.hasPrefix(rbenv + "/versions/") { owner = "rbenv" }
                    else if resolved.hasPrefix(home + "/.rvm/") { owner = "RVM" }
                    else if resolved.hasPrefix(asdf + "/installs/") { owner = "asdf" }
                    else if resolved.contains("/Cellar/") || resolved.contains("/Caskroom/")
                        || resolved.hasPrefix("/opt/homebrew/share/") || resolved.hasPrefix("/usr/local/share/flutter/") {
                        owner = "Homebrew"
                    }
                    else if resolved == cargo + "/bin/rustup", command != "rustup" { owner = "rustup" }
                    else if resolved.hasPrefix(bun + "/") { owner = "Bun" }
                    else if resolved.hasPrefix(pnpm + "/") { owner = "pnpm" }
                    else if resolved.contains("/Android Studio") && resolved.contains(".app/") { owner = "Android Studio" }
                    else if resolved.contains("/Android/sdk/") || androidRoots.contains(where: { resolved.hasPrefix($0 + "/") }) { owner = "Android SDK" }
                    else if resolved.contains("/gems/") || resolved.contains("/Ruby/Gems/") || resolved.hasPrefix(home + "/.gem/") { owner = "RubyGems" }
                    else if command == "dart" && resolved.contains("/flutter/bin/") { owner = "Flutter" }
                    else if resolved.contains("/Antigravity.app/") { owner = "Antigravity.app" }
                    else if resolved.contains("/Codex.app/") { owner = "Codex.app" }
                    else if resolved.contains("/node_modules/"), command != "npm" { owner = "npm" }
                    else { owner = "" }

                    let args: [String]
                    switch command {
                    case "go": args = ["version"]
                    case "java", "xcodebuild": args = ["-version"]
                    default: args = ["--version"]
                    }

                    var extraEnv: [String: String] = [:]
                    var toolPathDirs = [dir] + common + fallbackNodeBins
                    if command == "xcodebuild" {
                        let devDir = URL(fileURLWithPath: resolved)
                            .deletingLastPathComponent()
                            .deletingLastPathComponent()
                            .path
                        extraEnv["DEVELOPER_DIR"] = devDir
                    }
                    if let detectedJavaHome, env["JAVA_HOME"] == nil {
                        extraEnv["JAVA_HOME"] = detectedJavaHome
                        toolPathDirs.insert(detectedJavaHome + "/bin", at: 1)
                    }

                    rows.append(.probe(
                        name: spec.name,
                        relationship: owner.isEmpty ? spec.role : owner + " · " + spec.role,
                        displayPath: path,
                        execPath: path,
                        arguments: args,
                        pathDirs: toolPathDirs,
                        extraEnv: extraEnv
                    ))
                }
            }

            // nvm is normally a shell function provided by nvm.sh.
            if spec.name == "nvm", seen.isEmpty,
               let script = [nvm, "/opt/homebrew/opt/nvm", "/usr/local/opt/nvm"]
                .map({ $0 + "/nvm.sh" }).first(where: fm.isReadableFile(atPath:)) {
                rows.append(.probe(
                    name: spec.name,
                    relationship: spec.role,
                    displayPath: script,
                    execPath: "/bin/bash",
                    arguments: ["--noprofile", "--norc", "-c", "source \"$1\" --no-use && nvm --version", "nvm", script],
                    pathDirs: common,
                    extraEnv: [:]
                ))
            } else if seen.isEmpty {
                rows.append(.missing(.init(name: spec.name, version: "未检测到", relationship: spec.role, path: "—")))
            }
        }

        return rows
    }

    private static func probe(
        _ path: String,
        _ arguments: [String],
        pathDirs: [String],
        extraEnv: [String: String]
    ) async -> String {
        if Task.isCancelled { return "已取消" }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = pathDirs.joined(separator: ":")
        env["GOTOOLCHAIN"] = "local"
        env["RUSTUP_AUTO_INSTALL"] = "0"
        env["DISABLE_AUTOUPDATER"] = "1"
        env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        env["FLUTTER_SUPPRESS_ANALYTICS"] = "true"
        env["CI"] = "true"
        env["NO_COLOR"] = "1"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        if env["LC_ALL"] == nil { env["LC_ALL"] = "en_US.UTF-8" }
        env.removeValue(forKey: "BASH_ENV")
        env.removeValue(forKey: "NODE_OPTIONS")
        env.removeValue(forKey: "JAVA_TOOL_OPTIONS")
        env.removeValue(forKey: "_JAVA_OPTIONS")
        env.removeValue(forKey: "JDK_JAVA_OPTIONS")
        env.removeValue(forKey: "VSCODE_IPC_HOOK_CLI")
        env.removeValue(forKey: "CLAUDECODE")
        for (key, value) in extraEnv {
            env[key] = value
        }
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading
        defer {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            try? outHandle.close()
            try? errHandle.close()
        }
        do { try process.run() } catch { return "无法启动" }

        let outFD = outHandle.fileDescriptor
        let errFD = errHandle.fileDescriptor
        _ = fcntl(outFD, F_SETFL, O_NONBLOCK)
        _ = fcntl(errFD, F_SETFL, O_NONBLOCK)
        var outBytes: [UInt8] = []
        var errBytes: [UInt8] = []
        var scratch = [UInt8](repeating: 0, count: 4096)

        func drain(_ fd: Int32, into buffer: inout [UInt8]) {
            while true {
                let count = scratch.withUnsafeMutableBytes { ptr -> Int in
                    guard let base = ptr.baseAddress else { return -1 }
                    return Darwin.read(fd, base, ptr.count)
                }
                if count <= 0 { break }
                let remaining = 4096 - buffer.count
                if remaining > 0 {
                    buffer.append(contentsOf: scratch.prefix(min(count, remaining)))
                }
            }
        }

        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while process.isRunning {
            drain(outFD, into: &outBytes)
            drain(errFD, into: &errBytes)
            if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline {
                kill(process.processIdentifier, SIGKILL)
                return "查询超时"
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        drain(outFD, into: &outBytes)
        drain(errFD, into: &errBytes)
        guard process.terminationStatus == 0 else { return "查询失败" }
        if let line = firstVersionLine(from: outBytes) ?? firstVersionLine(from: errBytes) {
            return line
        }
        return "未返回版本"
    }

    private static func firstVersionLine(from bytes: [UInt8]) -> String? {
        guard !bytes.isEmpty else { return nil }
        return String(decoding: bytes, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { line in
                !line.isEmpty && !line.allSatisfy { $0 == "-" || $0 == "=" }
            }
    }
}

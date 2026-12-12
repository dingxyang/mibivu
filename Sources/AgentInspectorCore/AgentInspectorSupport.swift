import Darwin
import DarwinSampling
import DiskCore
import Foundation

public struct AgentStorageSpec: Sendable {
    public let name: String
    public let description: String
    public let relativePath: String
    public let safety: AgentStorageSafety

    public init(name: String, description: String, relativePath: String, safety: AgentStorageSafety) {
        self.name = name
        self.description = description
        self.relativePath = relativePath
        self.safety = safety
    }
}

public enum AgentInspectorActions {
    /// Safely moves selected Agent storage items to Trash via `DiskCore.SafeTrash`.
    public static func cleanStorage(
        items: [AgentStorageItem],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        progress: (@Sendable (Int, Int, AgentStorageItem) -> Void)? = nil
    ) async -> AgentCleanupReport {
        var freedBytes: UInt64 = 0
        var removedCount = 0
        var failures: [AgentCleanupFailure] = []
        let total = items.count
        let protectedRoots: Set<String> = [
            homeDirectory.appendingPathComponent(".claude").standardizedFileURL.path,
            homeDirectory.appendingPathComponent(".codex").standardizedFileURL.path,
            homeDirectory.appendingPathComponent(".gemini").standardizedFileURL.path,
            homeDirectory.appendingPathComponent(".gemini/antigravity").standardizedFileURL.path,
            homeDirectory.appendingPathComponent("Library/Application Support/Claude").standardizedFileURL.path,
            homeDirectory.appendingPathComponent("Library/Application Support/Codex").standardizedFileURL.path,
            homeDirectory.appendingPathComponent("Library/Application Support/Antigravity").standardizedFileURL.path
        ]

        for (index, item) in items.enumerated() {
            if Task.isCancelled { break }
            progress?(index + 1, total, item)
            let standardized = URL(fileURLWithPath: item.path).standardizedFileURL.path
            if protectedRoots.contains(standardized) {
                failures.append(AgentCleanupFailure(item: item, reason: "不允许直接删除 Agent 配置根目录"))
                continue
            }
            do {
                try SafeTrash.remove(path: item.path, permanent: false, homeDirectory: homeDirectory)
                freedBytes &+= item.sizeBytes
                removedCount += 1
            } catch {
                failures.append(AgentCleanupFailure(item: item, reason: error.localizedDescription))
            }
        }
        return AgentCleanupReport(freedBytes: freedBytes, removedCount: removedCount, failures: failures)
    }

    /// Verifies live process UID, executable path, and start timestamp before sending SIGTERM,
    /// preventing accidental termination when a PID has been recycled by the OS.
    public static func terminateProcess(_ process: AgentProcessInfo) -> Bool {
        let pid = process.pid
        guard pid > 1, pid != getpid() else { return false }
        var live = MBProcess()
        guard mb_process(pid, &live), live.uid == getuid() else { return false }

        if let expectedStart = process.startedAt {
            let liveStart = Double(live.start_sec) + Double(live.start_usec) / 1_000_000.0
            if abs(liveStart - expectedStart.timeIntervalSince1970) > 1.0 {
                return false
            }
        }

        if !process.executablePath.isEmpty {
            var pathBuffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            let written = mb_executable(pid, &pathBuffer, UInt32(pathBuffer.count))
            guard written > 0 else { return false }
            let length = min(Int(written), pathBuffer.count)
            let bytes = pathBuffer.prefix(length).prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
            let livePath = String(decoding: bytes, as: UTF8.self)
            guard livePath == process.executablePath else { return false }
        }

        return Darwin.kill(pid, SIGTERM) == 0
    }

    /// Sends SIGTERM to an Agent-related process by PID (prefer `terminateProcess(_:)` when `AgentProcessInfo` is available).
    public static func terminateProcess(pid: Int32) -> Bool {
        guard pid > 1, pid != getpid() else { return false }
        var live = MBProcess()
        guard mb_process(pid, &live), live.uid == getuid() else { return false }
        return Darwin.kill(pid, SIGTERM) == 0
    }
}

enum AgentInspectorSupport {
    static let largeInstructionBytes: UInt64 = 40 * 1_024
    static let storageWarningBytes: UInt64 = 500 * 1_048_576
    static let storageCriticalBytes: UInt64 = 2 * 1_073_741_824
    static let processMemoryWarningBytes: UInt64 = 1_536 * 1_048_576
    static let processMemoryCriticalBytes: UInt64 = 3_072 * 1_048_576
    static let longRunningChildSeconds: TimeInterval = 24 * 3600

    static func sortFindings(_ findings: [AgentFinding]) -> [AgentFinding] {
        findings.sorted { lhs, rhs in
            if lhs.severity != rhs.severity {
                return lhs.severity < rhs.severity
            }
            return lhs.dimension.rawValue < rhs.dimension.rawValue
        }
    }

    // MARK: - Environment Detection

    static func findExecutable(
        named name: String,
        extraCandidates: [String] = [],
        homeDirectory: URL
    ) -> String? {
        let fm = FileManager.default
        let defaultCandidates: [String] = [
            homeDirectory.appendingPathComponent(".local/bin/\(name)").path,
            homeDirectory.appendingPathComponent(".npm-global/bin/\(name)").path,
            homeDirectory.appendingPathComponent(".cargo/bin/\(name)").path,
            homeDirectory.appendingPathComponent(".bun/bin/\(name)").path,
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)"
        ]
        if let hit = (extraCandidates + defaultCandidates).first(where: { fm.isExecutableFile(atPath: $0) }) {
            return hit
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = String(dir) + "/\(name)"
                if fm.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    static func findDesktopApp(
        names: [String],
        applicationsDirectories: [URL]?,
        homeDirectory: URL
    ) -> String? {
        let fm = FileManager.default
        let appDirs = applicationsDirectories ?? [
            URL(fileURLWithPath: "/Applications"),
            homeDirectory.appendingPathComponent("Applications")
        ]
        for dir in appDirs {
            for appName in names {
                let candidate = dir.appendingPathComponent(appName).path
                if fm.fileExists(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    // MARK: - JSON & MCP / Hooks / Components

    static func loadJSONConfigs(
        files: [(label: String, url: URL)],
        agentName: String,
        findings: inout [AgentFinding]
    ) -> [(label: String, url: URL, dict: [String: Any])] {
        let fm = FileManager.default
        var parsed: [(label: String, url: URL, dict: [String: Any])] = []
        for entry in files {
            guard fm.fileExists(atPath: entry.url.path) else { continue }
            do {
                let data = try Data(contentsOf: entry.url)
                let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
                if let dict = obj as? [String: Any] {
                    parsed.append((entry.label, entry.url, dict))
                } else {
                    findings.append(AgentFinding(
                        dimension: .configHealth,
                        severity: .critical,
                        title: "配置文件顶层结构异常：\(entry.label)",
                        detail: "期望 JSON 对象（字典），但读取到其他顶层类型，可能导致 \(agentName) 启动时忽略配置。",
                        suggestion: "检查并修复该 JSON 文件的顶层结构。",
                        path: entry.url.path
                    ))
                }
            } catch {
                findings.append(AgentFinding(
                    dimension: .configHealth,
                    severity: .critical,
                    title: "JSON 语法错误：\(entry.label)",
                    detail: "解析失败：\(error.localizedDescription)",
                    suggestion: "使用编辑器校验 JSON 语法（常见原因：尾随逗号、注释或未闭合引号）。",
                    path: entry.url.path
                ))
            }
        }
        return parsed
    }

    static func auditMCPServers(
        from parsedConfigs: [(label: String, url: URL, dict: [String: Any])],
        homeDirectory: URL,
        findings: inout [AgentFinding],
        components: inout [AgentComponentItem]
    ) {
        var mcpNamesSeen: [String: String] = [:]
        var mcpCount = 0
        var brokenMcpCount = 0

        for config in parsedConfigs {
            guard let servers = config.dict["mcpServers"] as? [String: Any] else { continue }
            for (name, rawServer) in servers.sorted(by: { $0.key < $1.key }) {
                mcpCount += 1
                if let firstSource = mcpNamesSeen[name] {
                    findings.append(AgentFinding(
                        dimension: .configHealth,
                        severity: .warning,
                        title: "重复定义的 MCP Server：\(name)",
                        detail: "同时存在于 \(firstSource) 与 \(config.label)，可能造成工具冲突或覆盖。",
                        suggestion: "保留单一来源定义并移除重复条目。",
                        path: config.url.path
                    ))
                } else {
                    mcpNamesSeen[name] = config.label
                }

                guard let serverDict = rawServer as? [String: Any] else {
                    brokenMcpCount += 1
                    components.append(AgentComponentItem(
                        kind: .mcpServer,
                        name: name,
                        source: config.label,
                        detail: "配置格式不是对象",
                        status: .error,
                        path: config.url.path
                    ))
                    continue
                }

                let urlStr = (serverDict["url"] as? String)
                    ?? (serverDict["serverUrl"] as? String)
                    ?? (serverDict["httpUrl"] as? String)
                if let urlStr {
                    let isValidURL = URL(string: urlStr)?.scheme != nil
                    let status: AgentComponentStatus = isValidURL ? .healthy : .error
                    if !isValidURL {
                        brokenMcpCount += 1
                        findings.append(AgentFinding(
                            dimension: .configHealth,
                            severity: .warning,
                            title: "MCP Server URL 无效：\(name)",
                            detail: "远程地址「\(urlStr)」缺少合法协议头。",
                            suggestion: "确认配置为有效的 http:// 或 https:// 地址。",
                            path: config.url.path
                        ))
                    }
                    components.append(AgentComponentItem(
                        kind: .mcpServer,
                        name: name,
                        source: config.label,
                        detail: "远程端点 \(urlStr)",
                        status: status,
                        path: config.url.path
                    ))
                } else if let command = serverDict["command"] as? String {
                    let exists = commandExists(command, homeDirectory: homeDirectory)
                    let status: AgentComponentStatus = exists ? .healthy : .warning
                    if !exists {
                        brokenMcpCount += 1
                        findings.append(AgentFinding(
                            dimension: .configHealth,
                            severity: .warning,
                            title: "MCP Server 启动命令不可用：\(name)",
                            detail: "未在常见路径找到可执行文件「\(command)」（来源：\(config.label)）。",
                            suggestion: "检查命令路径是否正确，或确认对应的 Node/Python/二进制工具已安装。",
                            path: config.url.path
                        ))
                    }
                    components.append(AgentComponentItem(
                        kind: .mcpServer,
                        name: name,
                        source: config.label,
                        detail: "命令 \(command)",
                        status: status,
                        path: config.url.path
                    ))
                } else {
                    brokenMcpCount += 1
                    findings.append(AgentFinding(
                        dimension: .configHealth,
                        severity: .warning,
                        title: "MCP Server 缺少启动配置：\(name)",
                        detail: "既未配置 command，也未配置 url。",
                        suggestion: "补全 MCP Server 的 command 或 url 字段。",
                        path: config.url.path
                    ))
                    components.append(AgentComponentItem(
                        kind: .mcpServer,
                        name: name,
                        source: config.label,
                        detail: "缺少 command / url",
                        status: .error,
                        path: config.url.path
                    ))
                }
            }
        }

        if mcpCount > 0 && brokenMcpCount == 0 {
            findings.append(AgentFinding(
                dimension: .configHealth,
                severity: .pass,
                title: "MCP Server 配置健康（共 \(mcpCount) 个）",
                detail: "所有已配置的 MCP Server 均具备有效命令或远程端点，且无重复冲突。"
            ))
        }
    }

    static func auditHooks(
        from parsedConfigs: [(label: String, url: URL, dict: [String: Any])],
        agentName: String,
        homeDirectory: URL,
        findings: inout [AgentFinding],
        components: inout [AgentComponentItem]
    ) {
        let fm = FileManager.default
        var hookCount = 0
        for config in parsedConfigs {
            guard let hooks = config.dict["hooks"] as? [String: Any] else { continue }
            for (eventName, rawList) in hooks.sorted(by: { $0.key < $1.key }) {
                let entries = rawList as? [Any] ?? []
                for entry in entries {
                    hookCount += 1
                    let commands = extractHookCommands(from: entry)
                    var missingScript: String?
                    for cmd in commands {
                        if let scriptPath = extractLeadingLocalPath(from: cmd, homeDirectory: homeDirectory),
                           !fm.fileExists(atPath: scriptPath) {
                            missingScript = scriptPath
                            break
                        }
                    }
                    if let missingScript {
                        findings.append(AgentFinding(
                            dimension: .configHealth,
                            severity: .warning,
                            title: "Hook 脚本文件不存在（\(eventName)）",
                            detail: "引用了不存在的本地路径：\(missingScript)",
                            suggestion: "更新 Hook 路径或移除失效的 Hook 规则，以免触发工具执行报错。",
                            path: config.url.path
                        ))
                        components.append(AgentComponentItem(
                            kind: .hook,
                            name: eventName,
                            source: config.label,
                            detail: "缺失路径：\(missingScript)",
                            status: .warning,
                            path: config.url.path
                        ))
                    } else {
                        components.append(AgentComponentItem(
                            kind: .hook,
                            name: eventName,
                            source: config.label,
                            detail: commands.first ?? "已配置事件钩子",
                            status: .healthy,
                            path: config.url.path
                        ))
                    }
                }
            }
        }
        if hookCount > 0 {
            findings.append(AgentFinding(
                dimension: .configHealth,
                severity: .info,
                title: "已配置 \(hookCount) 条 \(agentName) Hook",
                detail: "Hook 会在工具调用或会话生命周期自动执行本地命令，请确保脚本可靠且耗时短。"
            ))
        }
    }

    static func inspectMarkdownComponentDir(
        dir: URL,
        kind: AgentComponentKind,
        expectsSkillFolder: Bool,
        allowedExtensions: Set<String> = ["md"],
        sourceLabel: String? = nil,
        findings: inout [AgentFinding],
        components: inout [AgentComponentItem]
    ) {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let source = sourceLabel ?? dir.lastPathComponent

        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = child.lastPathComponent
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true && !fm.fileExists(atPath: child.path) {
                findings.append(AgentFinding(
                    dimension: .configHealth,
                    severity: .warning,
                    title: "失效的符号链接（\(kind.label)）：\(name)",
                    detail: "链接目标已不存在，可能导致加载失败。",
                    suggestion: "重新链接或移除该失效软链。",
                    path: child.path
                ))
                components.append(AgentComponentItem(
                    kind: kind,
                    name: name,
                    source: source,
                    detail: "失效软链",
                    status: .error,
                    path: child.path
                ))
                continue
            }

            if expectsSkillFolder, values?.isDirectory == true {
                let skillFile = child.appendingPathComponent("SKILL.md")
                if !fm.fileExists(atPath: skillFile.path) {
                    findings.append(AgentFinding(
                        dimension: .configHealth,
                        severity: .warning,
                        title: "Skill 目录缺少 SKILL.md：\(name)",
                        detail: "目录 \(child.path) 中未找到 SKILL.md 入口文件。",
                        suggestion: "补充 SKILL.md 或清理空目录。",
                        path: child.path
                    ))
                    components.append(AgentComponentItem(
                        kind: kind,
                        name: name,
                        source: source,
                        detail: "缺少 SKILL.md",
                        status: .warning,
                        path: child.path
                    ))
                } else {
                    components.append(AgentComponentItem(
                        kind: kind,
                        name: name,
                        source: source,
                        detail: "SKILL.md 已就绪",
                        status: .healthy,
                        path: skillFile.path
                    ))
                }
            } else if allowedExtensions.contains(child.pathExtension.lowercased()) {
                components.append(AgentComponentItem(
                    kind: kind,
                    name: child.deletingPathExtension().lastPathComponent,
                    source: source,
                    detail: name,
                    status: .healthy,
                    path: child.path
                ))
            }
        }
    }

    static func auditInstructionFile(
        url: URL,
        name: String,
        source: String,
        findings: inout [AgentFinding],
        components: inout [AgentComponentItem]
    ) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        let size = FileSizeScanner.measure(url: url).bytes
        if size > largeInstructionBytes {
            findings.append(AgentFinding(
                dimension: .configHealth,
                severity: .warning,
                title: "全局 \(name) 体积偏大（\(size / 1024) KB）",
                detail: "过长的全局指令会在每次会话自动注入上下文，增加 Token 消耗并稀释关键规则。",
                suggestion: "建议精简全局 \(name) 至 20 KB 以内，将按需知识拆分为 Skills。",
                path: url.path
            ))
            components.append(AgentComponentItem(
                kind: .instructionFile,
                name: name,
                source: source,
                detail: "\(size / 1024) KB（偏大）",
                status: .warning,
                path: url.path
            ))
        } else {
            components.append(AgentComponentItem(
                kind: .instructionFile,
                name: name,
                source: source,
                detail: "\(max(1, size / 1024)) KB",
                status: .healthy,
                path: url.path
            ))
        }
    }

    // MARK: - Storage

    static func inspectStorage(
        agentName: String,
        specs: [AgentStorageSpec],
        homeDirectory: URL
    ) -> (items: [AgentStorageItem], findings: [AgentFinding]) {
        let fm = FileManager.default
        var items: [AgentStorageItem] = []

        for spec in specs {
            if Task.isCancelled { break }
            let url = homeDirectory.appendingPathComponent(spec.relativePath)
            guard fm.fileExists(atPath: url.path) else { continue }
            let measurement = FileSizeScanner.measure(url: url)
            guard measurement.bytes > 0 else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            items.append(AgentStorageItem(
                name: spec.name,
                description: spec.description,
                path: url.path,
                sizeBytes: measurement.bytes,
                itemCount: measurement.itemCount,
                modifiedDate: modified,
                safety: spec.safety,
                isSelected: spec.safety == .safe
            ))
        }

        items.sort { $0.sizeBytes > $1.sizeBytes }

        let totalBytes = items.reduce(0 as UInt64) { $0 &+ $1.sizeBytes }
        let safeBytes = items.filter { $0.safety == .safe }.reduce(0 as UInt64) { $0 &+ $1.sizeBytes }
        var findings: [AgentFinding] = []

        if totalBytes >= storageCriticalBytes {
            findings.append(AgentFinding(
                dimension: .diskCleanup,
                severity: .warning,
                title: "\(agentName) 本地存储占用较高（\(formatBytes(totalBytes))）",
                detail: "其中可安全直接清理的日志与缓存约 \(formatBytes(safeBytes))，其余多为历史会话或运行记录。",
                suggestion: "切换到「磁盘与缓存清理」标签页，清理过期日志、调试缓存或旧会话。"
            ))
        } else if totalBytes >= storageWarningBytes {
            findings.append(AgentFinding(
                dimension: .diskCleanup,
                severity: .info,
                title: "\(agentName) 本地占用 \(formatBytes(totalBytes))",
                detail: "可安全清理的日志与缓存约 \(formatBytes(safeBytes))。",
                suggestion: "可按需定期清理日志与本地缓存。"
            ))
        } else {
            findings.append(AgentFinding(
                dimension: .diskCleanup,
                severity: .pass,
                title: "\(agentName) 磁盘占用健康（\(formatBytes(totalBytes))）",
                detail: items.isEmpty ? "未发现明显的缓存或日志堆积。" : "共扫描到 \(items.count) 个目录，整体体积轻量。"
            ))
        }

        return (items, findings)
    }

    // MARK: - Runtime Processes

    static func inspectProcesses(
        agentName: String,
        processes: [AgentProcessInfo]
    ) -> (processes: [AgentProcessInfo], findings: [AgentFinding]) {
        var findings: [AgentFinding] = []

        if processes.isEmpty {
            findings.append(AgentFinding(
                dimension: .runtimeProcess,
                severity: .pass,
                title: "当前无运行中的 \(agentName) 进程",
                detail: "本机未检测到正在运行的 \(agentName) CLI 或桌面端进程。"
            ))
            return ([], findings)
        }

        let totalMem = processes.reduce(0 as UInt64) { $0 &+ ($1.footprintBytes ?? $1.rssBytes ?? 0) }
        var hasAnomaly = false

        for proc in processes {
            let mem = proc.footprintBytes ?? proc.rssBytes ?? 0
            if mem >= processMemoryCriticalBytes {
                hasAnomaly = true
                findings.append(AgentFinding(
                    dimension: .runtimeProcess,
                    severity: .critical,
                    title: "进程内存占用过高：\(proc.name) (PID \(proc.pid))",
                    detail: "当前内存占用 \(formatBytes(mem))，可能存在长会话堆积或内存泄漏。",
                    suggestion: "建议在「运行进程监控」中检查该进程，或重启对应的 \(agentName) 会话/应用。",
                    path: proc.executablePath
                ))
            } else if mem >= processMemoryWarningBytes {
                hasAnomaly = true
                findings.append(AgentFinding(
                    dimension: .runtimeProcess,
                    severity: .warning,
                    title: "进程内存偏高：\(proc.name) (PID \(proc.pid))",
                    detail: "当前内存占用 \(formatBytes(mem))（\(proc.role.label)）。",
                    suggestion: "如会话已结束，可在「运行进程监控」中安全结束该进程。",
                    path: proc.executablePath
                ))
            }

            if proc.role == .mcpOrChild, let uptime = proc.uptimeSeconds, uptime >= longRunningChildSeconds {
                hasAnomaly = true
                let hours = Int(uptime / 3600)
                findings.append(AgentFinding(
                    dimension: .runtimeProcess,
                    severity: .warning,
                    title: "发现长时间驻留的子进程：\(proc.name) (PID \(proc.pid))",
                    detail: "已连续运行约 \(hours) 小时，可能是未正常退出的 MCP Server 或后台命令。",
                    suggestion: "确认是否仍在使用，否则可在「运行进程监控」中结束释放资源。",
                    path: proc.executablePath
                ))
            }
        }

        if processes.count > 10 {
            hasAnomaly = true
            findings.append(AgentFinding(
                dimension: .runtimeProcess,
                severity: .warning,
                title: "\(agentName) 相关进程数量较多（共 \(processes.count) 个）",
                detail: "合计内存占用 \(formatBytes(totalMem))，可能存在多开的 CLI 会话或未释放的辅助进程。",
                suggestion: "在「运行进程监控」中排查不再使用的实例。"
            ))
        }

        if !hasAnomaly {
            findings.append(AgentFinding(
                dimension: .runtimeProcess,
                severity: .pass,
                title: "运行状态正常（\(processes.count) 个 \(agentName) 进程）",
                detail: "合计内存占用 \(formatBytes(totalMem))，未发现异常高占用或僵死子进程。"
            ))
        }

        return (processes, findings)
    }

    static func scanLiveProcesses(
        classifier: (String) -> AgentProcessRole?
    ) -> [AgentProcessInfo] {
        let uid = getuid()
        var count = 0
        guard let rows = mb_processes(uid, &count) else { return [] }
        defer { mb_free_processes(rows) }

        let allRows = Array(UnsafeBufferPointer(start: rows, count: count))
        var execByPID: [Int32: String] = [:]
        var rootPIDs: Set<Int32> = []
        var rolesByPID: [Int32: AgentProcessRole] = [:]

        var pathBuffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        for row in allRows {
            let written = mb_executable(row.pid, &pathBuffer, UInt32(pathBuffer.count))
            guard written > 0 else { continue }
            let length = min(Int(written), pathBuffer.count)
            let bytes = pathBuffer.prefix(length).prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
            let path = String(decoding: bytes, as: UTF8.self)
            execByPID[row.pid] = path
            if let role = classifier(path) {
                rootPIDs.insert(row.pid)
                rolesByPID[row.pid] = role
            }
        }

        var matchedPIDs = rootPIDs
        for row in allRows {
            if !matchedPIDs.contains(row.pid), rootPIDs.contains(row.parent) {
                matchedPIDs.insert(row.pid)
                rolesByPID[row.pid] = .mcpOrChild
            }
        }

        var result: [AgentProcessInfo] = []
        for row in allRows where matchedPIDs.contains(row.pid) {
            guard let path = execByPID[row.pid], let role = rolesByPID[row.pid] else { continue }
            let usage = mb_usage(row.pid)
            let startedAt: Date? = row.start_sec > 0
                ? Date(timeIntervalSince1970: Double(row.start_sec) + Double(row.start_usec) / 1_000_000.0)
                : nil
            result.append(AgentProcessInfo(
                pid: row.pid,
                parentPID: row.parent,
                name: (path as NSString).lastPathComponent,
                executablePath: path,
                role: role,
                footprintBytes: usage.has_footprint ? usage.footprint : nil,
                rssBytes: usage.has_resident ? usage.resident : nil,
                cpuSeconds: usage.has_footprint ? mb_cpu_seconds(usage.cpu_ticks) : nil,
                startedAt: startedAt
            ))
        }

        return result.sorted { ($0.footprintBytes ?? $0.rssBytes ?? 0) > ($1.footprintBytes ?? $1.rssBytes ?? 0) }
    }

    // MARK: - Security Helpers

    static func auditFilePermissions(
        files: [(label: String, url: URL, isCredentialStore: Bool)],
        findings: inout [AgentFinding],
        issueFound: inout Bool
    ) {
        let fm = FileManager.default
        for entry in files {
            guard fm.fileExists(atPath: entry.url.path) else { continue }
            if let attrs = try? fm.attributesOfItem(atPath: entry.url.path),
               let posix = attrs[.posixPermissions] as? NSNumber {
                let mode = posix.uint16Value
                let worldReadable = (mode & 0o004) != 0
                let groupOrWorldWritable = (mode & 0o022) != 0
                if groupOrWorldWritable || (entry.isCredentialStore && worldReadable) {
                    issueFound = true
                    let octal = String(format: "%03o", mode & 0o777)
                    findings.append(AgentFinding(
                        dimension: .securityPrivacy,
                        severity: entry.isCredentialStore ? .critical : .warning,
                        title: "配置文件权限过宽：\(entry.label) (0\(octal))",
                        detail: "该文件允许同组或其他用户写入/读取，存在凭据泄露或配置被篡改风险。",
                        suggestion: "建议在终端执行 chmod 600 \(entry.url.path) 收紧权限。",
                        path: entry.url.path
                    ))
                }
            }
        }
    }

    private static let compiledSecretRegexes: [(label: String, regex: NSRegularExpression)] = {
        let patterns: [(String, String)] = [
            ("Anthropic Key", #"sk-ant-[A-Za-z0-9_\-]{16,}"#),
            ("OpenAI/SK Key", #"sk-(?:proj-|live-)?[A-Za-z0-9_\-]{20,}"#),
            ("Google API Key", #"AIza[0-9A-Za-z_\-]{35}"#),
            ("GitHub Token", #"gh[pousr]_[A-Za-z0-9]{20,}"#),
            ("AWS Key", #"AKIA[0-9A-Z]{16}"#),
            ("Slack Token", #"xox[baprs]-[A-Za-z0-9\-]{16,}"#)
        ]
        return patterns.compactMap { label, pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return (label, regex)
        }
    }()

    /// Detects common API key / token patterns and returns masked previews only.
    static func detectMaskedSecrets(in text: String) -> [String] {
        var masked: [String] = []
        var seen: Set<String> = []
        let nsRange = NSRange(text.startIndex..., in: text)

        for (label, regex) in compiledSecretRegexes {
            for match in regex.matches(in: text, range: nsRange) {
                guard let range = Range(match.range, in: text) else { continue }
                let raw = String(text[range])
                if seen.insert(raw).inserted {
                    let prefix = String(raw.prefix(6))
                    let suffix = String(raw.suffix(3))
                    masked.append("\(label)(\(prefix)***\(suffix))")
                }
            }
        }
        return masked
    }

    // MARK: - Lightweight TOML Parsing (for Codex config.toml)

    struct ParsedTOML {
        var topLevel: [String: String]
        var sections: [String: [String: String]]
        var syntaxError: String?
    }

    static func parseSimpleTOML(_ text: String) -> ParsedTOML {
        var topLevel: [String: String] = [:]
        var sections: [String: [String: String]] = [:]
        var currentSection: String?

        let lines = text.components(separatedBy: .newlines)
        for (index, rawLine) in lines.enumerated() {
            let lineNumber = index + 1
            let trimmed = stripTOMLComment(rawLine).trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            if trimmed.hasPrefix("[") {
                if trimmed.hasPrefix("[[") {
                    guard trimmed.hasSuffix("]]") else {
                        return ParsedTOML(topLevel: topLevel, sections: sections, syntaxError: "第 \(lineNumber) 行数组表头未闭合：\(trimmed)")
                    }
                    let inner = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                    currentSection = inner
                    if sections[inner] == nil { sections[inner] = [:] }
                    continue
                }
                guard trimmed.hasSuffix("]") else {
                    return ParsedTOML(topLevel: topLevel, sections: sections, syntaxError: "第 \(lineNumber) 行表头未闭合：\(trimmed)")
                }
                let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                currentSection = inner
                if sections[inner] == nil { sections[inner] = [:] }
                continue
            }

            guard let eqIndex = trimmed.firstIndex(of: "=") else {
                // Skip multi-line array continuation lines like `"foo",` or `]`
                if trimmed.hasPrefix("\"") || trimmed.hasPrefix("'") || trimmed == "]" || trimmed == "}," || trimmed == "}" {
                    continue
                }
                return ParsedTOML(topLevel: topLevel, sections: sections, syntaxError: "第 \(lineNumber) 行缺少 '=' 赋值：\(trimmed)")
            }

            let key = String(trimmed[..<eqIndex]).trimmingCharacters(in: .whitespaces)
            let rawValue = String(trimmed[trimmed.index(after: eqIndex)...]).trimmingCharacters(in: .whitespaces)
            if (rawValue.hasPrefix("\"") && !rawValue.hasSuffix("\"") && rawValue.count > 1 && !rawValue.hasPrefix("\"\"\""))
                || (rawValue.hasPrefix("'") && !rawValue.hasSuffix("'") && rawValue.count > 1 && !rawValue.hasPrefix("'''")) {
                return ParsedTOML(topLevel: topLevel, sections: sections, syntaxError: "第 \(lineNumber) 行字符串引号未闭合")
            }

            let value = unquoteTOMLValue(rawValue)
            if let section = currentSection {
                sections[section, default: [:]][key] = value
            } else {
                topLevel[key] = value
            }
        }

        return ParsedTOML(topLevel: topLevel, sections: sections, syntaxError: nil)
    }

    private static func stripTOMLComment(_ line: String) -> String {
        var inDouble = false
        var inSingle = false
        var escaped = false
        for (idx, ch) in line.enumerated() {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && inDouble {
                escaped = true
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
            } else if ch == "'" && !inDouble {
                inSingle.toggle()
            } else if ch == "#" && !inDouble && !inSingle {
                let end = line.index(line.startIndex, offsetBy: idx)
                return String(line[..<end])
            }
        }
        return line
    }

    private static func unquoteTOMLValue(_ value: String) -> String {
        if value.count >= 2 && ((value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'"))) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }

    // MARK: - Command & Path Helpers

    static func commandExists(_ command: String, homeDirectory: URL) -> Bool {
        let fm = FileManager.default
        let expanded = expandTilde(command, homeDirectory: homeDirectory)
        if expanded.hasPrefix("/") {
            return fm.isExecutableFile(atPath: expanded)
        }
        var searchDirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            homeDirectory.appendingPathComponent(".local/bin").path,
            homeDirectory.appendingPathComponent(".npm-global/bin").path,
            homeDirectory.appendingPathComponent(".cargo/bin").path,
            homeDirectory.appendingPathComponent(".bun/bin").path
        ]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            searchDirs.append(contentsOf: pathEnv.split(separator: ":").map(String.init))
        }
        for dir in searchDirs {
            let full = (dir as NSString).appendingPathComponent(command)
            if fm.isExecutableFile(atPath: full) {
                return true
            }
        }
        return false
    }

    static func extractHookCommands(from entry: Any) -> [String] {
        var result: [String] = []
        if let dict = entry as? [String: Any] {
            if let cmd = dict["command"] as? String {
                result.append(cmd)
            }
            if let nestedHooks = dict["hooks"] as? [[String: Any]] {
                for hook in nestedHooks {
                    if let cmd = hook["command"] as? String {
                        result.append(cmd)
                    }
                }
            }
        }
        return result
    }

    static func extractLeadingLocalPath(from command: String, homeDirectory: URL) -> String? {
        let tokens = command.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let first = tokens.first else { return nil }
        let candidate: String
        if ["bash", "sh", "zsh", "python", "python3", "node"].contains((first as NSString).lastPathComponent),
           tokens.count >= 2 {
            candidate = tokens[1]
        } else {
            candidate = first
        }
        guard candidate.hasPrefix("/") || candidate.hasPrefix("~/") else { return nil }
        return expandTilde(candidate, homeDirectory: homeDirectory)
    }

    static func expandTilde(_ path: String, homeDirectory: URL) -> String {
        if path == "~" { return homeDirectory.path }
        if path.hasPrefix("~/") {
            return homeDirectory.appendingPathComponent(String(path.dropFirst(2))).path
        }
        return path
    }

    static func formatBytes(_ bytes: UInt64) -> String {
        let value = Double(bytes)
        if value >= 1_073_741_824 {
            return String(format: "%.2f GB", value / 1_073_741_824)
        } else if value >= 1_048_576 {
            return String(format: "%.1f MB", value / 1_048_576)
        } else if value >= 1_024 {
            return String(format: "%.1f KB", value / 1_024)
        }
        return "\(bytes) B"
    }
}

import Darwin
import DarwinSampling
import DiskCore
import Foundation

public struct ClaudeInspector: AgentInspectorProvider, Sendable {
    public typealias ProcessScanner = @Sendable () -> [AgentProcessInfo]

    public let kind: AgentKind = .claude

    private let applicationsDirectories: [URL]?
    private let processScanner: ProcessScanner?

    private static let largeInstructionBytes: UInt64 = 40 * 1_024
    private static let storageWarningBytes: UInt64 = 500 * 1_048_576
    private static let storageCriticalBytes: UInt64 = 2 * 1_073_741_824
    private static let processMemoryWarningBytes: UInt64 = 1_536 * 1_048_576
    private static let processMemoryCriticalBytes: UInt64 = 3_072 * 1_048_576
    private static let longRunningChildSeconds: TimeInterval = 24 * 3600

    private struct StorageSpec: Sendable {
        let name: String
        let description: String
        let relativePath: String
        let safety: AgentStorageSafety
    }

    private static let storageSpecs: [StorageSpec] = [
        StorageSpec(
            name: "Claude Code 调试日志",
            description: "~/.claude/debug 中的调试日志文件，可安全清理",
            relativePath: ".claude/debug",
            safety: .safe
        ),
        StorageSpec(
            name: "Claude Code 运行日志",
            description: "~/.claude/logs 中的运行日志，清理不影响配置与历史",
            relativePath: ".claude/logs",
            safety: .safe
        ),
        StorageSpec(
            name: "Claude Code 粘贴缓存",
            description: "~/.claude/paste-cache 中的长文本粘贴缓存",
            relativePath: ".claude/paste-cache",
            safety: .safe
        ),
        StorageSpec(
            name: "Claude Code Shell 快照",
            description: "~/.claude/shell-snapshots 中的终端环境快照，重开会自动生成",
            relativePath: ".claude/shell-snapshots",
            safety: .safe
        ),
        StorageSpec(
            name: "Claude Code 内部缓存",
            description: "~/.claude/cache 中的临时缓存数据",
            relativePath: ".claude/cache",
            safety: .safe
        ),
        StorageSpec(
            name: "Claude Code Statsig 缓存",
            description: "~/.claude/statsig 中的特性开关本地缓存",
            relativePath: ".claude/statsig",
            safety: .safe
        ),
        StorageSpec(
            name: "Claude Code 任务缓存",
            description: "~/.claude/todos 中的历史任务状态文件",
            relativePath: ".claude/todos",
            safety: .safe
        ),
        StorageSpec(
            name: "Claude Code 会话历史 (projects)",
            description: "~/.claude/projects 中的对话记录 JSONL，建议确认后再清理",
            relativePath: ".claude/projects",
            safety: .caution
        ),
        StorageSpec(
            name: "Claude Code 文件快照 (file-history)",
            description: "~/.claude/file-history 中的编辑撤销快照，建议确认后再清理",
            relativePath: ".claude/file-history",
            safety: .caution
        ),
        StorageSpec(
            name: "Claude Desktop 缓存",
            description: "Library/Caches/com.anthropic.claudefordesktop 本地缓存",
            relativePath: "Library/Caches/com.anthropic.claudefordesktop",
            safety: .safe
        ),
        StorageSpec(
            name: "Claude Desktop 更新器缓存",
            description: "Library/Caches/com.anthropic.claudefordesktop.ShipIt 安装包缓存",
            relativePath: "Library/Caches/com.anthropic.claudefordesktop.ShipIt",
            safety: .safe
        ),
        StorageSpec(
            name: "Claude Desktop 日志",
            description: "Library/Logs/Claude 中的桌面端运行日志",
            relativePath: "Library/Logs/Claude",
            safety: .safe
        ),
        StorageSpec(
            name: "Claude Desktop Electron 缓存",
            description: "Application Support/Claude/Cache 网页资源缓存",
            relativePath: "Library/Application Support/Claude/Cache",
            safety: .safe
        ),
        StorageSpec(
            name: "Claude Desktop Code Cache",
            description: "Application Support/Claude/Code Cache 脚本编译缓存",
            relativePath: "Library/Application Support/Claude/Code Cache",
            safety: .safe
        ),
        StorageSpec(
            name: "Claude Desktop GPU 缓存",
            description: "Application Support/Claude/GPUCache 渲染缓存",
            relativePath: "Library/Application Support/Claude/GPUCache",
            safety: .safe
        )
    ]

    public init(
        applicationsDirectories: [URL]? = nil,
        processScanner: ProcessScanner? = nil
    ) {
        self.applicationsDirectories = applicationsDirectories
        self.processScanner = processScanner
    }

    public func inspect(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        progress: (@Sendable (AgentCheckDimension, String) -> Void)? = nil
    ) async -> AgentInspectionReport {
        let environment = detectEnvironment(homeDirectory: homeDirectory)
        var findings: [AgentFinding] = []
        var components: [AgentComponentItem] = []

        // 1. 配置与健康检查
        progress?(.configHealth, "正在检查 Claude 配置、MCP、Hooks 与 Skills…")
        let configResult = inspectConfigAndHealth(homeDirectory: homeDirectory, environment: environment)
        findings.append(contentsOf: configResult.findings)
        components.append(contentsOf: configResult.components)

        // 2. 磁盘占用与清理检查
        progress?(.diskCleanup, "正在扫描 Claude 缓存、日志与会话占用…")
        let storageResult = inspectStorage(homeDirectory: homeDirectory)
        findings.append(contentsOf: storageResult.findings)

        // 3. 运行状态与资源监控
        progress?(.runtimeProcess, "正在检测运行中的 Claude 进程与资源占用…")
        let processResult = inspectProcesses()
        findings.append(contentsOf: processResult.findings)

        // 4. 安全性与隐私检查
        progress?(.securityPrivacy, "正在执行凭据暴露、权限规则与文件权限安全检查…")
        let securityFindings = inspectSecurityAndPrivacy(homeDirectory: homeDirectory)
        findings.append(contentsOf: securityFindings)

        let sortedFindings = findings.sorted { lhs, rhs in
            if lhs.severity != rhs.severity {
                return lhs.severity < rhs.severity
            }
            return lhs.dimension.rawValue < rhs.dimension.rawValue
        }

        return AgentInspectionReport(
            agent: .claude,
            inspectedAt: Date(),
            environment: environment,
            findings: sortedFindings,
            storageItems: storageResult.items,
            processes: processResult.processes,
            components: components
        )
    }

    /// Safely moves selected Claude storage items to Trash via `DiskCore.SafeTrash`.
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
            homeDirectory.appendingPathComponent("Library/Application Support/Claude").standardizedFileURL.path
        ]

        for (index, item) in items.enumerated() {
            if Task.isCancelled { break }
            progress?(index + 1, total, item)
            let standardized = URL(fileURLWithPath: item.path).standardizedFileURL.path
            if protectedRoots.contains(standardized) {
                failures.append(AgentCleanupFailure(item: item, reason: "不允许直接删除 Claude 配置根目录"))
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

    /// Sends SIGTERM to a Claude-related process (caller must confirm with user first).
    public static func terminateProcess(pid: Int32) -> Bool {
        guard pid > 1, pid != getpid() else { return false }
        return Darwin.kill(pid, SIGTERM) == 0
    }

    // MARK: - Environment Detection

    private func detectEnvironment(homeDirectory: URL) -> AgentEnvironmentSummary {
        let fm = FileManager.default
        let claudeDir = homeDirectory.appendingPathComponent(".claude")
        let configExists = fm.fileExists(atPath: claudeDir.path)

        let cliCandidates: [String] = [
            homeDirectory.appendingPathComponent(".claude/local/claude").path,
            homeDirectory.appendingPathComponent(".local/bin/claude").path,
            homeDirectory.appendingPathComponent(".npm-global/bin/claude").path,
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude"
        ]
        var cliPath = cliCandidates.first { fm.isExecutableFile(atPath: $0) }
        if cliPath == nil, let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = String(dir) + "/claude"
                if fm.isExecutableFile(atPath: candidate) {
                    cliPath = candidate
                    break
                }
            }
        }

        let appDirs = applicationsDirectories ?? [
            URL(fileURLWithPath: "/Applications"),
            homeDirectory.appendingPathComponent("Applications")
        ]
        var desktopPath: String?
        for dir in appDirs {
            let candidate = dir.appendingPathComponent("Claude.app").path
            if fm.fileExists(atPath: candidate) {
                desktopPath = candidate
                break
            }
        }

        return AgentEnvironmentSummary(
            cliInstalled: cliPath != nil,
            cliPath: cliPath,
            desktopInstalled: desktopPath != nil,
            desktopPath: desktopPath,
            configDirectoryExists: configExists,
            configDirectoryPath: claudeDir.path
        )
    }

    // MARK: - Dimension 1: Config & Health

    private func inspectConfigAndHealth(
        homeDirectory: URL,
        environment: AgentEnvironmentSummary
    ) -> (findings: [AgentFinding], components: [AgentComponentItem]) {
        let fm = FileManager.default
        var findings: [AgentFinding] = []
        var components: [AgentComponentItem] = []

        if !environment.isDetected {
            findings.append(AgentFinding(
                dimension: .configHealth,
                severity: .info,
                title: "未检测到本机 Claude 安装或配置",
                detail: "未找到 Claude Code CLI、Claude.app 或 ~/.claude 配置目录。",
                suggestion: "如尚未安装，可通过官方渠道安装 Claude Code 或 Claude Desktop。",
                path: environment.configDirectoryPath
            ))
            return (findings, components)
        }

        var installedParts: [String] = []
        if let cliPath = environment.cliPath {
            installedParts.append("CLI (\(cliPath))")
        }
        if let desktopPath = environment.desktopPath {
            installedParts.append("Desktop (\(desktopPath))")
        }
        if installedParts.isEmpty && environment.configDirectoryExists {
            installedParts.append("仅存在配置目录 ~/.claude")
        }
        findings.append(AgentFinding(
            dimension: .configHealth,
            severity: .pass,
            title: "已检测到 Claude 环境",
            detail: installedParts.joined(separator: " · "),
            path: environment.cliPath ?? environment.desktopPath ?? environment.configDirectoryPath
        ))

        let jsonConfigFiles: [(label: String, url: URL)] = [
            ("settings.json", homeDirectory.appendingPathComponent(".claude/settings.json")),
            ("settings.local.json", homeDirectory.appendingPathComponent(".claude/settings.local.json")),
            (".claude.json", homeDirectory.appendingPathComponent(".claude.json")),
            ("claude_desktop_config.json", homeDirectory.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json"))
        ]

        var parsedConfigs: [(label: String, url: URL, dict: [String: Any])] = []
        for entry in jsonConfigFiles {
            guard fm.fileExists(atPath: entry.url.path) else { continue }
            do {
                let data = try Data(contentsOf: entry.url)
                let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
                if let dict = obj as? [String: Any] {
                    parsedConfigs.append((entry.label, entry.url, dict))
                } else {
                    findings.append(AgentFinding(
                        dimension: .configHealth,
                        severity: .critical,
                        title: "配置文件顶层结构异常：\(entry.label)",
                        detail: "期望 JSON 对象（字典），但读取到其他顶层类型，可能导致 Claude 启动时忽略配置。",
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

        // MCP Servers audit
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

                if let urlStr = serverDict["url"] as? String {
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

        // Hooks audit
        var hookCount = 0
        for config in parsedConfigs where config.label.hasPrefix("settings") {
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

        // Skills, Commands, Agents audit
        let claudeDir = homeDirectory.appendingPathComponent(".claude")
        inspectMarkdownComponentDir(
            dir: claudeDir.appendingPathComponent("skills"),
            kind: .skill,
            expectsSkillFolder: true,
            findings: &findings,
            components: &components
        )
        inspectMarkdownComponentDir(
            dir: claudeDir.appendingPathComponent("commands"),
            kind: .command,
            expectsSkillFolder: false,
            findings: &findings,
            components: &components
        )
        inspectMarkdownComponentDir(
            dir: claudeDir.appendingPathComponent("agents"),
            kind: .customAgent,
            expectsSkillFolder: false,
            findings: &findings,
            components: &components
        )

        // Global CLAUDE.md check
        let claudeMD = claudeDir.appendingPathComponent("CLAUDE.md")
        if fm.fileExists(atPath: claudeMD.path) {
            let size = FileSizeScanner.measure(url: claudeMD).bytes
            if size > Self.largeInstructionBytes {
                findings.append(AgentFinding(
                    dimension: .configHealth,
                    severity: .warning,
                    title: "全局 CLAUDE.md 体积偏大（\(size / 1024) KB）",
                    detail: "过长的全局指令会在每次会话自动注入上下文，增加 Token 消耗并稀释关键规则。",
                    suggestion: "建议精简全局 CLAUDE.md 至 20 KB 以内，将按需知识拆分为 Skills。",
                    path: claudeMD.path
                ))
                components.append(AgentComponentItem(
                    kind: .instructionFile,
                    name: "CLAUDE.md",
                    source: "~/.claude",
                    detail: "\(size / 1024) KB（偏大）",
                    status: .warning,
                    path: claudeMD.path
                ))
            } else {
                components.append(AgentComponentItem(
                    kind: .instructionFile,
                    name: "CLAUDE.md",
                    source: "~/.claude",
                    detail: "\(max(1, size / 1024)) KB",
                    status: .healthy,
                    path: claudeMD.path
                ))
            }
        }

        if hookCount > 0 {
            findings.append(AgentFinding(
                dimension: .configHealth,
                severity: .info,
                title: "已配置 \(hookCount) 条 Claude Hook",
                detail: "Hook 会在工具调用或会话生命周期自动执行本地命令，请确保脚本可靠且耗时短。"
            ))
        }

        return (findings, components)
    }

    private func inspectMarkdownComponentDir(
        dir: URL,
        kind: AgentComponentKind,
        expectsSkillFolder: Bool,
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
                    source: dir.lastPathComponent,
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
                        source: "skills",
                        detail: "缺少 SKILL.md",
                        status: .warning,
                        path: child.path
                    ))
                } else {
                    components.append(AgentComponentItem(
                        kind: kind,
                        name: name,
                        source: "skills",
                        detail: "SKILL.md 已就绪",
                        status: .healthy,
                        path: skillFile.path
                    ))
                }
            } else if child.pathExtension.lowercased() == "md" {
                components.append(AgentComponentItem(
                    kind: kind,
                    name: child.deletingPathExtension().lastPathComponent,
                    source: dir.lastPathComponent,
                    detail: name,
                    status: .healthy,
                    path: child.path
                ))
            }
        }
    }

    // MARK: - Dimension 2: Disk & Cache

    private func inspectStorage(homeDirectory: URL) -> (items: [AgentStorageItem], findings: [AgentFinding]) {
        let fm = FileManager.default
        var items: [AgentStorageItem] = []

        for spec in Self.storageSpecs {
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

        if totalBytes >= Self.storageCriticalBytes {
            findings.append(AgentFinding(
                dimension: .diskCleanup,
                severity: .warning,
                title: "Claude 本地存储占用较高（\(formatBytes(totalBytes))）",
                detail: "其中可安全直接清理的日志与缓存约 \(formatBytes(safeBytes))，其余多为历史会话或文件快照。",
                suggestion: "切换到「磁盘与缓存清理」标签页，清理过期日志、调试缓存或旧会话。"
            ))
        } else if totalBytes >= Self.storageWarningBytes {
            findings.append(AgentFinding(
                dimension: .diskCleanup,
                severity: .info,
                title: "Claude 本地占用 \(formatBytes(totalBytes))",
                detail: "可安全清理的日志与缓存约 \(formatBytes(safeBytes))。",
                suggestion: "可按需定期清理 debug/logs 与桌面端缓存。"
            ))
        } else {
            findings.append(AgentFinding(
                dimension: .diskCleanup,
                severity: .pass,
                title: "Claude 磁盘占用健康（\(formatBytes(totalBytes))）",
                detail: items.isEmpty ? "未发现明显的缓存或日志堆积。" : "共扫描到 \(items.count) 个目录，整体体积轻量。"
            ))
        }

        return (items, findings)
    }

    // MARK: - Dimension 3: Runtime Processes

    private func inspectProcesses() -> (processes: [AgentProcessInfo], findings: [AgentFinding]) {
        let processes = processScanner?() ?? scanLiveClaudeProcesses()
        var findings: [AgentFinding] = []

        if processes.isEmpty {
            findings.append(AgentFinding(
                dimension: .runtimeProcess,
                severity: .pass,
                title: "当前无运行中的 Claude 进程",
                detail: "本机未检测到正在运行的 Claude Code CLI 或 Claude Desktop 进程。"
            ))
            return ([], findings)
        }

        let totalMem = processes.reduce(0 as UInt64) { $0 &+ ($1.footprintBytes ?? $1.rssBytes ?? 0) }
        var hasAnomaly = false

        for proc in processes {
            let mem = proc.footprintBytes ?? proc.rssBytes ?? 0
            if mem >= Self.processMemoryCriticalBytes {
                hasAnomaly = true
                findings.append(AgentFinding(
                    dimension: .runtimeProcess,
                    severity: .critical,
                    title: "进程内存占用过高：\(proc.name) (PID \(proc.pid))",
                    detail: "当前内存占用 \(formatBytes(mem))，可能存在长会话堆积或内存泄漏。",
                    suggestion: "建议在「运行进程监控」中检查该进程，或重启对应的 Claude 会话/应用。",
                    path: proc.executablePath
                ))
            } else if mem >= Self.processMemoryWarningBytes {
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

            if proc.role == .mcpOrChild, let uptime = proc.uptimeSeconds, uptime >= Self.longRunningChildSeconds {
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
                title: "Claude 相关进程数量较多（共 \(processes.count) 个）",
                detail: "合计内存占用 \(formatBytes(totalMem))，可能存在多开的 CLI 会话或未释放的辅助进程。",
                suggestion: "在「运行进程监控」中排查不再使用的实例。"
            ))
        }

        if !hasAnomaly {
            findings.append(AgentFinding(
                dimension: .runtimeProcess,
                severity: .pass,
                title: "运行状态正常（\(processes.count) 个 Claude 进程）",
                detail: "合计内存占用 \(formatBytes(totalMem))，未发现异常高占用或僵死子进程。"
            ))
        }

        return (processes, findings)
    }

    public func scanLiveClaudeProcesses() -> [AgentProcessInfo] {
        let uid = getuid()
        var count = 0
        guard let rows = mb_processes(uid, &count) else { return [] }
        defer { mb_free_processes(rows) }

        let allRows = Array(UnsafeBufferPointer(start: rows, count: count))
        var execByPID: [Int32: String] = [:]
        var rootClaudePIDs: Set<Int32> = []
        var rolesByPID: [Int32: AgentProcessRole] = [:]

        var pathBuffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        for row in allRows {
            let written = mb_executable(row.pid, &pathBuffer, UInt32(pathBuffer.count))
            guard written > 0 else { continue }
            let length = min(Int(written), pathBuffer.count)
            let bytes = pathBuffer.prefix(length).prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
            let path = String(decoding: bytes, as: UTF8.self)
            execByPID[row.pid] = path
            if let role = classifyClaudeExecutable(path: path) {
                rootClaudePIDs.insert(row.pid)
                rolesByPID[row.pid] = role
            }
        }

        // Also include direct children of Claude root processes (e.g. MCP servers / tool shells)
        var matchedPIDs = rootClaudePIDs
        for row in allRows {
            if !matchedPIDs.contains(row.pid), rootClaudePIDs.contains(row.parent) {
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

    private func classifyClaudeExecutable(path: String) -> AgentProcessRole? {
        let lower = path.lowercased()
        let fileName = (path as NSString).lastPathComponent.lowercased()
        if lower.contains("/claude.app/contents/macos/claude") {
            return .desktopMain
        }
        if lower.contains("/claude.app/") {
            return .desktopHelper
        }
        if fileName == "claude" || lower.contains("/.claude/local/") || lower.contains("claude-code") {
            return .cli
        }
        return nil
    }

    // MARK: - Dimension 4: Security & Privacy

    private func inspectSecurityAndPrivacy(homeDirectory: URL) -> [AgentFinding] {
        let fm = FileManager.default
        var findings: [AgentFinding] = []
        var issueFound = false

        let sensitiveFiles: [(label: String, url: URL)] = [
            ("~/.claude/settings.json", homeDirectory.appendingPathComponent(".claude/settings.json")),
            ("~/.claude/settings.local.json", homeDirectory.appendingPathComponent(".claude/settings.local.json")),
            ("~/.claude.json", homeDirectory.appendingPathComponent(".claude.json")),
            ("~/.claude/.credentials.json", homeDirectory.appendingPathComponent(".claude/.credentials.json")),
            ("claude_desktop_config.json", homeDirectory.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json"))
        ]

        // 4.1 Check file POSIX permissions on sensitive configs
        for entry in sensitiveFiles {
            guard fm.fileExists(atPath: entry.url.path) else { continue }
            if let attrs = try? fm.attributesOfItem(atPath: entry.url.path),
               let posix = attrs[.posixPermissions] as? NSNumber {
                let mode = posix.uint16Value
                let worldReadable = (mode & 0o004) != 0
                let groupOrWorldWritable = (mode & 0o022) != 0
                if groupOrWorldWritable || (entry.label.contains("credentials") && worldReadable) {
                    issueFound = true
                    let octal = String(format: "%03o", mode & 0o777)
                    findings.append(AgentFinding(
                        dimension: .securityPrivacy,
                        severity: entry.label.contains("credentials") ? .critical : .warning,
                        title: "配置文件权限过宽：\(entry.label) (0\(octal))",
                        detail: "该文件允许同组或其他用户写入/读取，存在凭据泄露或配置被篡改风险。",
                        suggestion: "建议在终端执行 chmod 600 \(entry.url.path) 收紧权限。",
                        path: entry.url.path
                    ))
                }
            }
        }

        // 4.2 Scan config JSONs for hardcoded secrets & dangerous permissions
        for entry in sensitiveFiles where !entry.label.contains("credentials") {
            guard fm.fileExists(atPath: entry.url.path),
                  let text = try? String(contentsOf: entry.url, encoding: .utf8) else { continue }

            // Hardcoded API keys / tokens scan (values always masked)
            let secretMatches = detectMaskedSecrets(in: text)
            if !secretMatches.isEmpty {
                issueFound = true
                let preview = secretMatches.prefix(3).joined(separator: "、")
                findings.append(AgentFinding(
                    dimension: .securityPrivacy,
                    severity: .critical,
                    title: "配置文件中存在明文凭据：\(entry.label)",
                    detail: "检测到 \(secretMatches.count) 处疑似明文 API Key / Token（已脱敏：\(preview)）。",
                    suggestion: "避免在配置文件中硬编码明文密钥，建议改用系统环境变量或钥匙串注入。",
                    path: entry.url.path
                ))
            }

            guard let data = text.data(using: .utf8),
                  let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }

            // Dangerous permission modes
            if let skip = dict["dangerouslySkipPermissions"] as? Bool, skip {
                issueFound = true
                findings.append(AgentFinding(
                    dimension: .securityPrivacy,
                    severity: .critical,
                    title: "已全局启用 dangerouslySkipPermissions",
                    detail: "\(entry.label) 中开启了跳过全部权限确认开关，Agent 可无确认执行任意命令与写操作。",
                    suggestion: "除非处于受控隔离环境，否则建议关闭该选项并改用精细化 allow/deny 规则。",
                    path: entry.url.path
                ))
            }

            if let permissions = dict["permissions"] as? [String: Any] {
                if let defaultMode = permissions["defaultMode"] as? String,
                   defaultMode == "bypassPermissions" {
                    issueFound = true
                    findings.append(AgentFinding(
                        dimension: .securityPrivacy,
                        severity: .critical,
                        title: "默认权限模式为 bypassPermissions",
                        detail: "\(entry.label) 配置了 permissions.defaultMode = bypassPermissions，会绕过工具审批。",
                        suggestion: "建议改为 default 或 acceptEdits 模式，避免高危命令自动执行。",
                        path: entry.url.path
                    ))
                }

                if let allowList = permissions["allow"] as? [String] {
                    let riskyRules = allowList.filter { isBroadRiskyRule($0) }
                    if !riskyRules.isEmpty {
                        issueFound = true
                        findings.append(AgentFinding(
                            dimension: .securityPrivacy,
                            severity: .warning,
                            title: "存在过于宽泛的自动放行规则（\(riskyRules.count) 条）",
                            detail: "\(entry.label) 中包含高权限放行项：\(riskyRules.prefix(4).joined(separator: ", "))。",
                            suggestion: "建议收窄通配符范围（例如限定到特定子命令如 Bash(git status:*)），避免全局放行 Shell。",
                            path: entry.url.path
                        ))
                    }
                }
            }
        }

        if !issueFound {
            findings.append(AgentFinding(
                dimension: .securityPrivacy,
                severity: .pass,
                title: "安全与隐私基线检查通过",
                detail: "未在 Claude 配置文件中发现明文密钥泄露、全局绕过权限或异常宽松的文件权限。"
            ))
        }

        return findings
    }

    // MARK: - Helpers

    private func commandExists(_ command: String, homeDirectory: URL) -> Bool {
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

    private func extractHookCommands(from entry: Any) -> [String] {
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

    private func extractLeadingLocalPath(from command: String, homeDirectory: URL) -> String? {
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

    private func expandTilde(_ path: String, homeDirectory: URL) -> String {
        if path == "~" { return homeDirectory.path }
        if path.hasPrefix("~/") {
            return homeDirectory.appendingPathComponent(String(path.dropFirst(2))).path
        }
        return path
    }

    private func isBroadRiskyRule(_ rule: String) -> Bool {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        let exactRisky: Set<String> = [
            "Bash", "Bash(*)", "Bash(:*)", "Bash(*:*)",
            "Write", "Write(*)", "Edit", "Edit(*)", "*"
        ]
        if exactRisky.contains(trimmed) { return true }
        if trimmed.hasPrefix("Bash(rm ") || trimmed.hasPrefix("Bash(sudo ") || trimmed.hasPrefix("Bash(curl ") {
            return true
        }
        return false
    }

    /// Detects common API key / token patterns and returns masked previews only.
    private func detectMaskedSecrets(in text: String) -> [String] {
        let patterns: [(label: String, regex: String)] = [
            ("Anthropic Key", #"sk-ant-[A-Za-z0-9_\-]{16,}"#),
            ("OpenAI/SK Key", #"sk-(?:proj-|live-)?[A-Za-z0-9_\-]{20,}"#),
            ("GitHub Token", #"gh[pousr]_[A-Za-z0-9]{20,}"#),
            ("AWS Key", #"AKIA[0-9A-Z]{16}"#),
            ("Slack Token", #"xox[baprs]-[A-Za-z0-9\-]{16,}"#)
        ]
        var masked: [String] = []
        var seen: Set<String> = []
        let nsRange = NSRange(text.startIndex..., in: text)

        for (label, pattern) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: nsRange) {
                guard let range = Range(match.range, in: text) else { continue }
                let raw = String(text[range])
                if seen.contains(raw) { continue }
                seen.insert(raw)
                let prefix = String(raw.prefix(6))
                let suffix = String(raw.suffix(3))
                masked.append("\(label)(\(prefix)***\(suffix))")
            }
        }
        return masked
    }

    private func formatBytes(_ bytes: UInt64) -> String {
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

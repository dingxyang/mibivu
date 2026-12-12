import DiskCore
import Foundation

public struct ClaudeInspector: AgentInspectorProvider, Sendable {
    public typealias ProcessScanner = @Sendable () -> [AgentProcessInfo]

    public let kind: AgentKind = .claude

    private let applicationsDirectories: [URL]?
    private let processScanner: ProcessScanner?

    private static let storageSpecs: [AgentStorageSpec] = [
        AgentStorageSpec(
            name: "Claude Code 调试日志",
            description: "~/.claude/debug 中的调试日志文件，可安全清理",
            relativePath: ".claude/debug",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Claude Code 运行日志",
            description: "~/.claude/logs 中的运行日志，清理不影响配置与历史",
            relativePath: ".claude/logs",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Claude Code 粘贴缓存",
            description: "~/.claude/paste-cache 中的长文本粘贴缓存",
            relativePath: ".claude/paste-cache",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Claude Code Shell 快照",
            description: "~/.claude/shell-snapshots 中的终端环境快照，重开会自动生成",
            relativePath: ".claude/shell-snapshots",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Claude Code 内部缓存",
            description: "~/.claude/cache 中的临时缓存数据",
            relativePath: ".claude/cache",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Claude Code Statsig 缓存",
            description: "~/.claude/statsig 中的特性开关本地缓存",
            relativePath: ".claude/statsig",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Claude Code 任务缓存",
            description: "~/.claude/todos 中的历史任务状态文件",
            relativePath: ".claude/todos",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Claude Code 会话历史 (projects)",
            description: "~/.claude/projects 中的对话记录 JSONL，建议确认后再清理",
            relativePath: ".claude/projects",
            safety: .caution
        ),
        AgentStorageSpec(
            name: "Claude Code 文件快照 (file-history)",
            description: "~/.claude/file-history 中的编辑撤销快照，建议确认后再清理",
            relativePath: ".claude/file-history",
            safety: .caution
        ),
        AgentStorageSpec(
            name: "Claude Desktop 缓存",
            description: "Library/Caches/com.anthropic.claudefordesktop 本地缓存",
            relativePath: "Library/Caches/com.anthropic.claudefordesktop",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Claude Desktop 更新器缓存",
            description: "Library/Caches/com.anthropic.claudefordesktop.ShipIt 安装包缓存",
            relativePath: "Library/Caches/com.anthropic.claudefordesktop.ShipIt",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Claude Desktop 日志",
            description: "Library/Logs/Claude 中的桌面端运行日志",
            relativePath: "Library/Logs/Claude",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Claude Desktop Electron 缓存",
            description: "Application Support/Claude/Cache 网页资源缓存",
            relativePath: "Library/Application Support/Claude/Cache",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Claude Desktop Code Cache",
            description: "Application Support/Claude/Code Cache 脚本编译缓存",
            relativePath: "Library/Application Support/Claude/Code Cache",
            safety: .safe
        ),
        AgentStorageSpec(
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
        let storageResult = AgentInspectorSupport.inspectStorage(
            agentName: "Claude",
            specs: Self.storageSpecs,
            homeDirectory: homeDirectory
        )
        findings.append(contentsOf: storageResult.findings)

        // 3. 运行状态与资源监控
        progress?(.runtimeProcess, "正在检测运行中的 Claude 进程与资源占用…")
        let liveProcesses = processScanner?() ?? scanLiveClaudeProcesses()
        let processResult = AgentInspectorSupport.inspectProcesses(agentName: "Claude", processes: liveProcesses)
        findings.append(contentsOf: processResult.findings)

        // 4. 安全性与隐私检查
        progress?(.securityPrivacy, "正在执行凭据暴露、权限规则与文件权限安全检查…")
        let securityFindings = inspectSecurityAndPrivacy(homeDirectory: homeDirectory)
        findings.append(contentsOf: securityFindings)

        return AgentInspectionReport(
            agent: .claude,
            inspectedAt: Date(),
            environment: environment,
            findings: AgentInspectorSupport.sortFindings(findings),
            storageItems: storageResult.items,
            processes: processResult.processes,
            components: components
        )
    }

    /// Safely moves selected Agent storage items to Trash via `DiskCore.SafeTrash`.
    public static func cleanStorage(
        items: [AgentStorageItem],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        progress: (@Sendable (Int, Int, AgentStorageItem) -> Void)? = nil
    ) async -> AgentCleanupReport {
        await AgentInspectorActions.cleanStorage(items: items, homeDirectory: homeDirectory, progress: progress)
    }

    /// Sends SIGTERM to an Agent-related process (caller must confirm with user first).
    public static func terminateProcess(pid: Int32) -> Bool {
        AgentInspectorActions.terminateProcess(pid: pid)
    }

    public static func terminateProcess(_ process: AgentProcessInfo) -> Bool {
        AgentInspectorActions.terminateProcess(process)
    }

    // MARK: - Environment Detection

    private func detectEnvironment(homeDirectory: URL) -> AgentEnvironmentSummary {
        let claudeDir = homeDirectory.appendingPathComponent(".claude")
        let configExists = FileManager.default.fileExists(atPath: claudeDir.path)

        let cliPath = AgentInspectorSupport.findExecutable(
            named: "claude",
            extraCandidates: [homeDirectory.appendingPathComponent(".claude/local/claude").path],
            homeDirectory: homeDirectory
        )
        let desktopPath = AgentInspectorSupport.findDesktopApp(
            names: ["Claude.app"],
            applicationsDirectories: applicationsDirectories,
            homeDirectory: homeDirectory
        )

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

        let parsedConfigs = AgentInspectorSupport.loadJSONConfigs(
            files: jsonConfigFiles,
            agentName: "Claude",
            findings: &findings
        )

        AgentInspectorSupport.auditMCPServers(
            from: parsedConfigs,
            homeDirectory: homeDirectory,
            findings: &findings,
            components: &components
        )

        let settingsConfigs = parsedConfigs.filter { $0.label.hasPrefix("settings") }
        AgentInspectorSupport.auditHooks(
            from: settingsConfigs,
            agentName: "Claude",
            homeDirectory: homeDirectory,
            findings: &findings,
            components: &components
        )

        let claudeDir = homeDirectory.appendingPathComponent(".claude")
        AgentInspectorSupport.inspectMarkdownComponentDir(
            dir: claudeDir.appendingPathComponent("skills"),
            kind: .skill,
            expectsSkillFolder: true,
            findings: &findings,
            components: &components
        )
        AgentInspectorSupport.inspectMarkdownComponentDir(
            dir: claudeDir.appendingPathComponent("commands"),
            kind: .command,
            expectsSkillFolder: false,
            findings: &findings,
            components: &components
        )
        AgentInspectorSupport.inspectMarkdownComponentDir(
            dir: claudeDir.appendingPathComponent("agents"),
            kind: .customAgent,
            expectsSkillFolder: false,
            findings: &findings,
            components: &components
        )

        AgentInspectorSupport.auditInstructionFile(
            url: claudeDir.appendingPathComponent("CLAUDE.md"),
            name: "CLAUDE.md",
            source: "~/.claude",
            findings: &findings,
            components: &components
        )

        return (findings, components)
    }

    // MARK: - Dimension 3: Live Processes

    public func scanLiveClaudeProcesses() -> [AgentProcessInfo] {
        AgentInspectorSupport.scanLiveProcesses { path in
            classifyClaudeExecutable(path: path)
        }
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

        let sensitiveFiles: [(label: String, url: URL, isCredentialStore: Bool)] = [
            ("~/.claude/settings.json", homeDirectory.appendingPathComponent(".claude/settings.json"), false),
            ("~/.claude/settings.local.json", homeDirectory.appendingPathComponent(".claude/settings.local.json"), false),
            ("~/.claude.json", homeDirectory.appendingPathComponent(".claude.json"), false),
            ("~/.claude/.credentials.json", homeDirectory.appendingPathComponent(".claude/.credentials.json"), true),
            ("claude_desktop_config.json", homeDirectory.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json"), false)
        ]

        AgentInspectorSupport.auditFilePermissions(
            files: sensitiveFiles,
            findings: &findings,
            issueFound: &issueFound
        )

        for entry in sensitiveFiles where !entry.isCredentialStore {
            guard fm.fileExists(atPath: entry.url.path),
                  let text = try? String(contentsOf: entry.url, encoding: .utf8) else { continue }

            let secretMatches = AgentInspectorSupport.detectMaskedSecrets(in: text)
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
}

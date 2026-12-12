import DiskCore
import Foundation

public struct CodexInspector: AgentInspectorProvider, Sendable {
    public typealias ProcessScanner = @Sendable () -> [AgentProcessInfo]

    public let kind: AgentKind = .codex

    private let applicationsDirectories: [URL]?
    private let processScanner: ProcessScanner?

    private static let storageSpecs: [AgentStorageSpec] = [
        AgentStorageSpec(
            name: "Codex 运行日志 (log)",
            description: "~/.codex/log 中的 CLI 运行与调试日志，可安全清理",
            relativePath: ".codex/log",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Codex 运行日志 (logs)",
            description: "~/.codex/logs 中的日志文件，清理不影响配置与历史",
            relativePath: ".codex/logs",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Codex 临时文件",
            description: "~/.codex/tmp 中的临时工作文件，可安全清理",
            relativePath: ".codex/tmp",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Codex 本地缓存",
            description: "~/.codex/cache 中的临时缓存数据",
            relativePath: ".codex/cache",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Codex Shell 快照",
            description: "~/.codex/shell_snapshots 中的终端环境快照，重开会自动生成",
            relativePath: ".codex/shell_snapshots",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Codex 会话历史 (sessions)",
            description: "~/.codex/sessions 中的对话记录 JSONL，建议确认后再清理",
            relativePath: ".codex/sessions",
            safety: .caution
        ),
        AgentStorageSpec(
            name: "Codex 归档会话 (archived_sessions)",
            description: "~/.codex/archived_sessions 中的归档对话记录，建议确认后再清理",
            relativePath: ".codex/archived_sessions",
            safety: .caution
        ),
        AgentStorageSpec(
            name: "Codex 命令历史 (history.jsonl)",
            description: "~/.codex/history.jsonl 中的交互输入历史，建议确认后再清理",
            relativePath: ".codex/history.jsonl",
            safety: .caution
        ),
        AgentStorageSpec(
            name: "Codex Desktop 缓存",
            description: "Library/Caches/com.openai.codex 桌面端本地缓存",
            relativePath: "Library/Caches/com.openai.codex",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Codex Desktop 日志",
            description: "Library/Logs/Codex 桌面端运行日志",
            relativePath: "Library/Logs/Codex",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Codex Desktop Electron 缓存",
            description: "Library/Application Support/Codex/Cache 网页资源缓存",
            relativePath: "Library/Application Support/Codex/Cache",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Codex Desktop Code Cache",
            description: "Library/Application Support/Codex/Code Cache 脚本编译缓存",
            relativePath: "Library/Application Support/Codex/Code Cache",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Codex Desktop GPU 缓存",
            description: "Library/Application Support/Codex/GPUCache 渲染缓存",
            relativePath: "Library/Application Support/Codex/GPUCache",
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

        progress?(.configHealth, "正在检查 Codex 配置、MCP Server、Skills 与全局指令…")
        let configResult = inspectConfigAndHealth(homeDirectory: homeDirectory, environment: environment)
        findings.append(contentsOf: configResult.findings)
        components.append(contentsOf: configResult.components)

        progress?(.diskCleanup, "正在扫描 Codex 日志、缓存与会话占用…")
        let storageResult = AgentInspectorSupport.inspectStorage(
            agentName: "Codex",
            specs: Self.storageSpecs,
            homeDirectory: homeDirectory
        )
        findings.append(contentsOf: storageResult.findings)

        progress?(.runtimeProcess, "正在检测运行中的 Codex 进程与资源占用…")
        let processes = processScanner?() ?? scanLiveCodexProcesses()
        let processResult = AgentInspectorSupport.inspectProcesses(agentName: "Codex", processes: processes)
        findings.append(contentsOf: processResult.findings)

        progress?(.securityPrivacy, "正在执行 Codex 凭据暴露、审批策略与文件权限检查…")
        let securityFindings = inspectSecurityAndPrivacy(homeDirectory: homeDirectory)
        findings.append(contentsOf: securityFindings)

        return AgentInspectionReport(
            agent: .codex,
            inspectedAt: Date(),
            environment: environment,
            findings: AgentInspectorSupport.sortFindings(findings),
            storageItems: storageResult.items,
            processes: processResult.processes,
            components: components
        )
    }

    // MARK: - Environment Detection

    private func detectEnvironment(homeDirectory: URL) -> AgentEnvironmentSummary {
        let fm = FileManager.default
        let codexDir = homeDirectory.appendingPathComponent(".codex")
        let configExists = fm.fileExists(atPath: codexDir.path)

        let cliPath = AgentInspectorSupport.findExecutable(
            named: "codex",
            extraCandidates: [
                homeDirectory.appendingPathComponent(".codex/bin/codex").path
            ],
            homeDirectory: homeDirectory
        )
        let desktopPath = AgentInspectorSupport.findDesktopApp(
            names: ["Codex.app"],
            applicationsDirectories: applicationsDirectories,
            homeDirectory: homeDirectory
        )

        return AgentEnvironmentSummary(
            cliInstalled: cliPath != nil,
            cliPath: cliPath,
            desktopInstalled: desktopPath != nil,
            desktopPath: desktopPath,
            configDirectoryExists: configExists,
            configDirectoryPath: codexDir.path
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
                title: "未检测到本机 Codex 安装或配置",
                detail: "未找到 Codex CLI、Codex.app 或 ~/.codex 配置目录。",
                suggestion: "如尚未安装，可通过 npm i -g @openai/codex 或官方渠道安装 Codex。",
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
            installedParts.append("仅存在配置目录 ~/.codex")
        }
        findings.append(AgentFinding(
            dimension: .configHealth,
            severity: .pass,
            title: "已检测到 Codex 环境",
            detail: installedParts.joined(separator: " · "),
            path: environment.cliPath ?? environment.desktopPath ?? environment.configDirectoryPath
        ))

        let codexDir = homeDirectory.appendingPathComponent(".codex")
        let configTOML = codexDir.appendingPathComponent("config.toml")
        if fm.fileExists(atPath: configTOML.path),
           let text = try? String(contentsOf: configTOML, encoding: .utf8) {
            let parsed = AgentInspectorSupport.parseSimpleTOML(text)
            if let syntaxError = parsed.syntaxError {
                findings.append(AgentFinding(
                    dimension: .configHealth,
                    severity: .critical,
                    title: "TOML 语法错误：config.toml",
                    detail: syntaxError,
                    suggestion: "检查 ~/.codex/config.toml 的表头括号与字符串引号是否闭合。",
                    path: configTOML.path
                ))
            } else {
                auditTOMLMCPServers(
                    parsed: parsed,
                    configURL: configTOML,
                    homeDirectory: homeDirectory,
                    findings: &findings,
                    components: &components
                )
            }
        }

        // Optional JSON configs
        let jsonFiles: [(label: String, url: URL)] = [
            ("settings.json", codexDir.appendingPathComponent("settings.json"))
        ]
        let parsedJSON = AgentInspectorSupport.loadJSONConfigs(files: jsonFiles, agentName: "Codex", findings: &findings)
        AgentInspectorSupport.auditMCPServers(
            from: parsedJSON,
            homeDirectory: homeDirectory,
            findings: &findings,
            components: &components
        )

        // Skills, Prompts/Commands, Global AGENTS.md
        AgentInspectorSupport.inspectMarkdownComponentDir(
            dir: codexDir.appendingPathComponent("skills"),
            kind: .skill,
            expectsSkillFolder: true,
            findings: &findings,
            components: &components
        )
        AgentInspectorSupport.inspectMarkdownComponentDir(
            dir: codexDir.appendingPathComponent("prompts"),
            kind: .command,
            expectsSkillFolder: false,
            findings: &findings,
            components: &components
        )
        AgentInspectorSupport.auditInstructionFile(
            url: codexDir.appendingPathComponent("AGENTS.md"),
            name: "AGENTS.md",
            source: "~/.codex",
            findings: &findings,
            components: &components
        )

        return (findings, components)
    }

    private func auditTOMLMCPServers(
        parsed: AgentInspectorSupport.ParsedTOML,
        configURL: URL,
        homeDirectory: URL,
        findings: inout [AgentFinding],
        components: inout [AgentComponentItem]
    ) {
        let prefix = "mcp_servers."
        var mcpCount = 0
        var brokenCount = 0

        for (section, values) in parsed.sections.sorted(by: { $0.key < $1.key }) where section.hasPrefix(prefix) {
            let name = String(section.dropFirst(prefix.count))
            // Ignore nested subtables like mcp_servers.foo.env
            if name.contains(".") { continue }
            mcpCount += 1

            if let urlStr = values["url"] {
                let isValidURL = URL(string: urlStr)?.scheme != nil
                let status: AgentComponentStatus = isValidURL ? .healthy : .error
                if !isValidURL {
                    brokenCount += 1
                    findings.append(AgentFinding(
                        dimension: .configHealth,
                        severity: .warning,
                        title: "MCP Server URL 无效：\(name)",
                        detail: "远程地址「\(urlStr)」缺少合法协议头。",
                        suggestion: "确认配置为有效的 http:// 或 https:// 地址。",
                        path: configURL.path
                    ))
                }
                components.append(AgentComponentItem(
                    kind: .mcpServer,
                    name: name,
                    source: "config.toml",
                    detail: "远程端点 \(urlStr)",
                    status: status,
                    path: configURL.path
                ))
            } else if let command = values["command"] {
                let exists = AgentInspectorSupport.commandExists(command, homeDirectory: homeDirectory)
                let status: AgentComponentStatus = exists ? .healthy : .warning
                if !exists {
                    brokenCount += 1
                    findings.append(AgentFinding(
                        dimension: .configHealth,
                        severity: .warning,
                        title: "MCP Server 启动命令不可用：\(name)",
                        detail: "未在常见路径找到可执行文件「\(command)」（来源：config.toml）。",
                        suggestion: "检查命令路径是否正确，或确认对应的工具已安装。",
                        path: configURL.path
                    ))
                }
                components.append(AgentComponentItem(
                    kind: .mcpServer,
                    name: name,
                    source: "config.toml",
                    detail: "命令 \(command)",
                    status: status,
                    path: configURL.path
                ))
            } else {
                brokenCount += 1
                findings.append(AgentFinding(
                    dimension: .configHealth,
                    severity: .warning,
                    title: "MCP Server 缺少启动配置：\(name)",
                    detail: "既未配置 command，也未配置 url。",
                    suggestion: "补全 [mcp_servers.\(name)] 的 command 或 url 字段。",
                    path: configURL.path
                ))
                components.append(AgentComponentItem(
                    kind: .mcpServer,
                    name: name,
                    source: "config.toml",
                    detail: "缺少 command / url",
                    status: .error,
                    path: configURL.path
                ))
            }
        }

        if mcpCount > 0 && brokenCount == 0 {
            findings.append(AgentFinding(
                dimension: .configHealth,
                severity: .pass,
                title: "MCP Server 配置健康（共 \(mcpCount) 个）",
                detail: "config.toml 中所有已配置的 MCP Server 均具备有效命令或远程端点。"
            ))
        }
    }

    // MARK: - Dimension 3: Runtime Processes

    public func scanLiveCodexProcesses() -> [AgentProcessInfo] {
        AgentInspectorSupport.scanLiveProcesses { path in
            let lower = path.lowercased()
            let fileName = (path as NSString).lastPathComponent.lowercased()
            if lower.contains("/codex.app/contents/macos/") {
                return .desktopMain
            }
            if lower.contains("/codex.app/") {
                return .desktopHelper
            }
            if fileName == "codex" || lower.contains("/@openai/codex/") {
                return .cli
            }
            return nil
        }
    }

    // MARK: - Dimension 4: Security & Privacy

    private func inspectSecurityAndPrivacy(homeDirectory: URL) -> [AgentFinding] {
        let fm = FileManager.default
        let codexDir = homeDirectory.appendingPathComponent(".codex")
        var findings: [AgentFinding] = []
        var issueFound = false

        let sensitiveFiles: [(label: String, url: URL, isCredentialStore: Bool)] = [
            ("~/.codex/auth.json", codexDir.appendingPathComponent("auth.json"), true),
            ("~/.codex/config.toml", codexDir.appendingPathComponent("config.toml"), false),
            ("~/.codex/settings.json", codexDir.appendingPathComponent("settings.json"), false)
        ]

        AgentInspectorSupport.auditFilePermissions(files: sensitiveFiles, findings: &findings, issueFound: &issueFound)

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
                    suggestion: "避免在配置文件中硬编码明文密钥，建议改用系统环境变量或 codex login。",
                    path: entry.url.path
                ))
            }

            if entry.url.pathExtension.lowercased() == "toml" {
                let parsed = AgentInspectorSupport.parseSimpleTOML(text)
                if parsed.topLevel["approval_policy"] == "never" {
                    issueFound = true
                    findings.append(AgentFinding(
                        dimension: .securityPrivacy,
                        severity: .critical,
                        title: "已全局关闭命令审批（approval_policy = never）",
                        detail: "\(entry.label) 配置了 approval_policy = \"never\"，Codex 将不经确认直接执行工具与命令。",
                        suggestion: "除非处于受控隔离环境，否则建议改为 on-request 或 untrusted。",
                        path: entry.url.path
                    ))
                }
                if parsed.topLevel["sandbox_mode"] == "danger-full-access" {
                    issueFound = true
                    findings.append(AgentFinding(
                        dimension: .securityPrivacy,
                        severity: .critical,
                        title: "沙箱模式为完全开放（sandbox_mode = danger-full-access）",
                        detail: "\(entry.label) 配置了 sandbox_mode = \"danger-full-access\"，取消了文件系统与网络沙箱限制。",
                        suggestion: "建议改为 workspace-write 或 read-only，降低误操作与越权风险。",
                        path: entry.url.path
                    ))
                }
            }
        }

        if !issueFound {
            findings.append(AgentFinding(
                dimension: .securityPrivacy,
                severity: .pass,
                title: "安全与隐私基线检查通过",
                detail: "未在 Codex 配置文件中发现明文密钥泄露、危险免审批配置或异常宽松的文件权限。"
            ))
        }

        return findings
    }
}

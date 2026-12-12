import DiskCore
import Foundation

public struct AgyInspector: AgentInspectorProvider, Sendable {
    public typealias ProcessScanner = @Sendable () -> [AgentProcessInfo]

    public let kind: AgentKind = .agy

    private let applicationsDirectories: [URL]?
    private let processScanner: ProcessScanner?

    private static let storageSpecs: [AgentStorageSpec] = [
        AgentStorageSpec(
            name: "Antigravity 运行日志",
            description: "~/.gemini/antigravity/logs 中的运行与调试日志，可安全清理",
            relativePath: ".gemini/antigravity/logs",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Antigravity 本地缓存",
            description: "~/.gemini/antigravity/cache 中的临时缓存数据",
            relativePath: ".gemini/antigravity/cache",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Antigravity 会话产物 (brain)",
            description: "~/.gemini/antigravity/brain 中的任务产物与运行记录，建议确认后再清理",
            relativePath: ".gemini/antigravity/brain",
            safety: .caution
        ),
        AgentStorageSpec(
            name: "Antigravity 对话历史 (conversations)",
            description: "~/.gemini/antigravity/conversations 中的历史会话记录，建议确认后再清理",
            relativePath: ".gemini/antigravity/conversations",
            safety: .caution
        ),
        AgentStorageSpec(
            name: "Antigravity 浏览器录制",
            description: "~/.gemini/antigravity/browser_recordings 中的浏览器操作录屏与截图，建议确认后再清理",
            relativePath: ".gemini/antigravity/browser_recordings",
            safety: .caution
        ),
        AgentStorageSpec(
            name: "Antigravity IDE 缓存",
            description: "Library/Caches/com.google.antigravity 本地缓存",
            relativePath: "Library/Caches/com.google.antigravity",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Antigravity IDE 日志",
            description: "Library/Logs/Antigravity 桌面端运行日志",
            relativePath: "Library/Logs/Antigravity",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Antigravity IDE Web 缓存",
            description: "Library/Application Support/Antigravity/Cache 网页资源缓存",
            relativePath: "Library/Application Support/Antigravity/Cache",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Antigravity IDE CachedData",
            description: "Library/Application Support/Antigravity/CachedData 字节码缓存",
            relativePath: "Library/Application Support/Antigravity/CachedData",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Antigravity IDE Code Cache",
            description: "Library/Application Support/Antigravity/Code Cache 脚本编译缓存",
            relativePath: "Library/Application Support/Antigravity/Code Cache",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Antigravity IDE GPU 缓存",
            description: "Library/Application Support/Antigravity/GPUCache 渲染缓存",
            relativePath: "Library/Application Support/Antigravity/GPUCache",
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

        progress?(.configHealth, "正在检查 AGY / Antigravity 配置、MCP、Skills 与 Workflows…")
        let configResult = inspectConfigAndHealth(homeDirectory: homeDirectory, environment: environment)
        findings.append(contentsOf: configResult.findings)
        components.append(contentsOf: configResult.components)

        progress?(.diskCleanup, "正在扫描 AGY / Antigravity 缓存、日志与会话产物…")
        let storageResult = AgentInspectorSupport.inspectStorage(
            agentName: "AGY",
            specs: Self.storageSpecs,
            homeDirectory: homeDirectory
        )
        findings.append(contentsOf: storageResult.findings)

        progress?(.runtimeProcess, "正在检测运行中的 AGY / Antigravity 进程与资源占用…")
        let processes = processScanner?() ?? scanLiveAgyProcesses()
        let processResult = AgentInspectorSupport.inspectProcesses(agentName: "AGY", processes: processes)
        findings.append(contentsOf: processResult.findings)

        progress?(.securityPrivacy, "正在执行 AGY 凭据暴露、自动审批与文件权限安全检查…")
        let securityFindings = inspectSecurityAndPrivacy(homeDirectory: homeDirectory)
        findings.append(contentsOf: securityFindings)

        return AgentInspectionReport(
            agent: .agy,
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
        let agyDir = homeDirectory.appendingPathComponent(".gemini/antigravity")
        let configExists = fm.fileExists(atPath: agyDir.path)

        let cliPath = AgentInspectorSupport.findExecutable(
            named: "agy",
            extraCandidates: [
                homeDirectory.appendingPathComponent(".antigravity/bin/agy").path,
                "/Applications/Antigravity.app/Contents/Resources/app/bin/agy",
                homeDirectory.appendingPathComponent("Applications/Antigravity.app/Contents/Resources/app/bin/agy").path
            ],
            homeDirectory: homeDirectory
        )
        let desktopPath = AgentInspectorSupport.findDesktopApp(
            names: ["Antigravity.app"],
            applicationsDirectories: applicationsDirectories,
            homeDirectory: homeDirectory
        )

        return AgentEnvironmentSummary(
            cliInstalled: cliPath != nil,
            cliPath: cliPath,
            desktopInstalled: desktopPath != nil,
            desktopPath: desktopPath,
            configDirectoryExists: configExists,
            configDirectoryPath: agyDir.path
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
                title: "未检测到本机 AGY / Antigravity 安装或配置",
                detail: "未找到 agy CLI、Antigravity.app 或 ~/.gemini/antigravity 配置目录。",
                suggestion: "如尚未安装，可通过官方渠道安装 Antigravity IDE 或 agy CLI。",
                path: environment.configDirectoryPath
            ))
            return (findings, components)
        }

        var installedParts: [String] = []
        if let cliPath = environment.cliPath {
            installedParts.append("CLI (\(cliPath))")
        }
        if let desktopPath = environment.desktopPath {
            installedParts.append("IDE (\(desktopPath))")
        }
        if installedParts.isEmpty && environment.configDirectoryExists {
            installedParts.append("仅存在配置目录 ~/.gemini/antigravity")
        }
        findings.append(AgentFinding(
            dimension: .configHealth,
            severity: .pass,
            title: "已检测到 AGY / Antigravity 环境",
            detail: installedParts.joined(separator: " · "),
            path: environment.cliPath ?? environment.desktopPath ?? environment.configDirectoryPath
        ))

        let agyDir = homeDirectory.appendingPathComponent(".gemini/antigravity")
        let jsonConfigFiles: [(label: String, url: URL)] = [
            ("mcp_config.json", agyDir.appendingPathComponent("mcp_config.json")),
            ("settings.json", agyDir.appendingPathComponent("settings.json")),
            ("Antigravity User/settings.json", homeDirectory.appendingPathComponent("Library/Application Support/Antigravity/User/settings.json"))
        ]

        let parsedConfigs = AgentInspectorSupport.loadJSONConfigs(
            files: jsonConfigFiles,
            agentName: "AGY",
            findings: &findings
        )

        AgentInspectorSupport.auditMCPServers(
            from: parsedConfigs,
            homeDirectory: homeDirectory,
            findings: &findings,
            components: &components
        )
        AgentInspectorSupport.auditHooks(
            from: parsedConfigs,
            agentName: "AGY",
            homeDirectory: homeDirectory,
            findings: &findings,
            components: &components
        )

        // Skills, Workflows, Rules, Global GEMINI.md
        AgentInspectorSupport.inspectMarkdownComponentDir(
            dir: agyDir.appendingPathComponent("skills"),
            kind: .skill,
            expectsSkillFolder: true,
            sourceLabel: "antigravity/skills",
            findings: &findings,
            components: &components
        )
        AgentInspectorSupport.inspectMarkdownComponentDir(
            dir: homeDirectory.appendingPathComponent(".gemini/config/skills"),
            kind: .skill,
            expectsSkillFolder: true,
            sourceLabel: "config/skills",
            findings: &findings,
            components: &components
        )
        AgentInspectorSupport.inspectMarkdownComponentDir(
            dir: agyDir.appendingPathComponent("global_workflows"),
            kind: .command,
            expectsSkillFolder: false,
            sourceLabel: "global_workflows",
            findings: &findings,
            components: &components
        )
        AgentInspectorSupport.inspectMarkdownComponentDir(
            dir: agyDir.appendingPathComponent("rules"),
            kind: .instructionFile,
            expectsSkillFolder: false,
            sourceLabel: "rules",
            findings: &findings,
            components: &components
        )
        AgentInspectorSupport.auditInstructionFile(
            url: homeDirectory.appendingPathComponent(".gemini/GEMINI.md"),
            name: "GEMINI.md",
            source: "~/.gemini",
            findings: &findings,
            components: &components
        )

        return (findings, components)
    }

    // MARK: - Dimension 3: Runtime Processes

    public func scanLiveAgyProcesses() -> [AgentProcessInfo] {
        AgentInspectorSupport.scanLiveProcesses { path in
            let lower = path.lowercased()
            let fileName = (path as NSString).lastPathComponent.lowercased()
            if lower.contains("/antigravity.app/contents/macos/") {
                return .desktopMain
            }
            if lower.contains("/antigravity.app/") {
                return .desktopHelper
            }
            if fileName == "agy" || lower.contains("/.gemini/antigravity/") || lower.contains("/.antigravity/") {
                return .cli
            }
            return nil
        }
    }

    // MARK: - Dimension 4: Security & Privacy

    private func inspectSecurityAndPrivacy(homeDirectory: URL) -> [AgentFinding] {
        let fm = FileManager.default
        let agyDir = homeDirectory.appendingPathComponent(".gemini/antigravity")
        var findings: [AgentFinding] = []
        var issueFound = false

        let sensitiveFiles: [(label: String, url: URL, isCredentialStore: Bool)] = [
            ("~/.gemini/antigravity/mcp_config.json", agyDir.appendingPathComponent("mcp_config.json"), false),
            ("~/.gemini/antigravity/settings.json", agyDir.appendingPathComponent("settings.json"), false),
            ("Antigravity User/settings.json", homeDirectory.appendingPathComponent("Library/Application Support/Antigravity/User/settings.json"), false)
        ]

        AgentInspectorSupport.auditFilePermissions(files: sensitiveFiles, findings: &findings, issueFound: &issueFound)

        for entry in sensitiveFiles {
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
                    suggestion: "避免在配置文件中硬编码明文密钥，建议改用环境变量或插件账号托管。",
                    path: entry.url.path
                ))
            }

            guard let data = text.data(using: .utf8),
                  let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }

            if (dict["dangerouslySkipPermissions"] as? Bool) == true
                || (dict["yolo"] as? Bool) == true
                || (dict["autoApproveAll"] as? Bool) == true {
                issueFound = true
                findings.append(AgentFinding(
                    dimension: .securityPrivacy,
                    severity: .critical,
                    title: "已启用全局免审批自动执行模式",
                    detail: "\(entry.label) 开启了全局跳过权限审批选项，Agent 可无确认执行高风险命令。",
                    suggestion: "除非处于受控隔离环境，否则建议关闭全局免审批并按需授权。",
                    path: entry.url.path
                ))
            }
        }

        if !issueFound {
            findings.append(AgentFinding(
                dimension: .securityPrivacy,
                severity: .pass,
                title: "安全与隐私基线检查通过",
                detail: "未在 AGY / Antigravity 配置文件中发现明文密钥泄露、危险免审批配置或异常宽松的文件权限。"
            ))
        }

        return findings
    }
}

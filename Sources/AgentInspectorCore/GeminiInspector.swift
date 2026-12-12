import DiskCore
import Foundation

public struct GeminiInspector: AgentInspectorProvider, Sendable {
    public typealias ProcessScanner = @Sendable () -> [AgentProcessInfo]

    public let kind: AgentKind = .gemini

    private let processScanner: ProcessScanner?

    private static let storageSpecs: [AgentStorageSpec] = [
        AgentStorageSpec(
            name: "Gemini CLI 临时目录 (tmp)",
            description: "~/.gemini/tmp 中的会话临时文件与检查点缓存，可安全清理",
            relativePath: ".gemini/tmp",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Gemini CLI 运行日志",
            description: "~/.gemini/logs 中的运行日志文件，清理不影响配置",
            relativePath: ".gemini/logs",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Gemini CLI 本地缓存",
            description: "~/.gemini/cache 中的本地缓存数据",
            relativePath: ".gemini/cache",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Gemini CLI 系统缓存",
            description: "Library/Caches/gemini-cli 中的系统缓存数据",
            relativePath: "Library/Caches/gemini-cli",
            safety: .safe
        ),
        AgentStorageSpec(
            name: "Gemini CLI 会话历史 (history)",
            description: "~/.gemini/history 中的历史记录，建议确认后再清理",
            relativePath: ".gemini/history",
            safety: .caution
        )
    ]

    public init(processScanner: ProcessScanner? = nil) {
        self.processScanner = processScanner
    }

    public func inspect(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        progress: (@Sendable (AgentCheckDimension, String) -> Void)? = nil
    ) async -> AgentInspectionReport {
        let environment = detectEnvironment(homeDirectory: homeDirectory)
        var findings: [AgentFinding] = []
        var components: [AgentComponentItem] = []

        progress?(.configHealth, "正在检查 Gemini CLI 配置、MCP、Hooks、Skills 与全局指令…")
        let configResult = inspectConfigAndHealth(homeDirectory: homeDirectory, environment: environment)
        findings.append(contentsOf: configResult.findings)
        components.append(contentsOf: configResult.components)

        progress?(.diskCleanup, "正在扫描 Gemini CLI 临时文件、日志与历史占用…")
        let storageResult = AgentInspectorSupport.inspectStorage(
            agentName: "Gemini",
            specs: Self.storageSpecs,
            homeDirectory: homeDirectory
        )
        findings.append(contentsOf: storageResult.findings)

        progress?(.runtimeProcess, "正在检测运行中的 Gemini CLI 进程与资源占用…")
        let processes = processScanner?() ?? scanLiveGeminiProcesses()
        let processResult = AgentInspectorSupport.inspectProcesses(agentName: "Gemini", processes: processes)
        findings.append(contentsOf: processResult.findings)

        progress?(.securityPrivacy, "正在执行 Gemini CLI 凭据暴露、YOLO 模式与文件权限检查…")
        let securityFindings = inspectSecurityAndPrivacy(homeDirectory: homeDirectory)
        findings.append(contentsOf: securityFindings)

        return AgentInspectionReport(
            agent: .gemini,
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
        let geminiDir = homeDirectory.appendingPathComponent(".gemini")
        let configExists = fm.fileExists(atPath: geminiDir.path)

        let cliPath = AgentInspectorSupport.findExecutable(
            named: "gemini",
            homeDirectory: homeDirectory
        )

        return AgentEnvironmentSummary(
            cliInstalled: cliPath != nil,
            cliPath: cliPath,
            desktopInstalled: false,
            desktopPath: nil,
            configDirectoryExists: configExists,
            configDirectoryPath: geminiDir.path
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
                title: "未检测到本机 Gemini CLI 安装或配置",
                detail: "未找到 gemini CLI 或 ~/.gemini 配置目录。",
                suggestion: "如尚未安装，可通过 npm i -g @google/gemini-cli 或 Homebrew 安装 Gemini CLI。",
                path: environment.configDirectoryPath
            ))
            return (findings, components)
        }

        var installedParts: [String] = []
        if let cliPath = environment.cliPath {
            installedParts.append("CLI (\(cliPath))")
        }
        if installedParts.isEmpty && environment.configDirectoryExists {
            installedParts.append("仅存在配置目录 ~/.gemini")
        }
        findings.append(AgentFinding(
            dimension: .configHealth,
            severity: .pass,
            title: "已检测到 Gemini CLI 环境",
            detail: installedParts.joined(separator: " · "),
            path: environment.cliPath ?? environment.configDirectoryPath
        ))

        let geminiDir = homeDirectory.appendingPathComponent(".gemini")
        let jsonConfigFiles: [(label: String, url: URL)] = [
            ("settings.json", geminiDir.appendingPathComponent("settings.json"))
        ]
        let parsedConfigs = AgentInspectorSupport.loadJSONConfigs(
            files: jsonConfigFiles,
            agentName: "Gemini",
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
            agentName: "Gemini",
            homeDirectory: homeDirectory,
            findings: &findings,
            components: &components
        )

        // Skills, Commands (.md / .toml), Subagents, Global GEMINI.md
        AgentInspectorSupport.inspectMarkdownComponentDir(
            dir: geminiDir.appendingPathComponent("skills"),
            kind: .skill,
            expectsSkillFolder: true,
            findings: &findings,
            components: &components
        )
        AgentInspectorSupport.inspectMarkdownComponentDir(
            dir: geminiDir.appendingPathComponent("commands"),
            kind: .command,
            expectsSkillFolder: false,
            allowedExtensions: ["md", "toml"],
            findings: &findings,
            components: &components
        )
        AgentInspectorSupport.inspectMarkdownComponentDir(
            dir: geminiDir.appendingPathComponent("agents"),
            kind: .customAgent,
            expectsSkillFolder: false,
            findings: &findings,
            components: &components
        )
        AgentInspectorSupport.auditInstructionFile(
            url: geminiDir.appendingPathComponent("GEMINI.md"),
            name: "GEMINI.md",
            source: "~/.gemini",
            findings: &findings,
            components: &components
        )

        return (findings, components)
    }

    // MARK: - Dimension 3: Runtime Processes

    public func scanLiveGeminiProcesses() -> [AgentProcessInfo] {
        AgentInspectorSupport.scanLiveProcesses { path in
            let lower = path.lowercased()
            let fileName = (path as NSString).lastPathComponent.lowercased()
            if fileName == "gemini" || lower.contains("/@google/gemini-cli/") || lower.contains("gemini-cli") {
                return .cli
            }
            return nil
        }
    }

    // MARK: - Dimension 4: Security & Privacy

    private func inspectSecurityAndPrivacy(homeDirectory: URL) -> [AgentFinding] {
        let fm = FileManager.default
        let geminiDir = homeDirectory.appendingPathComponent(".gemini")
        var findings: [AgentFinding] = []
        var issueFound = false

        let sensitiveFiles: [(label: String, url: URL, isCredentialStore: Bool)] = [
            ("~/.gemini/oauth_creds.json", geminiDir.appendingPathComponent("oauth_creds.json"), true),
            ("~/.gemini/.env", geminiDir.appendingPathComponent(".env"), true),
            ("~/.gemini/settings.json", geminiDir.appendingPathComponent("settings.json"), false),
            ("~/.gemini/google_accounts.json", geminiDir.appendingPathComponent("google_accounts.json"), false)
        ]

        AgentInspectorSupport.auditFilePermissions(files: sensitiveFiles, findings: &findings, issueFound: &issueFound)

        let settingsURL = geminiDir.appendingPathComponent("settings.json")
        if fm.fileExists(atPath: settingsURL.path),
           let text = try? String(contentsOf: settingsURL, encoding: .utf8) {
            let secretMatches = AgentInspectorSupport.detectMaskedSecrets(in: text)
            if !secretMatches.isEmpty {
                issueFound = true
                let preview = secretMatches.prefix(3).joined(separator: "、")
                findings.append(AgentFinding(
                    dimension: .securityPrivacy,
                    severity: .critical,
                    title: "配置文件中存在明文凭据：~/.gemini/settings.json",
                    detail: "检测到 \(secretMatches.count) 处疑似明文 API Key / Token（已脱敏：\(preview)）。",
                    suggestion: "避免在 settings.json 中硬编码明文密钥，建议改用系统环境变量或 OAuth 登录。",
                    path: settingsURL.path
                ))
            }

            if let data = text.data(using: .utf8),
               let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                let yoloTop = (dict["yolo"] as? Bool) == true
                let approvalYolo = (dict["approvalMode"] as? String)?.lowercased() == "yolo"
                let toolsDict = dict["tools"] as? [String: Any]
                let autoAccept = (toolsDict?["autoAccept"] as? Bool) == true
                let generalDict = dict["general"] as? [String: Any]
                let generalYolo = (generalDict?["yolo"] as? Bool) == true

                if yoloTop || approvalYolo || generalYolo {
                    issueFound = true
                    findings.append(AgentFinding(
                        dimension: .securityPrivacy,
                        severity: .critical,
                        title: "已启用 Gemini YOLO 自动执行模式",
                        detail: "~/.gemini/settings.json 开启了 YOLO 模式，所有工具调用与 Shell 命令将跳过审批直接执行。",
                        suggestion: "除非处于受控隔离环境，否则建议关闭 yolo / approvalMode=yolo。",
                        path: settingsURL.path
                    ))
                } else if autoAccept {
                    issueFound = true
                    findings.append(AgentFinding(
                        dimension: .securityPrivacy,
                        severity: .warning,
                        title: "已开启 tools.autoAccept 自动放行",
                        detail: "~/.gemini/settings.json 配置了 tools.autoAccept = true，工具调用将自动通过确认。",
                        suggestion: "建议按需确认高风险写入与命令执行操作。",
                        path: settingsURL.path
                    ))
                }
            }
        }

        if !issueFound {
            findings.append(AgentFinding(
                dimension: .securityPrivacy,
                severity: .pass,
                title: "安全与隐私基线检查通过",
                detail: "未在 Gemini CLI 配置文件中发现明文密钥泄露、YOLO 免审批模式或异常宽松的文件权限。"
            ))
        }

        return findings
    }
}

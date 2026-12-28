import Foundation

public enum AgentKind: String, CaseIterable, Sendable, Identifiable, Codable {
    case claude
    case codex
    case agy
    case gemini

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .agy: "AGY"
        case .gemini: "Gemini"
        }
    }

    public var subtitle: String {
        switch self {
        case .claude: "Claude Code CLI 与 Claude Desktop"
        case .codex: "OpenAI Codex CLI 与 Codex Desktop"
        case .agy: "Antigravity CLI 与 Antigravity IDE"
        case .gemini: "Gemini CLI 终端助手"
        }
    }

    public var symbolName: String {
        switch self {
        case .claude: "sparkles.rectangle.stack"
        case .codex: "terminal"
        case .agy: "wand.and.stars"
        case .gemini: "sparkles"
        }
    }

    public var configDirectoryDisplayName: String {
        switch self {
        case .claude: "~/.claude"
        case .codex: "~/.codex"
        case .agy: "~/.gemini/antigravity"
        case .gemini: "~/.gemini"
        }
    }
}

public enum AgentCheckDimension: String, CaseIterable, Sendable, Identifiable, Codable {
    case configHealth
    case diskCleanup
    case runtimeProcess
    case securityPrivacy

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .configHealth: "配置与健康"
        case .diskCleanup: "磁盘与缓存"
        case .runtimeProcess: "运行与资源"
        case .securityPrivacy: "安全与隐私"
        }
    }

    public var symbolName: String {
        switch self {
        case .configHealth: "gearshape.2"
        case .diskCleanup: "internaldrive"
        case .runtimeProcess: "cpu"
        case .securityPrivacy: "lock.shield"
        }
    }
}

public enum AgentFindingSeverity: Int, Comparable, Sendable, CaseIterable, Codable {
    case critical = 0
    case warning = 1
    case info = 2
    case pass = 3

    public static func < (lhs: AgentFindingSeverity, rhs: AgentFindingSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .critical: "严重"
        case .warning: "警告"
        case .info: "提示"
        case .pass: "正常"
        }
    }
}

public struct AgentFinding: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let dimension: AgentCheckDimension
    public let severity: AgentFindingSeverity
    public let title: String
    public let detail: String
    public let suggestion: String?
    public let path: String?

    public init(
        id: String = UUID().uuidString,
        dimension: AgentCheckDimension,
        severity: AgentFindingSeverity,
        title: String,
        detail: String,
        suggestion: String? = nil,
        path: String? = nil
    ) {
        self.id = id
        self.dimension = dimension
        self.severity = severity
        self.title = title
        self.detail = detail
        self.suggestion = suggestion
        self.path = path
    }
}

public enum AgentStorageSafety: String, Sendable, Codable {
    case safe
    case caution

    public var label: String {
        switch self {
        case .safe: "安全清理"
        case .caution: "建议确认"
        }
    }
}

public struct AgentStorageItem: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let name: String
    public let description: String
    public let path: String
    public let sizeBytes: UInt64
    public let itemCount: Int
    public let modifiedDate: Date?
    public let safety: AgentStorageSafety
    public var isSelected: Bool

    public init(
        name: String,
        description: String,
        path: String,
        sizeBytes: UInt64,
        itemCount: Int,
        modifiedDate: Date?,
        safety: AgentStorageSafety,
        isSelected: Bool
    ) {
        self.id = path
        self.name = name
        self.description = description
        self.path = path
        self.sizeBytes = sizeBytes
        self.itemCount = itemCount
        self.modifiedDate = modifiedDate
        self.safety = safety
        self.isSelected = isSelected
    }
}

public enum AgentProcessRole: String, Sendable, Codable {
    case cli
    case desktopMain
    case desktopHelper
    case mcpOrChild

    public var label: String {
        switch self {
        case .cli: "CLI 主进程"
        case .desktopMain: "Desktop 主进程"
        case .desktopHelper: "Desktop 辅助"
        case .mcpOrChild: "MCP / 子进程"
        }
    }
}

public struct AgentProcessInfo: Identifiable, Sendable, Equatable, Codable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let parentPID: Int32
    public let name: String
    public let executablePath: String
    public let role: AgentProcessRole
    public let footprintBytes: UInt64?
    public let rssBytes: UInt64?
    public let cpuSeconds: Double?
    public let startedAt: Date?

    public init(
        pid: Int32,
        parentPID: Int32,
        name: String,
        executablePath: String,
        role: AgentProcessRole,
        footprintBytes: UInt64?,
        rssBytes: UInt64?,
        cpuSeconds: Double?,
        startedAt: Date?
    ) {
        self.pid = pid
        self.parentPID = parentPID
        self.name = name
        self.executablePath = executablePath
        self.role = role
        self.footprintBytes = footprintBytes
        self.rssBytes = rssBytes
        self.cpuSeconds = cpuSeconds
        self.startedAt = startedAt
    }

    public var uptimeSeconds: TimeInterval? {
        guard let startedAt else { return nil }
        return max(0, Date().timeIntervalSince(startedAt))
    }
}

public enum AgentComponentKind: String, Sendable, Codable {
    case mcpServer
    case hook
    case skill
    case command
    case customAgent
    case instructionFile

    public var label: String {
        switch self {
        case .mcpServer: "MCP Server"
        case .hook: "Hook"
        case .skill: "Skill"
        case .command: "Command"
        case .customAgent: "Subagent"
        case .instructionFile: "指令文件"
        }
    }
}

public enum AgentComponentStatus: String, Sendable, Codable {
    case healthy
    case warning
    case error

    public var label: String {
        switch self {
        case .healthy: "正常"
        case .warning: "需关注"
        case .error: "异常"
        }
    }
}

public struct AgentComponentItem: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let kind: AgentComponentKind
    public let name: String
    public let source: String
    public let detail: String
    public let status: AgentComponentStatus
    public let path: String?

    public init(
        id: String = UUID().uuidString,
        kind: AgentComponentKind,
        name: String,
        source: String,
        detail: String,
        status: AgentComponentStatus,
        path: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.source = source
        self.detail = detail
        self.status = status
        self.path = path
    }
}

public struct AgentEnvironmentSummary: Sendable, Equatable, Codable {
    public let cliInstalled: Bool
    public let cliPath: String?
    public let desktopInstalled: Bool
    public let desktopPath: String?
    public let configDirectoryExists: Bool
    public let configDirectoryPath: String

    public init(
        cliInstalled: Bool,
        cliPath: String?,
        desktopInstalled: Bool,
        desktopPath: String?,
        configDirectoryExists: Bool,
        configDirectoryPath: String
    ) {
        self.cliInstalled = cliInstalled
        self.cliPath = cliPath
        self.desktopInstalled = desktopInstalled
        self.desktopPath = desktopPath
        self.configDirectoryExists = configDirectoryExists
        self.configDirectoryPath = configDirectoryPath
    }

    public var isDetected: Bool {
        cliInstalled || desktopInstalled || configDirectoryExists
    }
}

public struct AgentInspectionReport: Sendable, Equatable, Codable {
    public let agent: AgentKind
    public let inspectedAt: Date
    public let environment: AgentEnvironmentSummary
    public let findings: [AgentFinding]
    public let storageItems: [AgentStorageItem]
    public let processes: [AgentProcessInfo]
    public let components: [AgentComponentItem]

    public init(
        agent: AgentKind,
        inspectedAt: Date = Date(),
        environment: AgentEnvironmentSummary,
        findings: [AgentFinding],
        storageItems: [AgentStorageItem],
        processes: [AgentProcessInfo],
        components: [AgentComponentItem]
    ) {
        self.agent = agent
        self.inspectedAt = inspectedAt
        self.environment = environment
        self.findings = findings
        self.storageItems = storageItems
        self.processes = processes
        self.components = components
    }

    public var criticalCount: Int {
        findings.filter { $0.severity == .critical }.count
    }

    public var warningCount: Int {
        findings.filter { $0.severity == .warning }.count
    }

    public var infoCount: Int {
        findings.filter { $0.severity == .info }.count
    }

    public var passCount: Int {
        findings.filter { $0.severity == .pass }.count
    }

    public var totalStorageBytes: UInt64 {
        storageItems.reduce(0) { $0 &+ $1.sizeBytes }
    }

    public var safeCleanableBytes: UInt64 {
        storageItems.filter { $0.safety == .safe }.reduce(0) { $0 &+ $1.sizeBytes }
    }

    public var totalProcessFootprintBytes: UInt64 {
        processes.reduce(0) { $0 &+ ($1.footprintBytes ?? $1.rssBytes ?? 0) }
    }

    /// 0...100 health score computed from findings.
    public var healthScore: Int {
        var score = 100
        score -= criticalCount * 22
        score -= warningCount * 9
        score -= infoCount * 2
        return max(0, min(100, score))
    }

    public var healthGrade: String {
        switch healthScore {
        case 90...100: "优秀"
        case 75..<90: "良好"
        case 55..<75: "需关注"
        default: "存在风险"
        }
    }
}

public struct AgentCleanupFailure: Sendable, Equatable {
    public let item: AgentStorageItem
    public let reason: String

    public init(item: AgentStorageItem, reason: String) {
        self.item = item
        self.reason = reason
    }
}

public struct AgentCleanupReport: Sendable, Equatable {
    public let freedBytes: UInt64
    public let removedCount: Int
    public let failures: [AgentCleanupFailure]

    public init(freedBytes: UInt64, removedCount: Int, failures: [AgentCleanupFailure]) {
        self.freedBytes = freedBytes
        self.removedCount = removedCount
        self.failures = failures
    }
}

public protocol AgentInspectorProvider: Sendable {
    var kind: AgentKind { get }
    func inspect(
        homeDirectory: URL,
        progress: (@Sendable (AgentCheckDimension, String) -> Void)?
    ) async -> AgentInspectionReport
}

public struct AgentInspectorRegistry: Sendable {
    public static let shared = AgentInspectorRegistry()

    private let providers: [AgentKind: any AgentInspectorProvider]

    public init(
        providers: [any AgentInspectorProvider] = [
            ClaudeInspector(),
            CodexInspector(),
            AgyInspector(),
            GeminiInspector()
        ]
    ) {
        var map: [AgentKind: any AgentInspectorProvider] = [:]
        for provider in providers {
            map[provider.kind] = provider
        }
        self.providers = map
    }

    public var supportedAgents: [AgentKind] {
        AgentKind.allCases.filter { providers[$0] != nil }
    }

    public func provider(for kind: AgentKind) -> (any AgentInspectorProvider)? {
        providers[kind]
    }
}

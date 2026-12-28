import AgentInspectorCore
import Foundation
import XCTest

final class MultiAgentInspectorTests: XCTestCase {
    private var tempHome: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("mibivu-multi-agent-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempHome {
            try? FileManager.default.removeItem(at: tempHome)
        }
        try super.tearDownWithError()
    }

    func testRegistryIncludesAllFourAgents() {
        let agents = AgentInspectorRegistry.shared.supportedAgents
        XCTAssertEqual(agents, [.claude, .codex, .agy, .gemini])
        for kind in agents {
            XCTAssertNotNil(AgentInspectorRegistry.shared.provider(for: kind))
        }
    }

    func testCodexInspectorParsesTOMLAndFlagsRiskyPolicy() async throws {
        let fm = FileManager.default
        let codexDir = tempHome.appendingPathComponent(".codex", isDirectory: true)
        let skillDir = codexDir.appendingPathComponent("skills/review", isDirectory: true)
        let logDir = codexDir.appendingPathComponent("log", isDirectory: true)
        try fm.createDirectory(at: skillDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: logDir, withIntermediateDirectories: true)

        let fakeOpenAIKey = "sk-proj-TESTFAKECODEXKEY1234567890"
        let configTOML = """
        model = "gpt-5"
        approval_policy = "never"
        sandbox_mode = "danger-full-access"
        api_key = "\(fakeOpenAIKey)"

        [mcp_servers.local_echo]
        command = "/bin/echo"

        [mcp_servers.broken_tool]
        command = "/nonexistent/codex-mcp"
        """
        let configURL = codexDir.appendingPathComponent("config.toml")
        try configTOML.write(to: configURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)

        let authURL = codexDir.appendingPathComponent("auth.json")
        try "{\"token\": \"dummy\"}".write(to: authURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: authURL.path)

        try "# Review Skill\n".write(
            to: skillDir.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        try "# Global Codex Rules\n".write(
            to: codexDir.appendingPathComponent("AGENTS.md"),
            atomically: true,
            encoding: .utf8
        )
        try Data(repeating: 0x41, count: 16 * 1024).write(to: logDir.appendingPathComponent("codex.log"))

        let inspector = CodexInspector(applicationsDirectories: [], processScanner: { [] })
        let report = await inspector.inspect(homeDirectory: tempHome)

        XCTAssertEqual(report.agent, .codex)
        XCTAssertTrue(report.environment.configDirectoryExists)
        XCTAssertEqual(report.components.filter { $0.kind == .mcpServer }.count, 2)
        XCTAssertEqual(report.components.filter { $0.kind == .skill }.count, 1)
        XCTAssertEqual(report.components.filter { $0.kind == .instructionFile }.count, 1)
        XCTAssertEqual(report.storageItems.count, 1)

        XCTAssertTrue(report.findings.contains { $0.severity == .warning && $0.title.contains("MCP Server 启动命令不可用") })
        XCTAssertTrue(report.findings.contains { $0.dimension == .securityPrivacy && $0.severity == .critical && $0.title.contains("approval_policy") })
        XCTAssertTrue(report.findings.contains { $0.dimension == .securityPrivacy && $0.severity == .critical && $0.title.contains("sandbox_mode") })
        XCTAssertTrue(report.findings.contains { $0.dimension == .securityPrivacy && $0.severity == .critical && $0.title.contains("明文凭据") })
        XCTAssertTrue(report.findings.contains { $0.dimension == .securityPrivacy && $0.severity == .critical && $0.title.contains("配置文件权限过宽") })

        for finding in report.findings {
            XCTAssertFalse(finding.detail.contains(fakeOpenAIKey))
            XCTAssertFalse(finding.title.contains(fakeOpenAIKey))
        }
    }

    func testAgyInspectorScansMCPWorkflowsSkillsAndStorage() async throws {
        let fm = FileManager.default
        let agyDir = tempHome.appendingPathComponent(".gemini/antigravity", isDirectory: true)
        let skillDir = agyDir.appendingPathComponent("skills/deploy", isDirectory: true)
        let workflowsDir = agyDir.appendingPathComponent("global_workflows", isDirectory: true)
        let logsDir = agyDir.appendingPathComponent("logs", isDirectory: true)
        try fm.createDirectory(at: skillDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: workflowsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)

        let mcpJSON = """
        {
          "mcpServers": {
            "local-echo": {
              "command": "/bin/echo"
            },
            "remote-api": {
              "serverUrl": "https://example.com/mcp"
            }
          }
        }
        """
        let mcpURL = agyDir.appendingPathComponent("mcp_config.json")
        try mcpJSON.write(to: mcpURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mcpURL.path)

        try "# Deploy Skill\n".write(
            to: skillDir.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        try "# Release Workflow\n".write(
            to: workflowsDir.appendingPathComponent("release.md"),
            atomically: true,
            encoding: .utf8
        )
        try Data(repeating: 0x42, count: 32 * 1024).write(to: logsDir.appendingPathComponent("agy.log"))

        let inspector = AgyInspector(applicationsDirectories: [], processScanner: { [] })
        let report = await inspector.inspect(homeDirectory: tempHome)

        XCTAssertEqual(report.agent, .agy)
        XCTAssertTrue(report.environment.configDirectoryExists)
        XCTAssertEqual(report.criticalCount, 0)
        XCTAssertEqual(report.warningCount, 0)
        XCTAssertEqual(report.components.filter { $0.kind == .mcpServer }.count, 2)
        XCTAssertEqual(report.components.filter { $0.kind == .skill }.count, 1)
        XCTAssertEqual(report.components.filter { $0.kind == .command }.count, 1)
        XCTAssertEqual(report.storageItems.count, 1)
        XCTAssertEqual(report.storageItems.first?.safety, .safe)
    }

    func testGeminiInspectorDetectsYoloAndGoogleAPIKey() async throws {
        let fm = FileManager.default
        let geminiDir = tempHome.appendingPathComponent(".gemini", isDirectory: true)
        let cmdDir = geminiDir.appendingPathComponent("commands", isDirectory: true)
        let tmpDir = geminiDir.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: cmdDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let fakeGoogleKey = "AIzaSyD-TESTFAKEGOOGLEAPIKEY12345678901"
        let settingsJSON = """
        {
          "yolo": true,
          "apiKey": "\(fakeGoogleKey)",
          "mcpServers": {
            "docs": {
              "httpUrl": "https://example.com/mcp"
            }
          }
        }
        """
        let settingsURL = geminiDir.appendingPathComponent("settings.json")
        try settingsJSON.write(to: settingsURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsURL.path)

        try "prompt = \"summarize\"\n".write(
            to: cmdDir.appendingPathComponent("summarize.toml"),
            atomically: true,
            encoding: .utf8
        )
        try "# Gemini Global Rules\n".write(
            to: geminiDir.appendingPathComponent("GEMINI.md"),
            atomically: true,
            encoding: .utf8
        )
        try Data(repeating: 0x43, count: 24 * 1024).write(to: tmpDir.appendingPathComponent("cache.bin"))

        let inspector = GeminiInspector(processScanner: { [] })
        let report = await inspector.inspect(homeDirectory: tempHome)

        XCTAssertEqual(report.agent, .gemini)
        XCTAssertTrue(report.environment.configDirectoryExists)
        XCTAssertEqual(report.components.filter { $0.kind == .mcpServer }.count, 1)
        XCTAssertEqual(report.components.filter { $0.kind == .command }.count, 1)
        XCTAssertEqual(report.components.filter { $0.kind == .instructionFile }.count, 1)
        XCTAssertEqual(report.storageItems.count, 1)
        XCTAssertTrue(report.findings.contains { $0.dimension == .securityPrivacy && $0.severity == .critical && $0.title.contains("YOLO") })
        XCTAssertTrue(report.findings.contains { $0.dimension == .securityPrivacy && $0.severity == .critical && $0.title.contains("明文凭据") })

        for finding in report.findings {
            XCTAssertFalse(finding.detail.contains(fakeGoogleKey))
            XCTAssertFalse(finding.title.contains(fakeGoogleKey))
        }
    }

    func testAgentInspectionReportSnapshotRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mibivu-agent-snap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let timestamp = Date(timeIntervalSince1970: 1_750_000_123)
        let report = AgentInspectionReport(
            agent: .claude,
            inspectedAt: timestamp,
            environment: AgentEnvironmentSummary(
                cliInstalled: true,
                cliPath: "/usr/local/bin/claude",
                desktopInstalled: false,
                desktopPath: nil,
                configDirectoryExists: true,
                configDirectoryPath: "/Users/test/.claude"
            ),
            findings: [
                AgentFinding(
                    id: "f-1",
                    dimension: .configHealth,
                    severity: .pass,
                    title: "配置正常",
                    detail: "JSON 格式有效"
                )
            ],
            storageItems: [
                AgentStorageItem(
                    name: "日志",
                    description: "运行日志",
                    path: "/Users/test/.claude/logs",
                    sizeBytes: 2048,
                    itemCount: 3,
                    modifiedDate: timestamp,
                    safety: .safe,
                    isSelected: true
                )
            ],
            processes: [],
            components: [
                AgentComponentItem(
                    id: "c-1",
                    kind: .skill,
                    name: "demo",
                    source: "~/.claude/skills",
                    detail: "演示 skill",
                    status: .healthy,
                    path: "/Users/test/.claude/skills/demo"
                )
            ]
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(report)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(AgentInspectionReport.self, from: data)
        XCTAssertEqual(decoded, report)
    }
}

import AgentInspectorCore
import Foundation
import XCTest

final class ClaudeInspectorTests: XCTestCase {
    private var tempHome: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("mibivu-agent-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempHome {
            try? FileManager.default.removeItem(at: tempHome)
        }
        try super.tearDownWithError()
    }

    func testDetectsHealthyClaudeSetup() async throws {
        let fm = FileManager.default
        let claudeDir = tempHome.appendingPathComponent(".claude", isDirectory: true)
        let skillDir = claudeDir.appendingPathComponent("skills/demo-skill", isDirectory: true)
        try fm.createDirectory(at: skillDir, withIntermediateDirectories: true)

        let settingsJSON = """
        {
          "permissions": {
            "defaultMode": "default",
            "allow": ["Bash(git status:*)"]
          },
          "mcpServers": {
            "local-echo": {
              "command": "/bin/echo"
            },
            "remote-docs": {
              "url": "https://example.com/mcp"
            }
          }
        }
        """
        let settingsURL = claudeDir.appendingPathComponent("settings.json")
        try settingsJSON.write(to: settingsURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsURL.path)

        try "# Demo Skill\n".write(
            to: skillDir.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        try "# Global Rules\nKeep it concise.\n".write(
            to: claudeDir.appendingPathComponent("CLAUDE.md"),
            atomically: true,
            encoding: .utf8
        )

        let inspector = ClaudeInspector(applicationsDirectories: [], processScanner: { [] })
        let report = await inspector.inspect(homeDirectory: tempHome)

        XCTAssertEqual(report.agent, .claude)
        XCTAssertTrue(report.environment.configDirectoryExists)
        XCTAssertEqual(report.criticalCount, 0)
        XCTAssertEqual(report.warningCount, 0)
        XCTAssertGreaterThanOrEqual(report.healthScore, 95)
        XCTAssertEqual(report.components.filter { $0.kind == .mcpServer }.count, 2)
        XCTAssertEqual(report.components.filter { $0.kind == .skill }.count, 1)
    }

    func testDetectsBrokenJSONMissingMCPAndOversizedInstruction() async throws {
        let fm = FileManager.default
        let claudeDir = tempHome.appendingPathComponent(".claude", isDirectory: true)
        let brokenSkillDir = claudeDir.appendingPathComponent("skills/empty-skill", isDirectory: true)
        try fm.createDirectory(at: brokenSkillDir, withIntermediateDirectories: true)

        // Broken JSON in settings.local.json
        try "{ invalid json".write(
            to: claudeDir.appendingPathComponent("settings.local.json"),
            atomically: true,
            encoding: .utf8
        )

        // Valid settings.json with missing MCP binary and missing Hook script
        let settingsJSON = """
        {
          "mcpServers": {
            "ghost": {
              "command": "/nonexistent/path/to/mcp-binary"
            }
          },
          "hooks": {
            "PreToolUse": [
              {
                "command": "bash ~/.claude/hooks/missing.sh"
              }
            ]
          }
        }
        """
        let settingsURL = claudeDir.appendingPathComponent("settings.json")
        try settingsJSON.write(to: settingsURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsURL.path)

        // Oversized CLAUDE.md (> 40 KB)
        let hugeText = String(repeating: "Rule line for testing context size.\n", count: 1500)
        try hugeText.write(
            to: claudeDir.appendingPathComponent("CLAUDE.md"),
            atomically: true,
            encoding: .utf8
        )

        let inspector = ClaudeInspector(applicationsDirectories: [], processScanner: { [] })
        let report = await inspector.inspect(homeDirectory: tempHome)

        XCTAssertTrue(report.findings.contains { $0.severity == .critical && $0.title.contains("JSON 语法错误") })
        XCTAssertTrue(report.findings.contains { $0.severity == .warning && $0.title.contains("MCP Server 启动命令不可用") })
        XCTAssertTrue(report.findings.contains { $0.severity == .warning && $0.title.contains("Hook 脚本文件不存在") })
        XCTAssertTrue(report.findings.contains { $0.severity == .warning && $0.title.contains("Skill 目录缺少 SKILL.md") })
        XCTAssertTrue(report.findings.contains { $0.severity == .warning && $0.title.contains("全局 CLAUDE.md 体积偏大") })
    }

    func testSecurityAuditMasksSecretsAndFlagsDangerousPermissions() async throws {
        let fm = FileManager.default
        let claudeDir = tempHome.appendingPathComponent(".claude", isDirectory: true)
        try fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        let fakeKey = "sk-ant-api03-TESTFAKEKEYVALUE1234567890"
        let settingsJSON = """
        {
          "dangerouslySkipPermissions": true,
          "permissions": {
            "defaultMode": "bypassPermissions",
            "allow": ["Bash(*)", "Write(*)"]
          },
          "env": {
            "ANTHROPIC_API_KEY": "\(fakeKey)"
          }
        }
        """
        let settingsURL = claudeDir.appendingPathComponent("settings.json")
        try settingsJSON.write(to: settingsURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: settingsURL.path)

        let inspector = ClaudeInspector(applicationsDirectories: [], processScanner: { [] })
        let report = await inspector.inspect(homeDirectory: tempHome)

        let securityFindings = report.findings.filter { $0.dimension == .securityPrivacy }
        XCTAssertTrue(securityFindings.contains { $0.severity == .critical && $0.title.contains("明文凭据") })
        XCTAssertTrue(securityFindings.contains { $0.severity == .critical && $0.title.contains("dangerouslySkipPermissions") })
        XCTAssertTrue(securityFindings.contains { $0.severity == .critical && $0.title.contains("bypassPermissions") })
        XCTAssertTrue(securityFindings.contains { $0.severity == .warning && $0.title.contains("过于宽泛") })
        XCTAssertTrue(securityFindings.contains { $0.title.contains("配置文件权限过宽") })

        // Verify the raw secret is NEVER present in any finding text
        for finding in report.findings {
            XCTAssertFalse(finding.detail.contains(fakeKey), "Raw API key must never appear in findings")
            XCTAssertFalse(finding.title.contains(fakeKey))
        }
    }

    func testStorageScanAndProcessAnomalyDetection() async throws {
        let fm = FileManager.default
        let debugDir = tempHome.appendingPathComponent(".claude/debug", isDirectory: true)
        let projectsDir = tempHome.appendingPathComponent(".claude/projects", isDirectory: true)
        try fm.createDirectory(at: debugDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: projectsDir, withIntermediateDirectories: true)

        let debugData = Data(repeating: 0x41, count: 64 * 1024)
        try debugData.write(to: debugDir.appendingPathComponent("session.log"))
        let projectData = Data(repeating: 0x42, count: 128 * 1024)
        try projectData.write(to: projectsDir.appendingPathComponent("chat.jsonl"))

        let mockProcesses: [AgentProcessInfo] = [
            AgentProcessInfo(
                pid: 42001,
                parentPID: 1,
                name: "claude",
                executablePath: "/opt/homebrew/bin/claude",
                role: .cli,
                footprintBytes: 3_500 * 1_048_576,
                rssBytes: 3_600 * 1_048_576,
                cpuSeconds: 120.5,
                startedAt: Date().addingTimeInterval(-3600)
            ),
            AgentProcessInfo(
                pid: 42002,
                parentPID: 42001,
                name: "node",
                executablePath: "/opt/homebrew/bin/node",
                role: .mcpOrChild,
                footprintBytes: 90 * 1_048_576,
                rssBytes: 100 * 1_048_576,
                cpuSeconds: 15.0,
                startedAt: Date().addingTimeInterval(-30 * 3600)
            )
        ]

        let inspector = ClaudeInspector(applicationsDirectories: [], processScanner: { mockProcesses })
        let report = await inspector.inspect(homeDirectory: tempHome)

        XCTAssertEqual(report.storageItems.count, 2)
        XCTAssertEqual(report.storageItems.first(where: { $0.path == debugDir.path })?.safety, .safe)
        XCTAssertEqual(report.storageItems.first(where: { $0.path == projectsDir.path })?.safety, .caution)
        XCTAssertEqual(report.processes.count, 2)
        XCTAssertTrue(report.findings.contains { $0.dimension == .runtimeProcess && $0.severity == .critical && $0.title.contains("内存占用过高") })
        XCTAssertTrue(report.findings.contains { $0.dimension == .runtimeProcess && $0.severity == .warning && $0.title.contains("长时间驻留") })
    }
}

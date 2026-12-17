import Foundation
@testable import PiTaskCore
import Testing

@Suite("HarnessAuditor & Auto-Wake Config Tests")
struct HarnessAuditorTests {
    @Test("PiTaskConfig round-trips auto_wake_allowed_bash_prefixes and defaults cleanly")
    func configAllowedBashPrefixesRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pitask-cfg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = PiTaskPaths(
            dataDir: root.appendingPathComponent("data"),
            appSupportDir: root.appendingPathComponent("support"),
            cacheDir: root.appendingPathComponent("caches")
        )
        try paths.ensureDirectories()

        var cfg = PiTaskConfig()
        #expect(cfg.autoWakeAllowedBashPrefixes.isEmpty)

        cfg.autoWakeAllowedBashPrefixes = ["my-cli log", "my-cli metrics"]
        try cfg.save(to: paths)

        let reloaded = try PiTaskConfig.load(from: paths)
        #expect(reloaded.autoWakeAllowedBashPrefixes == ["my-cli log", "my-cli metrics"])
    }

    @Test("HarnessAuditor flags prompt boosters, verification rituals, and bloated tool schemas")
    func harnessAuditorDetectsStructuralDebt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pitask-audit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = PiTaskPaths(
            dataDir: root.appendingPathComponent("data"),
            appSupportDir: root.appendingPathComponent("support"),
            cacheDir: root.appendingPathComponent("caches")
        )
        let env = try PiTaskEnvironment(paths: paths)
        _ = try env.initializeWorkspace()

        let repoDir = root.appendingPathComponent("sample-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let agentsText = """
        # Repo Rules
        CRITICAL: You MUST ALWAYS double-check your work before replying.
        IMPORTANT: NEVER skip steps. 严禁修改、必须核对、务必检查、切勿遗漏、必须先查项目现状再行动。
        CRITICAL MUST IMPORTANT NEVER ALWAYS!
        """
        try agentsText.write(to: repoDir.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)

        _ = try env.projects.create(slug: "demo", name: "Demo")
        _ = try env.projects.addRepository(to: "demo", slug: "api", name: "API", path: repoDir.path)

        // Simulate a bloated prompt-inspect snapshot with 28 tools
        let fakeTools = (1...28).map { idx in
            #"{"name":"tool_\#(idx)","description":"narrow tool \#(idx)","input_schema":{"type":"object"}}"#
        }.joined(separator: ",")
        let rawPayload = #"{"model":"test-model","tools":[\#(fakeTools)]}"#
        let inspectObj: [String: Any] = [
            "task_id": "T-100",
            "model": "test-model",
            "system_prompt": "Base system prompt",
            "system_prompt_chars": 18,
            "raw_payload_json": rawPayload,
        ]
        let inspectData = try JSONSerialization.data(withJSONObject: inspectObj)
        try inspectData.write(to: paths.tmpDir.appendingPathComponent("prompt-inspect-T-100.json"))

        let doctor = try PiTaskDoctor.run(env: env, includeHarnessAudit: true)
        guard let audit = doctor.harnessAudit else {
            Issue.record("Expected harnessAudit report")
            return
        }
        #expect(audit.scannedRuleFiles.count == 1)
        #expect(audit.inspectSnapshots.count == 1)
        #expect(audit.inspectSnapshots[0].toolCount == 28)

        let categories = Set(audit.findings.map { $0.category })
        #expect(categories.contains("prompt_boosters"))
        #expect(categories.contains("verification_ritual"))
        #expect(categories.contains("tool_schema_bloat"))
    }
}

import Foundation

public struct HarnessAuditFinding: Codable, Sendable, Equatable {
    public var severity: String       // "info" | "warn"
    public var category: String       // "oversized_rules" | "prompt_boosters" | "verification_ritual" | "tool_schema_bloat"
    public var target: String
    public var summary: String

    public init(severity: String, category: String, target: String, summary: String) {
        self.severity = severity
        self.category = category
        self.target = target
        self.summary = summary
    }
}

public struct HarnessRuleFileMetrics: Codable, Sendable, Equatable {
    public var path: String
    public var projectSlug: String?
    public var charCount: Int
    public var estimatedTokens: Int
    public var boosterCount: Int
    public var ritualMatches: Int

    enum CodingKeys: String, CodingKey {
        case path
        case projectSlug = "project_slug"
        case charCount = "char_count"
        case estimatedTokens = "estimated_tokens"
        case boosterCount = "booster_count"
        case ritualMatches = "ritual_matches"
    }
}

public struct HarnessPromptSnapshotMetrics: Codable, Sendable, Equatable {
    public var taskId: String
    public var model: String
    public var systemPromptChars: Int
    public var estimatedSystemTokens: Int
    public var toolCount: Int
    public var estimatedToolSchemaTokens: Int

    enum CodingKeys: String, CodingKey {
        case taskId = "task_id"
        case model
        case systemPromptChars = "system_prompt_chars"
        case estimatedSystemTokens = "estimated_system_tokens"
        case toolCount = "tool_count"
        case estimatedToolSchemaTokens = "estimated_tool_schema_tokens"
    }
}

public struct HarnessAuditReport: Codable, Sendable, Equatable {
    public var scannedRuleFiles: [HarnessRuleFileMetrics]
    public var inspectSnapshots: [HarnessPromptSnapshotMetrics]
    public var findings: [HarnessAuditFinding]

    enum CodingKeys: String, CodingKey {
        case scannedRuleFiles = "scanned_rule_files"
        case inspectSnapshots = "inspect_snapshots"
        case findings
    }

    public init(
        scannedRuleFiles: [HarnessRuleFileMetrics] = [],
        inspectSnapshots: [HarnessPromptSnapshotMetrics] = [],
        findings: [HarnessAuditFinding] = []
    ) {
        self.scannedRuleFiles = scannedRuleFiles
        self.inspectSnapshots = inspectSnapshots
        self.findings = findings
    }
}

/// Static 0-Token auditor inspired by "Unhobbling agent harnesses":
/// inspects registered repository rule files (`AGENTS.md`, `CLAUDE.md`), optional extra rule/skill paths,
/// and captured `prompt-inspect-*.json` provider payloads for structural prompt/schema debt.
public enum HarnessAuditor {
    private static let boosterRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b(MUST|CRITICAL|IMPORTANT|NEVER|ALWAYS)\b|严禁|必须|务必|绝对不|切勿"#,
        options: []
    )

    private static let ritualRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)(double-check\s+your\s+work|re-verify|always\s+run\s+the\s+following|before\s+starting[,:\s]+run)|先查.*再行动|先执行以下|每次.*先调用"#,
        options: []
    )

    public static func run(env: PiTaskEnvironment, extraPaths: [String] = []) -> HarnessAuditReport {
        let fm = FileManager.default
        var candidateFiles: [(url: URL, projectSlug: String?)] = []
        var seenPaths = Set<String>()

        func enqueue(_ url: URL, projectSlug: String?) {
            let standardized = url.standardizedFileURL.resolvingSymlinksInPath()
            guard fm.fileExists(atPath: standardized.path),
                  seenPaths.insert(standardized.path).inserted
            else { return }
            candidateFiles.append((standardized, projectSlug))
        }

        // 1. Registered active projects' repository AGENTS.md / CLAUDE.md
        let projects = (try? env.projects.list(includeArchived: false)) ?? []
        for project in projects {
            for repo in project.repositories where !repo.path.isEmpty {
                let repoURL = URL(fileURLWithPath: (repo.path as NSString).expandingTildeInPath)
                for name in ["AGENTS.md", "CLAUDE.md"] {
                    enqueue(repoURL.appendingPathComponent(name), projectSlug: project.slug)
                }
            }
        }

        // 2. Explicit extra files or directories (e.g. `--path ~/.agents/skills`)
        for raw in extraPaths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let expanded = (trimmed as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for case let fileURL as URL in enumerator {
                        let base = fileURL.lastPathComponent
                        if base == "AGENTS.md" || base == "CLAUDE.md" || base == "SKILL.md" {
                            enqueue(fileURL, projectSlug: nil)
                        }
                    }
                }
            } else {
                enqueue(url, projectSlug: nil)
            }
        }

        var fileMetrics: [HarnessRuleFileMetrics] = []
        var findings: [HarnessAuditFinding] = []

        for item in candidateFiles {
            guard let text = try? String(contentsOf: item.url, encoding: .utf8) else { continue }
            let chars = text.count
            let estTokens = estimateTokens(text)
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            let boosters = boosterRegex?.numberOfMatches(in: text, options: [], range: range) ?? 0
            let rituals = ritualRegex?.numberOfMatches(in: text, options: [], range: range) ?? 0

            fileMetrics.append(HarnessRuleFileMetrics(
                path: item.url.path,
                projectSlug: item.projectSlug,
                charCount: chars,
                estimatedTokens: estTokens,
                boosterCount: boosters,
                ritualMatches: rituals
            ))

            if estTokens > 3500 {
                findings.append(HarnessAuditFinding(
                    severity: "warn",
                    category: "oversized_rules",
                    target: item.url.path,
                    summary: "Always-on rule/skill file is ~\(estTokens) tokens (\(chars) chars); consider progressive disclosure or on-demand reference docs."
                ))
            }

            let densityPerK = chars > 0 ? (Double(boosters) * 1000.0 / Double(chars)) : 0
            if boosters >= 10 && densityPerK >= 3.5 {
                findings.append(HarnessAuditFinding(
                    severity: "info",
                    category: "prompt_boosters",
                    target: item.url.path,
                    summary: "High prompt-booster density (\(boosters) occurrences of MUST/CRITICAL/严禁/必须); enforce hard boundaries in code and keep prose neutral."
                ))
            }

            if rituals > 0 {
                findings.append(HarnessAuditFinding(
                    severity: "info",
                    category: "verification_ritual",
                    target: item.url.path,
                    summary: "Detected \(rituals) fixed pre-flight/re-verification ritual phrase(s); prefer declarative invariants over mandatory command sequences."
                ))
            }
        }

        // 3. Inspect any captured live provider payload snapshots in `tmp/prompt-inspect-*.json`
        var snapshots: [HarnessPromptSnapshotMetrics] = []
        if let tmpURLs = try? fm.contentsOfDirectory(at: env.paths.tmpDir, includingPropertiesForKeys: nil) {
            let inspectFiles = tmpURLs
                .filter { $0.lastPathComponent.hasPrefix("prompt-inspect-") && $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for file in inspectFiles {
                guard let data = try? Data(contentsOf: file),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { continue }
                let taskId = (obj["task_id"] as? String) ?? file.deletingPathExtension().lastPathComponent
                let model = (obj["model"] as? String) ?? ""
                let sysPrompt = (obj["system_prompt"] as? String) ?? ""
                let sysChars = (obj["system_prompt_chars"] as? Int) ?? sysPrompt.count
                let estSysTokens = estimateTokens(sysPrompt)

                var toolCount = 0
                var toolSchemaTokens = 0
                if let rawPayloadStr = obj["raw_payload_json"] as? String,
                   let payloadData = rawPayloadStr.data(using: .utf8),
                   let payloadObj = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
                {
                    if let tools = payloadObj["tools"] as? [Any] {
                        toolCount = tools.count
                        if let toolsData = try? JSONSerialization.data(withJSONObject: tools),
                           let toolsText = String(data: toolsData, encoding: .utf8)
                        {
                            toolSchemaTokens = estimateTokens(toolsText)
                        }
                    }
                }

                snapshots.append(HarnessPromptSnapshotMetrics(
                    taskId: taskId,
                    model: model,
                    systemPromptChars: sysChars,
                    estimatedSystemTokens: estSysTokens,
                    toolCount: toolCount,
                    estimatedToolSchemaTokens: toolSchemaTokens
                ))

                if toolCount > 25 || toolSchemaTokens > 5000 {
                    findings.append(HarnessAuditFinding(
                        severity: "warn",
                        category: "tool_schema_bloat",
                        target: "snapshot:\(taskId)",
                        summary: "Provider payload carries \(toolCount) tools (~\(toolSchemaTokens) schema tokens); consolidate narrow single-verb tools."
                    ))
                }
            }
        }

        return HarnessAuditReport(
            scannedRuleFiles: fileMetrics,
            inspectSnapshots: snapshots,
            findings: findings
        )
    }

    /// Lightweight mixed ASCII + CJK token estimator (~4 ASCII chars/token, ~1.6 CJK chars/token).
    public static func estimateTokens(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var asciiUnits = 0
        var nonAsciiUnits = 0
        for scalar in text.unicodeScalars {
            if scalar.value < 0x80 {
                asciiUnits += 1
            } else {
                nonAsciiUnits += 1
            }
        }
        let estimate = Double(asciiUnits) / 4.0 + Double(nonAsciiUnits) / 1.6
        return max(1, Int( estimate.rounded(.up) ))
    }
}

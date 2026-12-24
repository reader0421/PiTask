import Foundation
import Testing
@testable import PiTaskCore

struct StreamTimelineRowTests {
    private func tool(_ name: String, _ id: String, segment: Int = 1, failed: Bool = false) -> StreamTimelineEntry {
        .toolActivity(id: id, segmentIndex: segment, toolName: name, summary: "Running…", isPiTaskTool: name.hasPrefix("pitask_"), isError: failed, images: [], timestamp: "")
    }

    @Test func groupKeepsStableIdentityAndOrder() {
        let thought = StreamTimelineEntry.message(id: "a", segmentIndex: 1, role: "assistant", text: "", thinking: "thought", images: [], timestamp: "")
        let chain = [thought, tool("read", "b"), tool("edit", "c"), tool("write", "d"), tool("read", "e"), tool("bash", "f")]
        let rows = StreamTimelineRow.make(from: chain)
        #expect(rows.count == 1)
        #expect(rows.first?.id == StreamTimelineRow.make(from: Array(chain.prefix(2))).first?.id)
        #expect(rows.first?.thoughts == 1)
        #expect(rows.first?.tools == ["read": 2, "edit": 1, "write": 1, "bash": 1])
        #expect(rows.first?.runningTool == "bash")
        #expect(rows.flatMap { chain[$0.range] } == chain)
    }

    @Test func neverHideConversationErrorsOrAnchors() {
        let boundaries: [StreamTimelineEntry] = [
            .message(id: "user", segmentIndex: 1, role: "user", text: "question", thinking: "", images: [], timestamp: ""),
            .message(id: "reply", segmentIndex: 1, role: "assistant", text: "answer", thinking: "thought", images: [], timestamp: ""),
            .message(id: "err", segmentIndex: 1, role: "error", text: "429", thinking: "", images: [], timestamp: ""),
            tool("bash", "failed", failed: true), tool("pitask_checkpoint", "checkpoint"), tool("other", "custom"),
            .compactionDivider(id: "divider", segmentIndex: 1, summary: "", timestamp: "")
        ]
        for boundary in boundaries {
            let entries = [tool("read", "a"), tool("bash", "b"), boundary, tool("edit", "c"), tool("write", "d"), tool("bash", "e", segment: 2)]
            let rows = StreamTimelineRow.make(from: entries)
            #expect(rows.map(\.range) == [0..<2, 2..<3, 3..<5, 5..<6])
        }
    }

    @Test func timelineWindowPaginatesAndExpandsForAnchors() {
        #expect(StreamTimelineWindow.visibleRange(totalCount: 0, visibleLimit: 60) == 0..<0)
        #expect(StreamTimelineWindow.hiddenCount(totalCount: 0, visibleLimit: 60) == 0)
        #expect(StreamTimelineWindow.visibleRange(totalCount: 25, visibleLimit: 60) == 0..<25)
        #expect(StreamTimelineWindow.hiddenCount(totalCount: 25, visibleLimit: 60) == 0)

        #expect(StreamTimelineWindow.visibleRange(totalCount: 150, visibleLimit: 60) == 90..<150)
        #expect(StreamTimelineWindow.hiddenCount(totalCount: 150, visibleLimit: 60) == 90)

        let expandedOnce = StreamTimelineWindow.expandedLimit(totalCount: 150, currentLimit: 60)
        #expect(expandedOnce == 120)
        #expect(StreamTimelineWindow.visibleRange(totalCount: 150, visibleLimit: expandedOnce) == 30..<150)

        let expandedTwice = StreamTimelineWindow.expandedLimit(totalCount: 150, currentLimit: expandedOnce)
        #expect(expandedTwice == 150)
        #expect(StreamTimelineWindow.hiddenCount(totalCount: 150, visibleLimit: expandedTwice) == 0)

        let jumpLimit = StreamTimelineWindow.limitToInclude(rowIndex: 20, totalCount: 150, currentLimit: 60, margin: 10)
        #expect(jumpLimit == 140)
        #expect(StreamTimelineWindow.visibleRange(totalCount: 150, visibleLimit: jumpLimit).contains(20))

        let alreadyVisibleLimit = StreamTimelineWindow.limitToInclude(rowIndex: 130, totalCount: 150, currentLimit: 60, margin: 10)
        #expect(alreadyVisibleLimit == 60)
    }

    @Test func anchoredTimelineWindowPreservesTopRowWhileAppending() {
        #expect(
            StreamTimelineWindow.anchoredVisibleRange(totalCount: 0, visibleLimit: 60, anchoredStart: 0)
                == 0..<0
        )
        #expect(
            StreamTimelineWindow.anchoredVisibleRange(totalCount: 626, visibleLimit: 60, anchoredStart: nil)
                == 566..<626
        )
        #expect(
            StreamTimelineWindow.anchoredVisibleRange(totalCount: 627, visibleLimit: 60, anchoredStart: 566)
                == 566..<627
        )
        #expect(
            StreamTimelineWindow.anchoredVisibleRange(totalCount: 630, visibleLimit: 60, anchoredStart: 566)
                == 566..<630
        )
        #expect(
            StreamTimelineWindow.anchoredVisibleRange(totalCount: 800, visibleLimit: 60, anchoredStart: 566)
                == 620..<800
        )
        #expect(
            StreamTimelineWindow.anchoredVisibleRange(totalCount: 700, visibleLimit: 240, anchoredStart: 386)
                == 460..<700
        )
    }

    @Test func longMarkdownPolicyCollapsesAndSummarizesFast() {
        let short = "Short reply with **bold** text."
        #expect(!LongMarkdownDocumentPolicy.shouldCollapse(short))

        let lines45 = (1...45).map { "Line \($0)" }.joined(separator: "\n")
        #expect(!LongMarkdownDocumentPolicy.shouldCollapse(lines45))

        let manyLines = (1...60).map { "Line \($0)" }.joined(separator: "\n")
        #expect(LongMarkdownDocumentPolicy.shouldCollapse(manyLines))

        let longReport = """
        # Architecture Review Report

        This report summarizes the **key findings** from our audit.
        Second line of summary for preview extraction.

        """ + String(repeating: "Detailed analysis paragraph content. ", count: 200)
        #expect(LongMarkdownDocumentPolicy.shouldCollapse(longReport))
        let summary = LongMarkdownDocumentPolicy.summarize(longReport)
        #expect(summary.title == "Architecture Review Report")
        #expect(summary.preview.contains("key findings"))
        #expect(summary.characterCount == longReport.count)
        #expect(summary.lineCount >= 5)
    }

    @Test func foldsACPIntermediateToolsAndMultilineCommands() {
        let thought = StreamTimelineEntry.message(id: "t1", segmentIndex: 1, role: "assistant", text: "", thinking: "Checking schemas", images: [], timestamp: "")
        let chain = [
            thought,
            tool("File README.md", "acp-1"),
            tool("MCP Tool dbx_list_connections", "acp-2"),
            tool("MCP Tool dbx_query", "acp-3"),
            tool("Run update_steps", "acp-4"),
            tool("Browser", "codex-browser-1"),
            tool("git -C /tmp/repo status -sb", "acp-5"),
            tool("for repo in a b; do\n  echo \"$repo\"\ndone", "acp-6"),
            tool("mysql -e \"SELECT 1\" && wc -l foo.txt", "acp-7"),
            tool("pitask_checkpoint", "cp-1"),
        ]
        let rows = StreamTimelineRow.make(from: chain)
        #expect(rows.count == 2)
        #expect(rows[0].range == 0..<9)
        #expect(rows[0].thoughts == 1)
        #expect(rows[0].tools == ["read": 1, "mcp": 2, "step": 2, "bash": 3])
        #expect(rows[1].range == 9..<10)
        #expect(StreamTimelineRow.classifyActivityBucket("grep -rn \"x\" /tmp && ls -la /tmp") == "bash")
        #expect(StreamTimelineRow.classifyActivityBucket("Browser") == "step")
        #expect(StreamTimelineRow.classifyActivityBucket("other") == nil)

        // Running tool tracking for unified live rolling ticker
        let doneRead = StreamTimelineEntry.toolActivity(
            id: "done-1", segmentIndex: 1, toolName: "File README.md", summary: "Done",
            isPiTaskTool: false, isError: false, images: [], timestamp: ""
        )
        let runningBash = tool("for a in b; do\n  echo $a\ndone", "run-1")
        let liveRows = StreamTimelineRow.make(from: [thought, doneRead, runningBash])
        #expect(liveRows.count == 1)
        #expect(liveRows[0].completedStepCount == 2)
        #expect(liveRows[0].runningCount == 1)
        #expect(liveRows[0].runningTool == "bash")
        #expect(liveRows[0].completedTools == ["read": 1])
        #expect(liveRows[0].runningToolName == "for a in b; do\n  echo $a\ndone")
        #expect(StreamTimelineRow.singleLineActivityTitle(liveRows[0].runningToolName ?? "") == "for a in b; do echo $a done")
    }

    @Test func replacesHTMLBreaksOutsideInlineCodeSpans() throws {
        #expect(
            MarkdownInlineSanitizer.replaceHTMLBreaksOutsideCodeSpans("第一阶段<br>第二阶段")
                == "第一阶段\n第二阶段"
        )
        #expect(
            MarkdownInlineSanitizer.replaceHTMLBreaksOutsideCodeSpans("A <br /> B<br/>C <BR > D")
                == "A\nB\nC\nD"
        )
        #expect(
            MarkdownInlineSanitizer.replaceHTMLBreaksOutsideCodeSpans("A<br><br>B")
                == "A\n\nB"
        )
        #expect(
            MarkdownInlineSanitizer.replaceHTMLBreaksOutsideCodeSpans("A<br>\nB")
                == "A\nB"
        )
        #expect(
            MarkdownInlineSanitizer.replaceHTMLBreaksOutsideCodeSpans("保留 `<br>` 与 ``<br />`` 但换行<br>继续")
                == "保留 `<br>` 与 ``<br />`` 但换行\n继续"
        )
        #expect(
            MarkdownInlineSanitizer.replaceHTMLBreaksOutsideCodeSpans("耗时 <100ms 且标签 <brad> 原样保留")
                == "耗时 <100ms 且标签 <brad> 原样保留"
        )

        let converted = MarkdownInlineSanitizer.replaceHTMLBreaksOutsideCodeSpans("步骤一<br />步骤二")
        let attributed = try AttributedString(
            markdown: converted,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        )
        #expect(String(attributed.characters) == "步骤一\n步骤二")
    }

    @Test func classifiesLargeCommandsAndMaintainsIncrementalAppendEquivalence() {
        let hugeScript = "python3 - <<'EOF'\n" + String(repeating: "print('hello world')\n", count: 2500) + "EOF"
        let hugeOneLine = "echo " + String(repeating: "a", count: 50_000)
        let hugeUnknown = "custom_tool_" + String(repeating: "x", count: 50_000)
        #expect(StreamTimelineRow.classifyActivityBucket(hugeScript) == "bash")
        #expect(StreamTimelineRow.classifyActivityBucket(hugeOneLine) == "bash")
        #expect(StreamTimelineRow.classifyActivityBucket(hugeUnknown) == nil)
        #expect(StreamTimelineRow.classifyActivityBucket("  READ_FILE  ") == "read")
        #expect(StreamTimelineRow.classifyActivityBucket("foo | bar") == "bash")
        #expect(StreamTimelineRow.classifyActivityBucket("foo ; bar") == "bash")
        #expect(StreamTimelineRow.classifyActivityBucket("pitask_milestone") == nil)

        // Incremental append must match full make(from:) across segments and boundaries
        let entries: [StreamTimelineEntry] = [
            tool("read", "1", segment: 1),
            tool(hugeScript, "2", segment: 1),
            .message(id: "u1", segmentIndex: 1, role: "user", text: "hi", thinking: "", images: [], timestamp: ""),
            tool("edit", "3", segment: 1),
            tool("bash", "4", segment: 2),
            tool("write", "5", segment: 2),
        ]
        var incremental: [StreamTimelineRow] = []
        var prefix: [StreamTimelineEntry] = []
        for (idx, entry) in entries.enumerated() {
            prefix.append(entry)
            StreamTimelineRow.append(entry, at: idx, entries: prefix, to: &incremental)
            #expect(incremental == StreamTimelineRow.make(from: prefix))
        }
    }
}

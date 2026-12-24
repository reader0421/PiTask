import Foundation
import PiTaskCore
import PiTaskDesignSystem
import Testing

@Suite("Mermaid Parser & Code Media Blob Tests")
struct MermaidParserTests {
    @Test("Parses flowchart LR with quoted Chinese labels containing arrows")
    func flowchartWithChineseQuotedLabels() throws {
        let src = """
        flowchart LR
            P1["阶段 1: 底座现状盘点与方案定稿"] --> P2["阶段 2: Workbench 监控中心与 0-Token 机制升级"]
            P2 --> P3["阶段 3: 标杆项目打样 -> 各项目独立子任务分批改造"]
            P3 --> P4["阶段 4: 全项目常态化巡检闭环与 SOP 范例固化"]
        """
        let diagram = MermaidParser.parse(src)
        guard case let .flowchart(fc) = diagram else {
            Issue.record("Expected flowchart diagram, got \(diagram)")
            return
        }
        #expect(fc.direction == .lr)
        #expect(fc.isStateDiagram == false)
        #expect(fc.nodes.count == 4)
        #expect(fc.edges.count == 3)
        #expect(fc.nodes[0].id == "P1")
        #expect(fc.nodes[0].label == "阶段 1: 底座现状盘点与方案定稿")
        #expect(fc.nodes[2].label == "阶段 3: 标杆项目打样 -> 各项目独立子任务分批改造")
    }

    @Test("Parses flowchart subgraphs, shapes, and edge labels")
    func flowchartSubgraphAndEdgeLabels() throws {
        let src = """
        graph TD
            subgraph Backend["API Services"]
                A([Start]) -->|valid| B{Auth?}
                B -- retry --> A
                B -.->|ok| C[(Database)]
            end
        """
        let diagram = MermaidParser.parse(src)
        guard case let .flowchart(fc) = diagram else {
            Issue.record("Expected flowchart diagram")
            return
        }
        #expect(fc.direction == .td)
        #expect(fc.nodes.count == 3)
        #expect(fc.nodes[0].shape == .stadium)
        #expect(fc.nodes[1].shape == .diamond)
        #expect(fc.nodes[2].shape == .cylinder)
        #expect(fc.subgraphs.count == 1)
        #expect(fc.subgraphs[0].title == "API Services")
        #expect(fc.edges.count == 3)
        #expect(fc.edges[0].label == "valid")
        #expect(fc.edges[1].label == "retry")
        #expect(fc.edges[2].style == .dashed)
        #expect(fc.edges[2].label == "ok")
    }

    @Test("Parses sequenceDiagram participants and messages")
    func sequenceDiagram() throws {
        let src = """
        sequenceDiagram
            actor U as User
            participant App as PiTask
            participant Pi as pi --mode rpc
            U->>App: Send prompt
            App->>Pi: JSONL prompt frame
            Pi-->>App: message_end
        """
        let diagram = MermaidParser.parse(src)
        guard case let .sequence(seq) = diagram else {
            Issue.record("Expected sequence diagram")
            return
        }
        #expect(seq.participants.count == 3)
        #expect(seq.participants[0].isActor == true)
        #expect(seq.participants[1].label == "PiTask")
        #expect(seq.messages.count == 3)
        #expect(seq.messages[2].isDashed == true)
        #expect(seq.messages[2].label == "message_end")
    }

    @Test("Parses stateDiagram-v2 transitions and terminal nodes")
    func stateDiagram() throws {
        let src = """
        stateDiagram-v2
            [*] --> Idle
            Idle --> Running : prompt
            Running --> [*]
        """
        let diagram = MermaidParser.parse(src)
        guard case let .flowchart(fc) = diagram else {
            Issue.record("Expected state diagram")
            return
        }
        #expect(fc.isStateDiagram == true)
        #expect(fc.edges.count == 3)
        #expect(fc.edges[1].label == "prompt")
        #expect(fc.nodes.filter { $0.shape == .terminal }.count == 2)
    }

    @Test("Gracefully falls back for unsupported diagram kinds")
    func unsupportedFallback() {
        let diagram = MermaidParser.parse("gantt\n  title Release\n  section A\n  Task1 :a1, 2026-01-01, 3d")
        guard case let .unsupported(kind) = diagram else {
            Issue.record("Expected unsupported fallback")
            return
        }
        #expect(kind == "gantt")
    }

    @Test("GitService.readRepositoryBlob reads workspace and committed binary blobs")
    func readBinaryBlob() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-media-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let git = GitService()
        // Init repo and commit a tiny PNG signature binary
        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let imgURL = tmp.appendingPathComponent("demo.png")
        try pngHeader.write(to: imgURL)

        let initProc = Process()
        initProc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        initProc.currentDirectoryURL = tmp
        initProc.arguments = ["init", "-b", "main"]
        try initProc.run()
        initProc.waitUntilExit()

        for args in [
            ["config", "user.name", "Test"],
            ["config", "user.email", "test@example.com"],
            ["add", "demo.png"],
            ["commit", "-m", "add demo.png"],
        ] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.currentDirectoryURL = tmp
            p.arguments = args
            try p.run()
            p.waitUntilExit()
        }

        let ws = try await git.readRepositoryBlob(repoPath: tmp.path, path: "demo.png", revision: nil)
        #expect(ws.data == pngHeader)
        #expect(ws.size == Int64(pngHeader.count))

        let rev = try await git.readRepositoryBlob(repoPath: tmp.path, path: "demo.png", revision: "HEAD")
        #expect(rev.data == pngHeader)
        #expect(rev.revisionLabel == "HEAD")
    }
}

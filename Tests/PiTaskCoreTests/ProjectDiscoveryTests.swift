import Foundation
import Testing
@testable import PiTaskCore

@Suite("Project discovery")
struct ProjectDiscoveryTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var paths: PiTaskPaths {
        PiTaskPaths(dataDir: root.appendingPathComponent("data"), appSupportDir: root.appendingPathComponent("runtime"))
    }

    @Test func legacyAndExactMatches() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(paths: paths)
        let original = try store.create(slug: "blue", name: "蓝色计划")
        #expect(try store.resolveProject(original.id) == original)
        #expect(try store.projectIndex().first?.aliases == [])
        try store.update(original.slug, aliases: [" Sky ", "SKY", "蓝图"])
        for ref in ["BLUE", " 蓝色计划 ", "sky", "蓝图"] {
            #expect(try store.resolveProject(ref).id == original.id)
        }
        #expect(try store.searchProjects("蓝色").first?.matchReason == "partial_name")
        #expect(throws: PiTaskError.self) { try store.resolveProject("蓝色") }
        try store.create(slug: "other", name: "蓝色计划", aliases: ["sky", "blue"])
        #expect(try store.resolveProject("blue").id == original.id)
        #expect(throws: ProjectDiscoveryError.self) { try store.resolveProject("sky") }
        #expect(throws: ProjectDiscoveryError.self) { try store.resolveProject("蓝色计划") }
        try store.update(original.id, archived: true)
        #expect(try store.resolveProject("blue", includeArchived: true).id == original.id)
        #expect(throws: PiTaskError.self) { try store.projectContext("blue") }
        #expect(try store.projectIndex().map(\.slug) == ["other"])
        #expect(try store.searchProjects("sky").map(\.slug) == ["other"])
    }

    @Test func projectionAndDirectoryValidation() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(paths: paths)
        let project = try store.create(slug: "demo", name: "示例", externalRefs: ["tracker": "different-id"])
        try store.update(project.id, externalActions: [.init(name: "private", kind: .command, targetTemplate: "not-for-context")],
                         metadata: ["note": "private-note"])
        #expect(throws: PiTaskError.self) { try store.projectPath("demo") }
        let guide = root.appendingPathComponent("AGENTS.md")
        try Data("private-body".utf8).write(to: guide)
        try store.addRepository(to: project.id, slug: "web", name: "网站", path: root.path)
        #expect(try store.projectPath("示例").path == root.standardizedFileURL.path)
        try store.addRepository(to: project.id, slug: "api", path: guide.path)
        #expect(throws: ProjectDiscoveryError.self) { try store.projectPath("demo") }
        #expect(throws: ProjectDiscoveryError.pathUnavailable("demo/api")) { try store.projectPath("demo/api") }
        for invalid in ["demo/web/sub", "demo/..", "demo/", "demo//web", "demo/unknown"] {
            #expect(throws: PiTaskError.self) { try store.projectPath(invalid) }
        }
        #expect(try store.projectPath("示例/网站").repositoryId != nil)
        let index = try CanonicalJSON.encodeCompact(store.projectIndex())
        #expect(!index.contains(root.path) && !index.contains("different-id"))
        let context = try store.projectContext("demo")
        #expect(context.externalRefs["tracker"] == "different-id")
        #expect(context.repositories.first?.exists == false)
        #expect(context.repositories.last?.agentsPath == guide.standardizedFileURL.path)
        let json = try CanonicalJSON.encodeCompact(context)
        for excluded in ["private-note", "private-body", "not-for-context", "commands", "metadata", "external_actions"] {
            #expect(!json.contains(excluded))
        }
        try store.update(project.id, workspacePath: .some(root.path), externalRefs: [:])
        #expect(try store.projectPath("demo").repositoryId == nil)
        #expect(try store.projectContext("demo").externalRefs.isEmpty)
        #expect(throws: PiTaskError.self) { try ProjectStore.parseExternalRefs(["tool=https://example.invalid"]) }
        #expect(throws: PiTaskError.self) { try ProjectStore.parseExternalRefs(["Tool=a", "tool=b"]) }
    }

    @Test func mcpDiscovery() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try PiTaskEnvironment(paths: paths, initializeStorage: true)
        try env.projects.create(slug: "demo", name: "示例", aliases: ["sample"])
        try env.projects.addRepository(to: "demo", slug: "api", path: root.path)
        let server = MCPServer(env: env)
        for (tool, expected) in [("list", "repository_count"), ("search", "partial_alias"),
                                 ("context", "external_refs"), ("path", "repository_id")] {
            let args = tool == "list" ? "{}" : tool == "search" ? #"{"query":"sam"}"# : #"{"ref":"示例"}"#
            let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"pitask_project_\#(tool)","arguments":\#(args)}}"#
            let response = try #require(server.handleRequestData(Data(request.utf8)))
            #expect(String(decoding: response, as: UTF8.self).contains(expected))
        }
    }

    @Test func flattenedRepositoryCatalogAndWorkspaceInfo() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try PiTaskEnvironment(paths: paths, initializeStorage: true)
        let active = try env.projects.create(slug: "alpha", name: "Alpha")
        try env.projects.addRepository(to: active.id, slug: "web", name: "Web", path: root.path)
        let archived = try env.projects.create(slug: "legacy", name: "Legacy")
        try env.projects.addRepository(to: archived.id, slug: "old", name: "Old", path: root.appendingPathComponent("missing").path)
        try env.projects.update(archived.id, archived: true)

        let activeRepos = try env.projects.listRepositories()
        #expect(activeRepos.count == 1)
        #expect(activeRepos.first?.projectId == active.id)
        #expect(activeRepos.first?.slug == "web")
        #expect(activeRepos.first?.exists == true)

        let allRepos = try env.projects.listRepositories(includeArchived: true)
        #expect(allRepos.count == 2)
        #expect(allRepos.first(where: { $0.slug == "old" })?.exists == false)

        let info = WorkspaceInfo(paths: paths)
        #expect(info.projectsDir == paths.projectsDir.path)
        #expect(info.schemaVersion == PiTaskSchema.currentVersion)
    }

    @Test func stewardTasksMultiProjectNavigationSnapshotAndDiscovery() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try PiTaskEnvironment(paths: paths, initializeStorage: true)
        _ = try env.initializeWorkspace()

        let primary = try env.projects.create(slug: "app-v2", name: "App V2")
        let legacy = try env.projects.create(slug: "app-legacy", name: "App Legacy")
        let repoV2 = root.appendingPathComponent("repo-v2")
        let repoLegacy = root.appendingPathComponent("repo-legacy")
        try FileManager.default.createDirectory(at: repoV2, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoLegacy, withIntermediateDirectories: true)
        try env.projects.addRepository(to: primary.id, slug: "backend-v2", path: repoV2.path)
        try env.projects.addRepository(to: legacy.id, slug: "backend-old", path: repoLegacy.path)

        let steward = try env.tasks.createTask(
            title: "App Steward",
            projectId: primary.id,
            secondaryProjectIds: [legacy.id, primary.id, legacy.id],
            projectSlug: primary.slug,
            kind: .steward
        )
        #expect(steward.kind == .steward)
        #expect(steward.secondaryProjectIds == [legacy.id])
        #expect(steward.managesProject(primary.id))
        #expect(steward.managesProject(legacy.id))

        // Stewards must remain root tasks; subtasks under a steward are standard tasks
        #expect(throws: PiTaskError.self) {
            _ = try env.tasks.createTask(title: "Invalid Child Steward", parentId: steward.id, kind: .steward)
        }
        let child = try env.tasks.createTask(title: "Feature Subtask", parentId: steward.id)
        #expect(child.kind == .standard)
        #expect(throws: PiTaskError.self) {
            _ = try env.tasks.updateTask(child.id, kind: .steward)
        }
        let otherRoot = try env.tasks.createTask(title: "Global Initiative")
        #expect(throws: PiTaskError.self) {
            _ = try env.tasks.updateTask(steward.id, parentId: .some(otherRoot.id))
        }

        // Filtering by secondary project finds both the steward and its child tree
        let legacyTree = try env.tasks.buildTree(projectId: legacy.id)
        #expect(legacyTree.map(\.task.id) == [steward.id])
        #expect(legacyTree.first?.children.map(\.task.id) == [child.id])

        // Project context deterministically discovers the resident steward for both primary & secondary projects
        let primaryCtx = try env.projectContext("app-v2")
        #expect(primaryCtx.stewardTasks.count == 1)
        #expect(primaryCtx.stewardTasks.first?.id == steward.id)
        #expect(primaryCtx.stewardTasks.first?.isPrimaryProject == true)

        let legacyCtx = try env.projectContext("app-legacy")
        #expect(legacyCtx.stewardTasks.count == 1)
        #expect(legacyCtx.stewardTasks.first?.id == steward.id)
        #expect(legacyCtx.stewardTasks.first?.isPrimaryProject == false)

        // TaskBrief includes secondary project repositories and secrets across both projects
        _ = try env.secrets.requestSlot(
            id: "legacy-db",
            title: "Legacy DB",
            kind: .env,
            scope: .project,
            projectId: legacy.id,
            fields: [.init(key: "DB_HOST", label: "Host")]
        )
        let brief = try env.briefBuilder.build(taskId: steward.id)
        #expect(brief.secondaryProjects.map(\.slug) == ["app-legacy"])
        #expect(brief.secondaryProjects.first?.repositories.map(\.slug) == ["backend-old"])
        #expect(brief.availableSecrets.map(\.id) == ["legacy-db"])

        // Snapshot export keeps standard task `kind` nil while round-tripping steward & secondary projects
        let snapURL = env.paths.snapshotsDir.appendingPathComponent("tasks.json")
        let snap = try CanonicalJSON.decode(SnapshotEnvelope<TaskSnapshotItem>.self, from: snapURL)
        #expect(snap.items.first(where: { $0.id == otherRoot.id })?.kind == nil)
        #expect(snap.items.first(where: { $0.id == steward.id })?.kind == "steward")
        #expect(snap.items.first(where: { $0.id == steward.id })?.projectIds == [legacy.id])

        _ = try env.snapshots.rebuild(into: env.db)
        let rebuiltSteward = try env.tasks.requireTask(steward.id)
        #expect(rebuiltSteward.kind == .steward)
        #expect(rebuiltSteward.secondaryProjectIds == [legacy.id])
    }
}

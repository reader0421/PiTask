import Darwin
import Foundation
import Testing
@testable import PiTaskCore

struct WorkspaceRefreshTests {
    @Test func sharedNavigationPreservesHiddenParentsAndProjectInheritance() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try PiTaskEnvironment(paths: .init(dataDir: root, appSupportDir: root))
        let parent = try env.tasks.createTask(title: "Parent", projectId: "one", status: .archived)
        let child = try env.tasks.createTask(title: "Child", parentId: parent.id)
        _ = try env.tasks.createTask(title: "Other", projectId: "two")
        _ = try env.tasks.addCheckpoint(taskId: child.id, summary: "Ready")
        let nav = try env.tasks.navigation(projectId: "one")
        #expect(nav.directory.count == 3 && nav.tasks.count == 2)
        #expect(nav.tree(includeArchived: true).first?.children.first?.id == child.id)
        #expect(nav.tree(includeArchived: false).first?.id == child.id)
        #expect(nav.tree(includeArchived: false).first?.latestCheckpoint?.summary == "Ready")
    }

    @Test func repositorySettingsPersistIndependentlyAndCheckTheProjectFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try PiTaskEnvironment(paths: .init(dataDir: root, appSupportDir: root))
        let store = env.projects
        try store.create(slug: "example", name: "Example")
        let project = try store.addRepository(to: "example", slug: "repo", path: root.path, defaultOpenerId: "editor")
        let repo = try #require(project.repositories.first)
        let renamed = try store.updateRepository(in: project.id, repoIdentifier: repo.id, name: " Updated ")
        #expect(renamed.repositories.first?.defaultOpenerId == "editor")
        try store.updateRepository(in: project.slug, repoIdentifier: repo.slug, defaultOpenerId: .some(nil))
        let saved = try #require(store.require(project.slug).repositories.first)
        #expect(saved.name == "Updated" && saved.defaultOpenerId == nil)
        let copy = env.paths.projectsDir.appendingPathComponent("copy.json")
        try CanonicalJSON.atomicWrite(project, to: copy)
        #expect(throws: PiTaskError.self) { try store.require("copy") }
    }

    @Test func ipcRefusesToUnlinkAnOrdinaryFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("keep".utf8).write(to: url)
        let server = UnixSocketIPCServer(socketURL: url) { _ in }
        #expect(throws: PiTaskError.self) { try server.start() }
        server.stop()
        #expect(try Data(contentsOf: url) == Data("keep".utf8))
    }

    @Test func ipcReadsRealStreamAndRejectsOversizePackets() throws {
        let frame = IPCNotificationFrame(event: "secret_requested", taskId: "T-1", slotId: "slot")
        for oversize in [false, true] {
            var pair: [Int32] = [-1, -1]
            try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
            let reader = pair[0], writer = pair[1]
            defer { close(reader); close(writer) }
            let line = try CanonicalJSON.encodeCompact(frame) + "\n"
            let bytes = Data((line + (oversize ? String(repeating: " ", count: 65_536) : "")).utf8)
            // Preload both cases before starting the receive deadline. Do not
            // rely on another worker becoming available during parallel tests.
            var size: Int32 = 131_072
            try #require(setsockopt(writer, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size)) == 0)
            try #require(setsockopt(reader, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size)) == 0)
            let sent = bytes.withUnsafeBytes { send(writer, $0.baseAddress, $0.count, MSG_DONTWAIT) }
            try #require(sent == bytes.count)
            try #require(shutdown(writer, SHUT_WR) == 0)
            var received: [IPCNotificationFrame] = []
            UnixSocketIPCServer.receive(reader) { received.append($0) }
            #expect(received == (oversize ? [] : [frame]))
        }
    }
}

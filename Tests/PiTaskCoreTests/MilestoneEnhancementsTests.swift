import Foundation
import PiTaskCore
import Testing

@Suite("Milestone Skipped, Delete & Subtask Binding Tests")
struct MilestoneEnhancementsTests {
    @Test("Skipped milestone satisfies downstream DAG dependencies, delete cascades cleanly, and subtask links round-trip")
    func milestoneSkippedDeleteAndSubtaskLinks() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-ms-enhance-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let paths = PiTaskPaths(
            dataDir: tmp.appendingPathComponent("data"),
            appSupportDir: tmp.appendingPathComponent("support"),
            cacheDir: tmp.appendingPathComponent("cache")
        )
        let env = try PiTaskEnvironment(paths: paths)

        let parent = try env.tasks.createTask(title: "Parent Rollout")
        let m1 = try env.tasks.addMilestone(taskId: parent.id, title: "Optional Prep")
        let m2 = try env.tasks.addMilestone(taskId: parent.id, title: "Main Execution", dependsOn: [m1.id])
        let m3 = try env.tasks.addMilestone(taskId: parent.id, title: "Redundant Branch", dependsOn: [m1.id])

        // Initially m2 is blocked by m1
        let initial = try env.tasks.listMilestones(taskId: parent.id)
        #expect(initial.first(where: { $0.id == m2.id })?.ready == false)
        #expect(initial.first(where: { $0.id == m2.id })?.blockedBy == [m1.id])

        // Marking m1 skipped unlocks m2 without marking m1 done
        _ = try env.tasks.updateMilestone(taskId: parent.id, id: m1.id, status: .skipped, note: "Not needed")
        let afterSkip = try env.tasks.listMilestones(taskId: parent.id)
        #expect(afterSkip.first(where: { $0.id == m1.id })?.status == .skipped)
        #expect(afterSkip.first(where: { $0.id == m2.id })?.ready == true)
        #expect(afterSkip.first(where: { $0.id == m2.id })?.blockedBy.isEmpty == true)

        // Subtask bound to m2 and m3
        let sub2 = try env.tasks.createTask(title: "Exec Subtask", parentId: parent.id, milestoneId: m2.id)
        let sub3 = try env.tasks.createTask(title: "Branch Subtask", parentId: parent.id, milestoneId: m3.id)
        #expect(sub2.milestoneId == m2.id)
        #expect(sub3.milestoneId == m3.id)

        let withLinks = try env.tasks.listMilestones(taskId: parent.id)
        #expect(withLinks.first(where: { $0.id == m2.id })?.linkedTaskIds == [sub2.id])
        #expect(withLinks.first(where: { $0.id == m3.id })?.linkedTaskIds == [sub3.id])

        // Deleting m3 removes it from DAG and clears sub3.milestoneId
        try env.tasks.deleteMilestone(taskId: parent.id, id: m3.id)
        let afterDelete = try env.tasks.listMilestones(taskId: parent.id)
        #expect(afterDelete.contains(where: { $0.id == m3.id }) == false)
        let reloadedSub3 = try env.tasks.requireTask(sub3.id)
        #expect(reloadedSub3.milestoneId == nil)

        // Snapshot rebuild preserves skipped status and milestone_id links
        let rebuilt = try env.snapshots.rebuild(into: env.db)
        #expect(rebuilt.milestones == 2)
        let afterRestore = try env.tasks.listMilestones(taskId: parent.id)
        #expect(afterRestore.first(where: { $0.id == m1.id })?.status == .skipped)
        #expect(afterRestore.first(where: { $0.id == m2.id })?.linkedTaskIds == [sub2.id])
    }
}

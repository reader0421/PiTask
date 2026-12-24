import Foundation

/// Flat directory, filtered tasks and both sidebar trees share one set of
/// counters. Rebuild parent links after filtering so visible children of hidden
/// parents are still accessible at the root, in the original sort order.
public struct TaskNavigation: Sendable {
    public let directory: [TaskRecord]
    public let tasks: [TaskRecord]
    fileprivate let nodes: [TaskTreeNode]

    public func tree(includeArchived: Bool) -> [TaskTreeNode] {
        let visible = includeArchived ? nodes : nodes.filter { $0.task.status != .archived }
        let ids = Set(visible.map(\.id))
        var children: [String: [TaskTreeNode]] = [:]
        var roots: [TaskTreeNode] = []
        for node in visible {
            if let parent = node.task.parentId, ids.contains(parent) {
                children[parent, default: []].append(node)
            } else {
                roots.append(node)
            }
        }
        func link(_ node: TaskTreeNode) -> TaskTreeNode {
            var result = node
            result.children = (children[node.id] ?? []).map(link)
            return result
        }
        return roots.map(link)
    }
}

extension TaskStore {
    public func buildTree(projectId: String? = nil, includeArchived: Bool = false) throws -> [TaskTreeNode] {
        try navigation(projectId: projectId).tree(includeArchived: includeArchived)
    }

    public func navigation(projectId: String? = nil) throws -> TaskNavigation {
        let directory = try listTasks()
        let tasks: [TaskRecord]
        if let projectId {
            if projectId.isEmpty {
                tasks = directory.filter { $0.projectId.isEmpty && $0.secondaryProjectIds.isEmpty }
            } else {
                let byId = Dictionary(uniqueKeysWithValues: directory.map { ($0.id, $0) })
                func matchesOrInheritsFromSteward(_ item: TaskRecord) -> Bool {
                    if item.managesProject(projectId) { return true }
                    var cursor = item.parentId
                    var visited: Set<String> = [item.id]
                    while let pid = cursor, !pid.isEmpty, visited.insert(pid).inserted, let parent = byId[pid] {
                        if parent.managesProject(projectId) { return true }
                        cursor = parent.parentId
                    }
                    return false
                }
                tasks = directory.filter(matchesOrInheritsFromSteward)
            }
        } else {
            tasks = directory
        }
        let milestoneRows = try db.query("SELECT task_id, title, status FROM milestones ORDER BY sort_order ASC, id ASC;")
        var mTotal: [String: Int] = [:]
        var mDone: [String: Int] = [:]
        var mBlocked: [String: Int] = [:]
        var activeMilestoneByTask: [String: String] = [:]
        for row in milestoneRows {
            let tid = try row.string("task_id")
            let st = try row.string("status")
            mTotal[tid, default: 0] += 1
            if st == MilestoneStatus.done.rawValue {
                mDone[tid, default: 0] += 1
            } else if st == MilestoneStatus.blocked.rawValue {
                mBlocked[tid, default: 0] += 1
            } else if st == MilestoneStatus.active.rawValue, activeMilestoneByTask[tid] == nil {
                activeMilestoneByTask[tid] = try row.string("title")
            }
        }

        let inboxRows = try db.query("SELECT to_task_id, COUNT(*) AS cnt FROM inbox WHERE state = 'unread' GROUP BY to_task_id;")
        var unreadMap: [String: Int] = [:]
        for row in inboxRows {
            unreadMap[try row.string("to_task_id")] = try row.int("cnt")
        }

        let todoRows = try db.query("SELECT task_id, COUNT(*) AS cnt FROM todos WHERE status = 'open' AND task_id IS NOT NULL GROUP BY task_id;")
        var openTodoMap: [String: Int] = [:]
        for row in todoRows {
            if let tid = try row.optionalString("task_id") {
                openTodoMap[tid] = try row.int("cnt")
            }
        }

        let ckptRows = try db.query("""
            SELECT c.id, c.task_id, c.summary, c.level, c.meta_json, c.actor, c.created_at
            FROM checkpoints c
            INNER JOIN (
                SELECT task_id, MAX(id) AS max_id FROM checkpoints GROUP BY task_id
            ) latest ON c.id = latest.max_id;
        """)
        var latestCkptMap: [String: CheckpointRecord] = [:]
        for row in ckptRows {
            let ckpt = try decodeCheckpoint(row)
            latestCkptMap[ckpt.taskId] = ckpt
        }

        let nodes = tasks.map { task in
            TaskTreeNode(
                task: task,
                milestonesTotal: mTotal[task.id] ?? 0,
                milestonesDone: mDone[task.id] ?? 0,
                milestonesBlocked: mBlocked[task.id] ?? 0,
                unreadInboxCount: unreadMap[task.id] ?? 0,
                openTodosCount: openTodoMap[task.id] ?? 0,
                activeMilestoneTitle: activeMilestoneByTask[task.id],
                latestCheckpoint: latestCkptMap[task.id]
            )
        }
        return TaskNavigation(directory: directory, tasks: tasks, nodes: nodes)
    }
}

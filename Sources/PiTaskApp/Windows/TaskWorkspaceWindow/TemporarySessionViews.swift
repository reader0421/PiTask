import SwiftUI
import PiTaskCore
import PiTaskDesignSystem

extension TemporarySessionRecord {
    var displayTitle: String { title.isEmpty ? L10n.catalog("Temporary Session") : title }
}

struct TemporarySessionSidebar: View {
    let appState: PiTaskAppState
    let sessions: [TemporarySessionRecord]
    let revealMatches: Bool
    @State private var expanded = false
    @State private var hoveredId: String?
    @State private var discard: TemporarySessionRecord?

    var body: some View {
        let ordered = sessions.sorted { lhs, rhs in
            // Viewing refreshes retention, not the position of the row under the pointer.
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id > rhs.id
        }
        let hasAttention = sessions.contains { appState.taskAttentionByTask[$0.id] != nil }

        VStack(alignment: .leading, spacing: TaskSidebarMetrics.compactRowSpacing) {
            if !ordered.isEmpty {
                TaskSidebarSectionHeader(
                    title: L10n.t("临时会话", "Temporary Sessions"),
                    count: ordered.count,
                    isExpanded: expanded,
                    hasCollapsedAttention: hasAttention,
                    attentionHelp: L10n.t("有临时会话待你处理", "A temporary session needs your review"),
                    onToggle: {
                        withAnimation(.easeOut(duration: 0.14)) { expanded.toggle() }
                    }
                )

                if expanded {
                    ForEach(ordered, id: \.id) { session in
                        sessionRow(session)
                    }
                }
            }
        }
        .onChange(of: appState.selectedTaskId, initial: true) { _, id in
            if let id, sessions.contains(where: { $0.id == id }) {
                expanded = true
            }
        }
        .onChange(of: revealMatches, initial: true) { _, reveal in
            if reveal { expanded = true }
        }
        .alert(L10n.catalog("Discard session?"), isPresented: Binding(
            get: { discard != nil }, set: { if !$0 { discard = nil } }
        ), presenting: discard) { session in
            Button(L10n.catalog("Discard"), role: .destructive) {
                if !appState.isSessionProtected(session.id) { appState.discardTemporarySession(session.id) }
            }
            Button(L10n.catalog("Cancel"), role: .cancel) {}
        } message: { session in
            Text(session.displayTitle + "\n" + L10n.catalog("This permanently deletes this conversation and its session files. Repositories and external changes are not reverted."))
        }
    }

    private func sessionRow(_ session: TemporarySessionRecord) -> some View {
        let attention = appState.taskAttentionByTask[session.id]
        let isHovered = hoveredId == session.id
        let isSelected = appState.selectedTaskId == session.id

        return HStack(spacing: 5) {
            Button { appState.selectedTaskId = session.id } label: {
                let sessRuntime = appState.runtimeKind(for: session.id)
                HStack(spacing: TaskSidebarMetrics.iconTitleSpacing) {
                    StreamStatusDot(status: appState.streamStatusByTask[session.id] ?? .stopped)
                        .frame(width: TaskSidebarMetrics.iconSlotWidth, height: TaskSidebarMetrics.iconSlotWidth)
                    Text(session.displayTitle)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.92))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(sessRuntime.badgeTitle(compact: true))
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(
                            (sessRuntime != .pi ? PiTaskTheme.accent.opacity(0.14) : PiTaskTheme.inputBackground),
                            in: Capsule()
                        )
                        .foregroundStyle(sessRuntime != .pi ? PiTaskTheme.accent : Color.secondary.opacity(0.75))
                    if session.pinned && !isHovered {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(PiTaskTheme.accent.opacity(0.7))
                    }
                    if attention == .errored {
                        Text(L10n.t("异常", "Error"))
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(PiTaskTheme.errorColor.opacity(0.18), in: Capsule())
                            .foregroundStyle(PiTaskTheme.errorColor)
                    } else if attention == .completed {
                        Text(L10n.t("待处理", "Review"))
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(PiTaskTheme.warnColor.opacity(0.18), in: Capsule())
                            .foregroundStyle(PiTaskTheme.warnColor)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .help(session.displayTitle + "\n" + session.updatedAt)

            if isHovered {
                Button { appState.toggleSessionPin(session.id) } label: {
                    Image(systemName: session.pinned ? "pin.slash" : "pin")
                        .font(.system(size: 10.5))
                        .foregroundStyle(session.pinned ? PiTaskTheme.accent : Color.secondary)
                }
                .help(L10n.catalog(session.pinned ? "Unpin" : "Pin to keep"))

                Button { discard = session } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .help(L10n.catalog("Discard"))
                .disabled(appState.isSessionProtected(session.id))
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, TaskSidebarMetrics.levelZeroIconLeading)
        .padding(.trailing, 8)
        .padding(.vertical, TaskSidebarMetrics.compactRowVerticalPadding)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isSelected
                        ? PiTaskModuleAccent.task.color.opacity(0.16)
                        : (isHovered ? PiTaskTheme.surfaceElevated.opacity(0.72) : Color.clear)
                )
        )
        .overlay(alignment: .leading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(PiTaskModuleAccent.task.color)
                    .frame(width: 2.5)
                    .padding(.vertical, 6)
            }
        }
        .onHover { hovering in
            if hovering {
                hoveredId = session.id
            } else if hoveredId == session.id {
                hoveredId = nil
            }
        }
        .contextMenu {
            if appState.needsReview(for: session.id) {
                Button(L10n.t("标记已处理", "Mark Reviewed")) {
                    appState.markReviewed(session.id)
                }
            } else {
                Button(L10n.t("标为待处理", "Mark Needs Review")) {
                    appState.setNeedsReview(session.id, true)
                }
            }
            Divider()
            Button(L10n.catalog(session.pinned ? "Unpin" : "Pin to keep")) {
                appState.toggleSessionPin(session.id)
            }
            if !appState.isSessionProtected(session.id) {
                Button(L10n.catalog("Discard"), role: .destructive) {
                    discard = session
                }
            }
        }
    }
}

private func projectLabel(_ project: ProjectDefinition) -> String {
    "\(project.name) · \(project.slug)"
}

struct InlineProjectReferencesView: View {
    let appState: PiTaskAppState
    let taskId: String
    let primaryProjectId: String
    let primaryProject: TaskBriefProjectRef?

    var body: some View {
        let ids = appState.referencedProjectIds
        let activeProjects = appState.projects.filter { !$0.archived }
        let extraIds = ids.filter { id in
            guard !primaryProjectId.isEmpty else { return true }
            if id == primaryProjectId { return false }
            if let primaryProject, id == primaryProject.slug { return false }
            return true
        }
        let addableProjects = activeProjects.filter { !ids.contains($0.id) }

        HStack(spacing: 5) {
            if let primaryProject {
                PiTaskStatusBadge(primaryProject.name, tone: .tinted(PiTaskModuleAccent.project.color))
                    .help(L10n.t("主项目：\(primaryProject.name) · \(primaryProject.slug)", "Primary project: \(primaryProject.name) · \(primaryProject.slug)"))
            }

            ForEach(extraIds, id: \.self) { id in
                let project = activeProjects.first { $0.id == id }
                HStack(spacing: 3) {
                    Text(project?.name ?? id)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button {
                        appState.setReferencedProjects(taskId, projectIds: ids.filter { $0 != id })
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.catalog("Remove reference"))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(PiTaskTheme.inputBackground, in: Capsule())
                .overlay(Capsule().stroke(PiTaskTheme.subtleBorder, lineWidth: 0.75))
                .help(project.map { L10n.t("引用项目：\($0.name) · \($0.slug)", "Referenced project: \($0.name) · \($0.slug)") } ?? id)
            }

            if !addableProjects.isEmpty {
                Menu {
                    let recent = appState.recentProjectIds.compactMap { id in
                        addableProjects.first { $0.id == id }
                    }
                    if !recent.isEmpty {
                        Section(L10n.t("最近使用", "Recent")) {
                            ForEach(recent) { project in
                                Button(projectLabel(project)) {
                                    appState.setReferencedProjects(taskId, projectIds: ids + [project.id])
                                }
                            }
                        }
                        Divider()
                    }
                    ForEach(addableProjects.filter { !appState.recentProjectIds.contains($0.id) }) { project in
                        Button(projectLabel(project)) {
                            appState.setReferencedProjects(taskId, projectIds: ids + [project.id])
                        }
                    }
                } label: {
                    HStack(spacing: 2.5) {
                        Image(systemName: "plus")
                            .font(.system(size: 8.5, weight: .bold))
                        Text(L10n.t("引用", "Ref"))
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.04), in: Capsule())
                    .overlay(Capsule().stroke(PiTaskTheme.subtleBorder, lineWidth: 0.75))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(L10n.t("添加其他关联项目到本任务上下文", "Attach additional project references to this task"))
            }

            if appState.isTemporarySession(taskId) {
                Button {
                    appState.promotionRequestId = taskId
                } label: {
                    Text(L10n.catalog("Convert to Task"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(PiTaskTheme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(PiTaskTheme.accent.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(appState.isSessionProtected(taskId))
                .keyboardShortcut("p", modifiers: [.command, .shift])
            }
        }
    }
}

struct SessionPromotionSheet: View {
    let appState: PiTaskAppState
    let session: TemporarySessionRecord
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var primary: String
    @State private var references: [String]

    init(appState: PiTaskAppState, session: TemporarySessionRecord) {
        self.appState = appState
        self.session = session
        _title = State(initialValue: session.title)
        _primary = State(initialValue: session.projectIds.count == 1 ? session.projectIds[0] : "")
        _references = State(initialValue: session.projectIds)
    }

    var body: some View {
        let projects = appState.projects.filter { !$0.archived }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let unavailable = references.filter { id in !projects.contains { $0.id == id } }
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.catalog("Convert to Task")).font(.title2.bold())
            Text(session.displayTitle).lineLimit(2).foregroundStyle(.secondary)
            TextField(L10n.catalog("Task title"), text: $title)
            Picker(L10n.catalog("Primary project"), selection: $primary) {
                Text(L10n.catalog("No Project")).tag("")
                ForEach(projects) { project in Text(projectLabel(project)).tag(project.id) }
            }
            .onChange(of: primary) { _, id in
                if !id.isEmpty && !references.contains(id) { references.append(id) }
            }
            Text(L10n.catalog("Projects to keep")).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(unavailable, id: \.self) { id in
                        Button(L10n.catalog("Remove unavailable project") + ": " + id) {
                            if primary == id { primary = "" }
                            references.removeAll { $0 == id }
                        }
                    }
                    ForEach(projects) { project in
                        Toggle(projectLabel(project), isOn: Binding(
                            get: { references.contains(project.id) },
                            set: { selected in
                                references.removeAll { $0 == project.id }
                                if selected { references.append(project.id) }
                            }
                        ))
                        .disabled(project.id == primary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 160)
            if !Set(session.projectIds).isSubset(of: references) {
                Text(L10n.catalog("Unchecked projects will be removed from the references."))
                    .foregroundStyle(PiTaskTheme.warnColor)
            }
            Text(L10n.catalog("The conversation, attachments and session files will move to the task."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L10n.catalog("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.catalog("Convert to Task")) {
                    appState.promoteTemporarySession(session.id, title: trimmed, projectId: primary, projectIds: references)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty || !unavailable.isEmpty || !appState.isTemporarySession(session.id) || appState.isSessionProtected(session.id))
            }
        }
        .padding(22).frame(width: 470)
    }
}

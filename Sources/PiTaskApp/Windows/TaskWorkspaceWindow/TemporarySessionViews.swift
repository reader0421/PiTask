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

        VStack(alignment: .leading, spacing: 2) {
            if !ordered.isEmpty {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 14, height: 14)
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Text(L10n.t("临时会话", "Temporary Sessions"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("\(ordered.count)")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 0.5)
                            .background(PiTaskTheme.inputBackground, in: Capsule())
                        Spacer(minLength: 4)
                        if !expanded && hasAttention {
                            Circle()
                                .fill(PiTaskTheme.warnColor)
                                .frame(width: 7, height: 7)
                                .help(L10n.t("有临时会话待你处理", "A temporary session needs your review"))
                        }
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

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
                HStack(spacing: 6) {
                    Color.clear.frame(width: 14)
                    StreamStatusDot(status: appState.streamStatusByTask[session.id] ?? .stopped)
                    Text(session.displayTitle)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(Color.primary.opacity(isSelected ? 1 : 0.9))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(sessRuntime == .agyACP ? "ACP" : "Pi")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(
                            (sessRuntime == .agyACP ? PiTaskTheme.accent.opacity(0.14) : PiTaskTheme.inputBackground),
                            in: Capsule()
                        )
                        .foregroundStyle(sessRuntime == .agyACP ? PiTaskTheme.accent : Color.secondary.opacity(0.75))
                    if session.pinned && !isHovered {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(PiTaskTheme.accent.opacity(0.7))
                    }
                    if attention == .errored {
                        Text(L10n.t("异常", "Error"))
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(PiTaskTheme.errorColor.opacity(0.18), in: Capsule())
                            .foregroundStyle(PiTaskTheme.errorColor)
                    } else if attention == .completed {
                        Text(L10n.t("待处理", "Review"))
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(PiTaskTheme.warnColor.opacity(0.18), in: Capsule())
                            .foregroundStyle(PiTaskTheme.warnColor)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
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
        .pitaskSidebarRow(isSelected: isSelected)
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

struct ProjectReferenceBar: View {
    let appState: PiTaskAppState
    let taskId: String
    let primary: String

    var body: some View {
        let ids = appState.referencedProjectIds
        let projects = appState.projects.filter { !$0.archived }
        HStack(spacing: 8) {
            Menu {
                let recent = appState.recentProjectIds.compactMap { id in
                    projects.first { $0.id == id && !ids.contains(id) }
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
                ForEach(projects.filter { !ids.contains($0.id) && !appState.recentProjectIds.contains($0.id) }) { project in
                    Button(projectLabel(project)) {
                        appState.setReferencedProjects(taskId, projectIds: ids + [project.id])
                    }
                }
            } label: {
                Label(L10n.catalog("References"), systemImage: "folder.badge.plus")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(projects.allSatisfy { ids.contains($0.id) })
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ids, id: \.self) { id in
                        let project = projects.first { $0.id == id }
                        HStack(spacing: 4) {
                            Text(project.map(projectLabel) ?? id).lineLimit(1)
                            if id != primary && project?.slug != primary {
                                Button {
                                    appState.setReferencedProjects(taskId, projectIds: ids.filter { $0 != id })
                                } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain)
                                .help(L10n.catalog("Remove reference"))
                            }
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(PiTaskTheme.inputBackground, in: Capsule())
                    }
                }
            }
            .frame(height: 24)
            if appState.isTemporarySession(taskId) {
                Button(L10n.catalog("Convert to Task")) { appState.promotionRequestId = taskId }
                    .disabled(appState.isSessionProtected(taskId))
                    .keyboardShortcut("p", modifiers: [.command, .shift])
            }
        }
        .font(.callout)
        .padding(.horizontal, 18).padding(.bottom, 6)
        .background(PiTaskTheme.headerBackground)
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

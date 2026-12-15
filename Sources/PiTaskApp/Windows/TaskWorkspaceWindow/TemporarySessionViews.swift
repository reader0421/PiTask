import SwiftUI
import PiTaskCore
import PiTaskDesignSystem

private extension TemporarySessionRecord {
    var displayTitle: String { title.isEmpty ? L10n.catalog("Temporary Session") : title }
}

struct TemporarySessionSidebar: View {
    let appState: PiTaskAppState
    @State private var showAll = false
    @State private var pinnedOnly = false
    @State private var discard: TemporarySessionRecord?

    var body: some View {
        let sessions = appState.temporarySessions.sorted { $0.updatedAt > $1.updatedAt }
        let rows = pinnedOnly ? sessions.filter(\.pinned) : showAll ? sessions : Array(sessions.prefix(5))
        VStack(spacing: 3) {
            HStack {
                Text(L10n.catalog("Temporary Session"))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if sessions.count > 5 || pinnedOnly {
                    Button(L10n.catalog(showAll || pinnedOnly ? "Recent" : "All")) {
                        showAll = !(showAll || pinnedOnly)
                        pinnedOnly = false
                    }
                }
                if pinnedOnly || sessions.contains(where: \.pinned) {
                    Button { pinnedOnly.toggle() } label: {
                        Image(systemName: pinnedOnly ? "pin.fill" : "pin")
                    }
                    .help(L10n.catalog("Pinned Sessions"))
                }
            }
            .buttonStyle(.borderless)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 6)
            if pinnedOnly && rows.isEmpty {
                Text(L10n.catalog("No pinned sessions")).foregroundStyle(.secondary).font(.caption)
            } else if rows.count <= 5 {
                VStack(spacing: 4) {
                    ForEach(rows, id: \.id) { session in sessionRow(session) }
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(rows, id: \.id) { session in sessionRow(session) }
                    }
                }
                .frame(height: 186)
                .id([showAll, pinnedOnly])
            }
        }
        .padding(.horizontal, 6)
        .onChange(of: appState.selectedTaskId) { _, id in
            if let id, sessions.contains(where: { $0.id == id && !$0.pinned }) { pinnedOnly = false }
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
        return HStack(spacing: 5) {
            Button { appState.selectedTaskId = session.id } label: {
                HStack(spacing: 6) {
                    StreamStatusDot(status: appState.streamStatusByTask[session.id] ?? .stopped)
                    Text(session.displayTitle).lineLimit(1)
                    Spacer(minLength: 2)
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
                .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                .contentShape(Rectangle())
            }
            .help(session.displayTitle + "\n" + session.updatedAt)
            Button { appState.toggleSessionPin(session.id) } label: {
                Image(systemName: session.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(session.pinned ? PiTaskTheme.accent : Color.secondary)
            }
            .help(L10n.catalog(session.pinned ? "Unpin" : "Pin to keep"))
            Button { discard = session } label: {
                Image(systemName: "trash").foregroundStyle(.secondary)
            }
            .help(L10n.catalog("Discard"))
            .disabled(appState.isSessionProtected(session.id))
        }
        .buttonStyle(.plain)
        .font(.callout)
        .pitaskSidebarRow(isSelected: appState.selectedTaskId == session.id)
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

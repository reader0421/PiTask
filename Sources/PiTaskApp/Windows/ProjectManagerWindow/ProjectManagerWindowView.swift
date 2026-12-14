import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct ProjectManagerWindowView: View {
    @Bindable var appState: PiTaskAppState
    @State private var selectedProjectId: String?
    @State private var showCreateSheet = false

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: L10n.t("项目管理", "Projects"),
                subtitle: L10n.t("逻辑项目 × 0..N 代码库 × 外部快捷入口", "Projects × 0..N Repos × External Shortcuts"),
                module: .project
            ) {
                Button {
                    showCreateSheet = true
                } label: {
                    Label(L10n.t("新建项目", "New Project"), systemImage: "plus")
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.project.color))
            }

            PiTaskSplitLayout(sidebarWidth: 260, minSidebarWidth: 220, maxSidebarWidth: 360) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        PiTaskSectionLabel(L10n.t("项目列表", "Projects"))
                            .padding(.horizontal, 6)

                        if appState.projects.isEmpty {
                            Text(L10n.t("暂无项目，点击右上角「新建项目」创建。", "No projects yet."))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                        } else {
                            VStack(spacing: 3) {
                                ForEach(appState.projects) { proj in
                                    Button {
                                        selectedProjectId = proj.id
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(proj.name)
                                                    .font(.system(size: 12.5, weight: .semibold))
                                                    .foregroundStyle(proj.archived ? .secondary : .primary)
                                                if proj.archived {
                                                    PiTaskStatusBadge(L10n.t("已归档", "Archived"), tone: .neutral)
                                                }
                                            }
                                            Text(L10n.t("\(proj.slug) · \(proj.repositories.count) 个代码库", "\(proj.slug) · \(proj.repositories.count) repos"))
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                        .pitaskSidebarRow(isSelected: selectedProjectId == proj.id, accent: PiTaskModuleAccent.project.color)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(10)
                }
            } detail: {
                if let pid = selectedProjectId, let proj = appState.projects.first(where: { $0.id == pid }) {
                    ProjectDetailEditorView(project: proj, appState: appState)
                        .id(proj.id)
                } else {
                    PiTaskEmptyState(
                        icon: "folder.badge.plus",
                        title: L10n.t("选择或新建项目", "Select or Create a Project"),
                        subtitle: L10n.t("每个项目可挂载 0..N 个磁盘代码库，也可作为无代码库逻辑项目使用。", "Each project can bind 0..N local repositories."),
                        accent: PiTaskModuleAccent.project.color
                    )
                }
            }
        }
        .background(PiTaskTheme.canvasBackground)
        .onAppear {
            if selectedProjectId == nil {
                selectedProjectId = appState.projects.first?.id
            }
        }
        .sheet(isPresented: $showCreateSheet) {
            CreateProjectSheet(appState: appState, isPresented: $showCreateSheet) { createdId in
                selectedProjectId = createdId
            }
        }
    }
}

private struct ProjectDetailEditorView: View {
    let project: ProjectDefinition
    @Bindable var appState: PiTaskAppState

    @State private var name: String
    @State private var description: String
    @State private var aliases: String
    private struct ToolLink: Identifiable {
        let id = UUID()
        var tool: String = ""
        var projectID: String = ""
    }
    @State private var links: [ToolLink]
    @State private var showLinks = false
    @State private var saveError: String?
    @State private var newActionName = ""
    @State private var newActionKind: ExternalActionDefinition.Kind = .url
    @State private var newActionTemplate = ""

    init(project: ProjectDefinition, appState: PiTaskAppState) {
        self.project = project
        self.appState = appState
        self._name = State(initialValue: project.name)
        self._description = State(initialValue: project.description)
        self._aliases = State(initialValue: (project.aliases ?? []).joined(separator: ", "))
        self._links = State(initialValue: (project.externalRefs ?? [:]).sorted { $0.key < $1.key }.map {
            ToolLink(tool: $0.key, projectID: $0.value)
        })
    }

    private var toolLinksSection: some View {
        DisclosureGroup(isExpanded: $showLinks) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.catalog("Only using local repositories? Skip this. If you use a deployment tool, its AI skill can use the project ID to find the right deployment history."))
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.catalog("This does not grant access. Never enter passwords or tokens."))
                    .foregroundStyle(.secondary)
                if !links.isEmpty {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                        GridRow {
                            Text(L10n.catalog("Tool name"))
                            Text(L10n.catalog("Project ID in that tool"))
                        }.foregroundStyle(.secondary)
                        ForEach($links) { $link in
                            GridRow {
                                PiTaskTextField("deploy", text: $link.tool).frame(maxWidth: 150)
                                PiTaskTextField("web-123", text: $link.projectID)
                                Button { [id = link.id] in links.removeAll { $0.id == id } } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.borderless)
                                .help(L10n.catalog("Remove link"))
                            }
                        }
                    }
                }
                Button { links.append(ToolLink()) } label: {
                    Label(L10n.catalog("Add tool"), systemImage: "plus")
                }.buttonStyle(PiTaskGhostButtonStyle())
            }.padding(.top, 6)
        } label: {
            HStack {
                Text(L10n.catalog("Link other tools (optional)"))
                if !links.isEmpty {
                    Text(links.map(\.tool).filter { !$0.isEmpty }.joined(separator: ", "))
                        .foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }.font(.callout)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(project.name).font(.title2.bold())
                        Text("slug: \(project.slug) · id: \(project.id)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        _ = try? appState.env.projects.update(project.slug, archived: true)
                        appState.reloadAll()
                    } label: {
                        Text(L10n.t("归档项目", "Archive"))
                            .foregroundStyle(PiTaskTheme.errorColor)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }

                VStack(alignment: .leading, spacing: 10) {
                    PiTaskSectionLabel(L10n.t("基本信息", "General"))
                    PiTaskFormField(L10n.t("项目名称", "Project Name")) {
                        PiTaskTextField(L10n.t("项目名称", "Project Name"), text: $name)
                    }
                    PiTaskFormField(L10n.t("项目说明", "Description")) {
                        PiTaskTextArea(
                            L10n.t("记录项目背景、核心架构、线上地址或协作约定…", "Project overview, architecture notes, or conventions…"),
                            text: $description,
                            minHeight: 96
                        )
                    }
                    PiTaskFormField(L10n.t("项目别名（逗号分隔）", "Project aliases (comma-separated)")) {
                        PiTaskTextField(L10n.t("项目别名", "Project aliases"), text: $aliases)
                    }
                    toolLinksSection
                    if let saveError { Text(saveError).foregroundStyle(PiTaskTheme.errorColor) }
                    HStack {
                        Spacer()
                        Button(L10n.t("保存", "Save")) {
                            do {
                                let refs: [String: String]
                                do {
                                    refs = try ProjectStore.parseExternalRefs(links.map { "\($0.tool)=\($0.projectID)" })
                                } catch {
                                    showLinks = true
                                    saveError = L10n.catalog("Enter a unique tool name and a project ID for each row, or remove unused rows. Use letters, digits, dots, hyphens or underscores.")
                                    return
                                }
                                try appState.env.projects.update(
                                    project.slug, name: name, description: description,
                                    aliases: aliases.components(separatedBy: CharacterSet(charactersIn: ",，")),
                                    externalRefs: refs == (project.externalRefs ?? [:]) ? nil : refs
                                )
                                saveError = nil
                                appState.reloadAll()
                            } catch {
                                saveError = error.localizedDescription
                            }
                        }
                        .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.project.color))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .pitaskCard(padding: 14)

                VStack(alignment: .leading, spacing: 10) {
                    PiTaskSectionLabel(L10n.t("绑定代码库（0..N，不强制 Git）", "Bound Repositories (0..N, Git Optional)"))
                    if project.repositories.isEmpty {
                        Text(L10n.t("尚未绑定任何本地代码库或目录。", "No repositories bound yet."))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(project.repositories) { repo in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(repo.name) (\(repo.slug))")
                                        .font(.system(size: 13, weight: .medium))
                                    Text(repo.path)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    _ = try? appState.env.projects.removeRepository(from: project.slug, repoIdentifier: repo.slug)
                                    appState.reloadAll()
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(PiTaskGhostButtonStyle())
                            }
                            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
                        }
                    }

                    Button {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url {
                            let rawSlug = url.lastPathComponent
                                .lowercased()
                                .replacingOccurrences(of: " ", with: "-")
                                .filter { "abcdefghijklmnopqrstuvwxyz0123456789-_".contains($0) }
                            let slug = rawSlug.isEmpty ? "repo-\(project.repositories.count + 1)" : rawSlug
                            _ = try? appState.env.projects.addRepository(
                                to: project.slug,
                                slug: slug,
                                name: url.lastPathComponent,
                                path: url.path
                            )
                            appState.reloadAll()
                        }
                    } label: {
                        Label(L10n.t("添加本地目录 / 代码库…", "Add Local Directory / Repo…"), systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .pitaskCard(padding: 14)

                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        PiTaskSectionLabel(L10n.t("外部快捷入口（URL / 命令）", "External Shortcuts (URL / Command)"))
                        Text(L10n.t("为该项目绑定常用外部链接（如 GitHub、飞书文档、监控面板）或本地脚本，支持 {{project_slug}} 占位符。", "Bind quick external links (GitHub, docs, dashboards) or local commands using {{project_slug}}."))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(project.externalActions) { act in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(act.name) [\(act.kind.rawValue)]")
                                    .font(.system(size: 12, weight: .semibold))
                                Text(act.targetTemplate)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                var updated = project.externalActions
                                updated.removeAll { $0.id == act.id }
                                _ = try? appState.env.projects.update(project.slug, externalActions: updated)
                                appState.reloadAll()
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(PiTaskGhostButtonStyle())
                        }
                    }

                    HStack(spacing: 8) {
                        PiTaskTextField(L10n.t("名称", "Label"), text: $newActionName)
                            .frame(width: 110)
                        PiTaskSelect(
                            selection: $newActionKind,
                            options: [
                                PiTaskSelectOption(ExternalActionDefinition.Kind.url, title: "URL"),
                                PiTaskSelectOption(ExternalActionDefinition.Kind.command, title: "Command"),
                            ],
                            compact: true
                        )
                        .frame(width: 104)
                        PiTaskTextField("Template e.g. app://open?proj={{project_slug}}", text: $newActionTemplate, monospaced: true)
                        Button(L10n.t("添加", "Add")) {
                            guard !newActionName.isEmpty, !newActionTemplate.isEmpty else { return }
                            var updated = project.externalActions
                            updated.append(ExternalActionDefinition(name: newActionName, kind: newActionKind, targetTemplate: newActionTemplate))
                            _ = try? appState.env.projects.update(project.slug, externalActions: updated)
                            newActionName = ""
                            newActionTemplate = ""
                            appState.reloadAll()
                        }
                        .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.project.color))
                        .disabled(newActionName.isEmpty || newActionTemplate.isEmpty)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .pitaskCard(padding: 14)
            }
            .padding(20)
        }
    }
}

private struct CreateProjectSheet: View {
    @Bindable var appState: PiTaskAppState
    @Binding var isPresented: Bool
    let onCreated: (String) -> Void

    @State private var slug = ""
    @State private var name = ""
    @State private var description = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                PiTaskModuleIconBadge(.project, size: 26)
                Text(L10n.t("新建项目", "New Project"))
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }

            PiTaskFormField(L10n.t("标识 Slug", "Slug"), hint: L10n.t("小写英文，如 payments", "lowercase, e.g. payments")) {
                PiTaskTextField("payments", text: $slug, monospaced: true)
            }

            PiTaskFormField(L10n.t("显示名称", "Display Name")) {
                PiTaskTextField(L10n.t("例如：支付中心", "e.g. Payments"), text: $name)
            }

            PiTaskFormField(L10n.t("项目简介（可选）", "Description (optional)")) {
                PiTaskTextArea(L10n.t("简述项目职责、技术栈或边界…", "Brief description, stack, or scope…"), text: $description, minHeight: 88)
            }

            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { isPresented = false }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("创建", "Create")) {
                    if let created = try? appState.env.projects.create(
                        slug: slug,
                        name: name.isEmpty ? slug : name,
                        description: description
                    ) {
                        appState.reloadAll()
                        onCreated(created.id)
                        isPresented = false
                    }
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.project.color))
                .disabled(slug.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(PiTaskTheme.cardBackground)
    }
}

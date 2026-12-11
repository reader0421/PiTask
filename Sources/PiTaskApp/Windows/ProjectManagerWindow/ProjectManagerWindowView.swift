import AppKit
import PiTaskCore
import SwiftUI

struct ProjectManagerWindowView: View {
    @Bindable var appState: PiTaskAppState
    @State private var selectedProjectId: String?
    @State private var showCreateSheet = false
    @State private var config = PiTaskConfig()

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedProjectId) {
                Section("Projects") {
                    ForEach(appState.projects) { proj in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(proj.name).font(.subheadline.weight(.medium))
                            Text("\(proj.slug) · \(proj.repositories.count) repos")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        .tag(proj.id)
                    }
                }

                Section("Global Preferences") {
                    Picker("Subtask Dispatch", selection: $config.subtaskDispatchMode) {
                        Text("Confirm (Recommended)").tag(SubtaskDispatchMode.confirm)
                        Text("Auto Start").tag(SubtaskDispatchMode.auto)
                    }
                    .onChange(of: config.subtaskDispatchMode) { _, _ in
                        try? config.save(to: appState.env.paths)
                    }

                    Picker("Default Wake", selection: $config.defaultWakePolicy) {
                        Text("Manual").tag(WakePolicy.manual)
                        Text("On Attention").tag(WakePolicy.onAttention)
                        Text("Always").tag(WakePolicy.always)
                    }
                    .onChange(of: config.defaultWakePolicy) { _, _ in
                        try? config.save(to: appState.env.paths)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 230, ideal: 260)
        } detail: {
            if let pid = selectedProjectId, let proj = appState.projects.first(where: { $0.id == pid }) {
                ProjectDetailEditorView(project: proj, appState: appState)
                    .id(proj.id)
            } else {
                ContentUnavailableView("Select or Create a Project", systemImage: "folder.badge.plus")
            }
        }
        .onAppear {
            config = (try? PiTaskConfig.load(from: appState.env.paths)) ?? PiTaskConfig()
            if selectedProjectId == nil {
                selectedProjectId = appState.projects.first?.id
            }
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    showCreateSheet = true
                } label: {
                    Label("New Project", systemImage: "plus")
                }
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
    @State private var newActionName = ""
    @State private var newActionKind: ExternalActionDefinition.Kind = .url
    @State private var newActionTemplate = ""

    init(project: ProjectDefinition, appState: PiTaskAppState) {
        self.project = project
        self.appState = appState
        self._name = State(initialValue: project.name)
        self._description = State(initialValue: project.description)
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
                        Text("Archive")
                    }
                    .buttonStyle(.bordered)
                }

                GroupBox("General") {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Project Name", text: $name).textFieldStyle(.roundedBorder)
                        TextField("Description", text: $description).textFieldStyle(.roundedBorder)
                        HStack {
                            Spacer()
                            Button("Save") {
                                _ = try? appState.env.projects.update(project.slug, name: name, description: description)
                                appState.reloadAll()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }

                GroupBox("Bound Repositories (0..N, Git Optional)") {
                    VStack(alignment: .leading, spacing: 8) {
                        if project.repositories.isEmpty {
                            Text("No repositories bound yet.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(project.repositories) { repo in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(repo.name) (\(repo.slug))").font(.subheadline.weight(.medium))
                                        Text(repo.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        _ = try? appState.env.projects.removeRepository(from: project.slug, repoIdentifier: repo.slug)
                                        appState.reloadAll()
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                }
                                Divider()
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
                            Label("Add Local Directory / Repo…", systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("External Actions (Plugin-Free Interop)") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(project.externalActions) { act in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(act.name) [\(act.kind.rawValue)]").font(.caption.weight(.semibold))
                                    Text(act.targetTemplate).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    var updated = project.externalActions
                                    updated.removeAll { $0.id == act.id }
                                    _ = try? appState.env.projects.update(project.slug, externalActions: updated)
                                    appState.reloadAll()
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }

                        HStack {
                            TextField("Label", text: $newActionName).textFieldStyle(.roundedBorder).frame(width: 110)
                            Picker("Kind", selection: $newActionKind) {
                                Text("URL").tag(ExternalActionDefinition.Kind.url)
                                Text("Command").tag(ExternalActionDefinition.Kind.command)
                            }
                            .labelsHidden()
                            .frame(width: 90)
                            TextField("Template e.g. app://open?proj={{project_slug}}", text: $newActionTemplate)
                                .textFieldStyle(.roundedBorder)
                            Button("Add") {
                                guard !newActionName.isEmpty, !newActionTemplate.isEmpty else { return }
                                var updated = project.externalActions
                                updated.append(ExternalActionDefinition(name: newActionName, kind: newActionKind, targetTemplate: newActionTemplate))
                                _ = try? appState.env.projects.update(project.slug, externalActions: updated)
                                newActionName = ""
                                newActionTemplate = ""
                                appState.reloadAll()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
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
        VStack(alignment: .leading, spacing: 12) {
            Text("New Project").font(.headline)
            TextField("Slug (lowercase, e.g. payments)", text: $slug).textFieldStyle(.roundedBorder)
            TextField("Display Name", text: $name).textFieldStyle(.roundedBorder)
            TextField("Description (optional)", text: $description).textFieldStyle(.roundedBorder)

            HStack {
                Button("Cancel") { isPresented = false }
                Spacer()
                Button("Create") {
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
                .buttonStyle(.borderedProminent)
                .disabled(slug.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

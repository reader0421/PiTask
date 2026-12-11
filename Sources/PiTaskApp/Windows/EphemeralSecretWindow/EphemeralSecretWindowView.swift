import AppKit
import PiTaskCore
import SwiftUI

struct EphemeralSecretWindowView: View {
    @Bindable var appState: PiTaskAppState
    @State private var selectedSlotId: String?
    @State private var showNewSlotSheet = false

    var body: some View {
        NavigationSplitView {
            List(appState.allSecretSlots, selection: $selectedSlotId) { slot in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(slot.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        Text(slot.status.rawValue)
                            .font(.caption2.bold())
                            .foregroundStyle(slot.status == .ready ? .green : .orange)
                    }
                    HStack(spacing: 6) {
                        Text(slot.id).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        Text(slot.scope.rawValue)
                            .font(.caption2)
                            .padding(.horizontal, 4)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                        Spacer()
                        Text("\(slot.remainingSeconds() / 60)m")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .tag(slot.id)
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .overlay {
                if appState.allSecretSlots.isEmpty {
                    ContentUnavailableView(
                        "No Active Secret Slots",
                        systemImage: "lock.shield",
                        description: Text("Slots are stored locally with 0600 permissions and auto-purged on TTL expiry.")
                    )
                }
            }
        } detail: {
            if let id = selectedSlotId, let slot = appState.allSecretSlots.first(where: { $0.id == id }) {
                SecretSlotEditorView(slot: slot, appState: appState)
                    .id(slot.id)
            } else {
                ContentUnavailableView("Select a Secret Slot", systemImage: "key.fill")
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    showNewSlotSheet = true
                } label: {
                    Label("New Slot", systemImage: "plus")
                }

                Button(role: .destructive) {
                    appState.burnAllSecretSlots()
                    selectedSlotId = nil
                } label: {
                    Label("Burn All", systemImage: "flame.fill")
                }
                .disabled(appState.allSecretSlots.isEmpty)
            }
        }
        .sheet(isPresented: $showNewSlotSheet) {
            CreateSecretSlotSheet(appState: appState, isPresented: $showNewSlotSheet) { createdId in
                selectedSlotId = createdId
            }
        }
    }
}

private struct SecretSlotEditorView: View {
    let slot: EphemeralConfigSlot
    @Bindable var appState: PiTaskAppState

    @State private var values: [String: String]
    @State private var fileContent: String
    @State private var extraKey = ""
    @State private var extraVal = ""

    init(slot: EphemeralConfigSlot, appState: PiTaskAppState) {
        self.slot = slot
        self.appState = appState
        self._values = State(initialValue: slot.resolvedEnvMap)
        self._fileContent = State(initialValue: slot.fileContent)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(slot.title).font(.title3.bold())
                        Text("ID: \(slot.id) · Scope: \(slot.scope.rawValue) · Expires: \(slot.expiresAt)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("+4h") {
                        appState.extendSecretSlot(id: slot.id, addSeconds: 4 * 3600)
                    }
                    .buttonStyle(.bordered)

                    Button(role: .destructive) {
                        appState.deleteSecretSlot(id: slot.id)
                    } label: {
                        Label("Burn", systemImage: "flame.fill")
                    }
                    .buttonStyle(.bordered)
                }

                Divider()

                if slot.kind == .env {
                    HStack {
                        Text("Environment Variables").font(.headline)
                        Spacer()
                        Button {
                            if let clip = NSPasteboard.general.string(forType: .string) {
                                let parsed = EphemeralConfigStore.parseDotEnv(clip)
                                for (k, v) in parsed { values[k] = v }
                            }
                        } label: {
                            Label("Paste .env from Clipboard", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.bordered)
                    }

                    let allKeys = Array(Set(slot.fields.map(\.key) + Array(values.keys))).sorted()
                    ForEach(allKeys, id: \.self) { key in
                        let fieldDef = slot.fields.first { $0.key == key }
                        let isSensitive = fieldDef?.sensitive ?? true
                        VStack(alignment: .leading, spacing: 3) {
                            Text(key).font(.caption.monospaced().weight(.semibold))
                            let binding = Binding<String>(
                                get: { values[key] ?? "" },
                                set: { values[key] = $0 }
                            )
                            if isSensitive {
                                SecureField("Secret value…", text: binding)
                                    .textFieldStyle(.roundedBorder)
                            } else {
                                TextField("Plain value…", text: binding)
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                    }

                    HStack {
                        TextField("NEW_KEY", text: $extraKey).textFieldStyle(.roundedBorder).frame(width: 160)
                        SecureField("Value", text: $extraVal).textFieldStyle(.roundedBorder)
                        Button("Add") {
                            let k = extraKey.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !k.isEmpty {
                                values[k] = extraVal
                                extraKey = ""
                                extraVal = ""
                            }
                        }
                    }
                } else {
                    Text("Ephemeral File Content (.\(slot.fileExtension))").font(.headline)
                    TextEditor(text: $fileContent)
                        .font(.body.monospaced())
                        .frame(minHeight: 200)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
                }

                HStack {
                    Spacer()
                    Button("Save (0600 Local)") {
                        appState.saveSecretSlot(
                            id: slot.id,
                            values: slot.kind == .env ? values : nil,
                            fileContent: slot.kind == .file ? fileContent : nil,
                            ttlSeconds: nil
                        )
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
        }
    }
}

private struct CreateSecretSlotSheet: View {
    @Bindable var appState: PiTaskAppState
    @Binding var isPresented: Bool
    let onCreated: (String) -> Void

    @State private var id = ""
    @State private var title = ""
    @State private var scope: EphemeralConfigScope = .global
    @State private var kind: EphemeralConfigKind = .env
    @State private var keysText = "API_KEY"
    @State private var ttlHours = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Ephemeral Secret Slot").font(.headline)

            TextField("Slot ID (optional, auto-generated)", text: $id).textFieldStyle(.roundedBorder)
            TextField("Title", text: $title).textFieldStyle(.roundedBorder)

            Picker("Scope", selection: $scope) {
                Text("Global").tag(EphemeralConfigScope.global)
                Text("Project").tag(EphemeralConfigScope.project)
                Text("Task").tag(EphemeralConfigScope.task)
            }
            .pickerStyle(.segmented)

            Picker("Kind", selection: $kind) {
                Text("Env Vars").tag(EphemeralConfigKind.env)
                Text("Temp File").tag(EphemeralConfigKind.file)
            }
            .pickerStyle(.segmented)

            if kind == .env {
                TextField("Comma-separated keys (e.g. STRIPE_KEY,DB_URL)", text: $keysText)
                    .textFieldStyle(.roundedBorder)
            }

            Picker("TTL", selection: $ttlHours) {
                Text("1h").tag(1)
                Text("4h").tag(4)
                Text("24h").tag(24)
                Text("7d").tag(168)
            }

            HStack {
                Button("Cancel") { isPresented = false }
                Spacer()
                Button("Create") {
                    let fields = keysText
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .map { EphemeralConfigField(key: $0, sensitive: true, required: true) }
                    if let slot = try? appState.env.secrets.requestSlot(
                        id: id.isEmpty ? nil : id,
                        title: title.isEmpty ? nil : title,
                        kind: kind,
                        scope: scope,
                        taskId: scope == .task ? appState.selectedTaskId : nil,
                        projectId: scope == .project ? appState.activeBrief?.task.projectId : nil,
                        fields: kind == .env ? fields : [],
                        ttlSeconds: ttlHours * 3600
                    ) {
                        appState.reloadAll()
                        onCreated(slot.id)
                        isPresented = false
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

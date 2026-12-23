import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct EphemeralSecretWindowView: View {
    @Bindable var appState: PiTaskAppState
    @State private var selectedSlotId: String?
    @State private var showNewSlotSheet = false

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: L10n.t("临时环境变量", "Ephemeral Secrets"),
                subtitle: L10n.t("本机 0600 零泄露注入槽 · 到期或任务完结自动焚毁", "0600 Local Zero-Leak Slots · Auto-Purged on TTL / Task Done"),
                module: .secret
            ) {
                HStack(spacing: 6) {
                    Button {
                        showNewSlotSheet = true
                    } label: {
                        Label(L10n.t("新建槽位", "New Slot"), systemImage: "plus")
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.secret.color))

                    Button {
                        appState.burnAllSecretSlots()
                        selectedSlotId = nil
                    } label: {
                        Label(L10n.t("全部焚毁", "Burn All"), systemImage: "flame.fill")
                            .foregroundStyle(PiTaskTheme.errorColor)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .disabled(appState.allSecretSlots.isEmpty)
                }
            }

            PiTaskSplitLayout(sidebarWidth: 255, minSidebarWidth: 210, maxSidebarWidth: 340) {
                if appState.allSecretSlots.isEmpty {
                    PiTaskEmptyState(
                        icon: "lock.shield",
                        title: L10n.t("暂无生效的临时环境变量槽", "No Active Secret Slots"),
                        subtitle: L10n.t("所有临时槽仅保存在本机 0600 文件，到期自动清理，永不进入模型上下文。", "Slots are stored locally with 0600 permissions."),
                        accent: PiTaskModuleAccent.secret.color
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(appState.allSecretSlots) { slot in
                                Button {
                                    selectedSlotId = slot.id
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(slot.title)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Spacer()
                                            PiTaskStatusBadge(slot.status.rawValue, tone: slot.status == .ready ? .ok : .warn)
                                        }
                                        HStack(spacing: 6) {
                                            Text(slot.id).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                                            Text(slot.scope.rawValue).font(.system(size: 10)).foregroundStyle(.secondary)
                                            Spacer()
                                            Text("\(slot.remainingSeconds() / 60)m")
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .pitaskSidebarRow(isSelected: selectedSlotId == slot.id, accent: PiTaskModuleAccent.secret.color)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                    }
                }
            } detail: {
                if let id = selectedSlotId, let slot = appState.allSecretSlots.first(where: { $0.id == id }) {
                    SecretSlotEditorView(slot: slot, appState: appState)
                        .id(slot.id)
                } else {
                    PiTaskEmptyState(
                        icon: "key.fill",
                        title: L10n.t("请选择临时环境变量槽", "Select a Secret Slot"),
                        subtitle: L10n.t("支持一键粘贴 .env、掩码编辑、续期与一键焚毁。", "Supports one-click .env paste, masked editing, TTL extend, and burn."),
                        accent: PiTaskModuleAccent.secret.color
                    )
                }
            }
        }
        .background(PiTaskTheme.canvasBackground)
        .onAppear {
            if selectedSlotId == nil {
                selectedSlotId = appState.allSecretSlots.first?.id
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
    @State private var importFeedback: String?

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
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button(role: .destructive) {
                        appState.deleteSecretSlot(id: slot.id)
                    } label: {
                        Label(L10n.t("立即焚毁", "Burn"), systemImage: "flame.fill")
                            .foregroundStyle(PiTaskTheme.errorColor)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }

                Divider()

                if slot.kind == .env {
                    HStack {
                        Text(L10n.t("环境变量键值", "Environment Variables")).font(.headline)
                        if let importFeedback {
                            PiTaskStatusBadge(importFeedback, tone: .ok)
                        }
                        Spacer()
                        Button {
                            if let clip = NSPasteboard.general.string(forType: .string) {
                                let res = EphemeralConfigStore.parseStructuredConfig(clip)
                                for (k, v) in res.values { values[k] = v }
                                importFeedback = res.values.isEmpty
                                    ? L10n.t("未识别到键值", "No keys found")
                                    : L10n.t("已导入 \(res.values.count) 项 (\(res.format.uppercased()))", "Imported \(res.values.count) (\(res.format.uppercased()))")
                            }
                        } label: {
                            Label(L10n.t("从剪贴板导入 (.env / JSON / YAML)", "Paste .env / JSON / YAML"), systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                    }

                    let allKeys = Array(Set(slot.fields.map(\.key) + Array(values.keys))).sorted()
                    ForEach(allKeys, id: \.self) { key in
                        let fieldDef = slot.fields.first { $0.key == key }
                        let isSensitive = fieldDef?.sensitive ?? true
                        PiTaskFormField(key) {
                            let binding = Binding<String>(
                                get: { values[key] ?? "" },
                                set: { values[key] = $0 }
                            )
                            if isSensitive {
                                PiTaskSecureField("Secret value…", text: binding, monospaced: true)
                            } else {
                                PiTaskTextField("Plain value…", text: binding, monospaced: true)
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        PiTaskTextField("NEW_KEY", text: $extraKey, monospaced: true)
                            .frame(width: 160)
                        PiTaskSecureField("Value", text: $extraVal, monospaced: true)
                        Button(L10n.t("添加", "Add")) {
                            let k = extraKey.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !k.isEmpty {
                                values[k] = extraVal
                                extraKey = ""
                                extraVal = ""
                            }
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                        .disabled(extraKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else {
                    HStack(spacing: 8) {
                        PiTaskSectionLabel(L10n.t("凭据文件内容 (.\(slot.fileExtension))", "Secret File Content (.\(slot.fileExtension))"))
                        PiTaskStatusBadge(slot.fileExtension.uppercased(), tone: .tinted(PiTaskModuleAccent.secret.color))
                        if let importFeedback {
                            PiTaskStatusBadge(importFeedback, tone: .info)
                        }
                        Spacer()
                        if slot.fileExtension.lowercased() == "json" {
                            Button {
                                if let data = fileContent.data(using: .utf8),
                                   let obj = try? JSONSerialization.jsonObject(with: data),
                                   let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
                                   let str = String(data: pretty, encoding: .utf8)
                                {
                                    fileContent = str
                                    importFeedback = L10n.t("JSON 校验并格式化通过", "Valid JSON formatted")
                                } else {
                                    importFeedback = L10n.t("JSON 格式无效", "Invalid JSON")
                                }
                            } label: {
                                Label(L10n.t("格式化 JSON", "Format JSON"), systemImage: "curlybraces")
                            }
                            .buttonStyle(PiTaskGhostButtonStyle())
                        }
                        Button {
                            if let clip = NSPasteboard.general.string(forType: .string) {
                                fileContent = clip
                                importFeedback = L10n.t("已从剪贴板粘贴", "Pasted")
                            }
                        } label: {
                            Label(L10n.t("粘贴剪贴板", "Paste"), systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                    }
                    TextEditor(text: $fileContent)
                        .font(.system(size: 12.5, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 220)
                        .padding(8)
                        .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(PiTaskTheme.strongBorder, lineWidth: 1))
                }

                HStack {
                    Spacer()
                    Button(L10n.t("保存至本机（0600）", "Save (0600 Local)")) {
                        appState.saveSecretSlot(
                            id: slot.id,
                            values: slot.kind == .env ? values : nil,
                            fileContent: slot.kind == .file ? fileContent : nil,
                            ttlSeconds: nil
                        )
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.secret.color))
                }
            }
            .padding(20)
        }
    }
}

private enum SecretSlotFormatPreset: String, CaseIterable, Hashable {
    case env
    case json
    case yaml
    case custom
}

private struct CreateSecretSlotSheet: View {
    @Bindable var appState: PiTaskAppState
    @Binding var isPresented: Bool
    let onCreated: (String) -> Void

    @State private var id = ""
    @State private var title = ""
    @State private var scope: EphemeralConfigScope = .global
    @State private var formatPreset: SecretSlotFormatPreset = .env
    @State private var customExt = "txt"
    @State private var keysText = "API_KEY"
    @State private var ttlHours = 24

    private var resolvedKind: EphemeralConfigKind {
        formatPreset == .env ? .env : .file
    }

    private var resolvedExtension: String {
        switch formatPreset {
        case .env: return "env"
        case .json: return "json"
        case .yaml: return "yaml"
        case .custom:
            let cleaned = customExt.trimmingCharacters(in: CharacterSet(charactersIn: ". \n\t"))
            return cleaned.isEmpty ? "txt" : cleaned
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                PiTaskModuleIconBadge(.secret, size: 26)
                Text(L10n.t("新建临时环境变量槽", "New Ephemeral Secret Slot"))
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }

            PiTaskFormField(L10n.t("槽位 ID（可选，留空自动生成）", "Slot ID (optional)")) {
                PiTaskTextField("e.g. prod-readonly-db", text: $id, monospaced: true)
            }
            PiTaskFormField(L10n.t("名称说明", "Title")) {
                PiTaskTextField(L10n.t("例如：临时只读查询凭据", "e.g. Temporary Read-Only Credentials"), text: $title)
            }

            PiTaskFormField(L10n.t("作用域", "Scope")) {
                PiTaskSegmentedBar(
                    selection: $scope,
                    items: [
                        PiTaskSegmentedItem(EphemeralConfigScope.global, title: L10n.t("全局", "Global")),
                        PiTaskSegmentedItem(EphemeralConfigScope.project, title: L10n.t("项目级", "Project")),
                        PiTaskSegmentedItem(EphemeralConfigScope.task, title: L10n.t("任务级", "Task")),
                    ],
                    compact: true
                )
            }

            PiTaskFormField(L10n.t("格式", "Format")) {
                PiTaskSegmentedBar(
                    selection: $formatPreset,
                    items: [
                        PiTaskSegmentedItem(SecretSlotFormatPreset.env, title: ".env"),
                        PiTaskSegmentedItem(SecretSlotFormatPreset.json, title: "JSON"),
                        PiTaskSegmentedItem(SecretSlotFormatPreset.yaml, title: "YAML"),
                        PiTaskSegmentedItem(SecretSlotFormatPreset.custom, title: L10n.t("其他文件", "Other")),
                    ],
                    compact: true
                )
            }

            if formatPreset == .env {
                PiTaskFormField(L10n.t("预设键名（逗号分隔，创建后也支持粘贴 .env / JSON / YAML）", "Keys (comma-separated)")) {
                    PiTaskTextField("STRIPE_KEY, DB_URL", text: $keysText, monospaced: true)
                }
            } else if formatPreset == .custom {
                PiTaskFormField(L10n.t("文件扩展名", "File Extension")) {
                    PiTaskTextField("pem / ini / toml / txt", text: $customExt, monospaced: true)
                }
            }

            PiTaskFormField(L10n.t("有效期", "TTL")) {
                PiTaskSelect(
                    selection: $ttlHours,
                    options: [
                        PiTaskSelectOption(1, title: L10n.t("1 小时", "1h")),
                        PiTaskSelectOption(4, title: L10n.t("4 小时", "4h")),
                        PiTaskSelectOption(24, title: L10n.t("24 小时", "24h")),
                        PiTaskSelectOption(168, title: L10n.t("7 天", "7d")),
                    ],
                    icon: "clock",
                    compact: true
                )
            }

            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { isPresented = false }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("创建", "Create")) {
                    let fields = keysText
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .map { EphemeralConfigField(key: $0, sensitive: true, required: true) }
                    if let slot = try? appState.env.secrets.requestSlot(
                        id: id.isEmpty ? nil : id,
                        title: title.isEmpty ? nil : title,
                        kind: resolvedKind,
                        scope: scope,
                        taskId: scope == .task ? appState.selectedTaskId : nil,
                        projectId: scope == .project ? appState.activeBrief?.task.projectId : nil,
                        fileExtension: resolvedExtension,
                        fields: resolvedKind == .env ? fields : [],
                        ttlSeconds: ttlHours * 3600
                    ) {
                        appState.reloadAll()
                        onCreated(slot.id)
                        isPresented = false
                    }
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.secret.color))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(PiTaskTheme.cardBackground)
    }
}

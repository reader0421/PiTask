import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

extension AgentRuntimeKind {
    var iconName: String {
        switch self {
        case .pi: return "bolt.fill"
        case .agyACP: return "sparkles"
        case .codexAppServer: return "terminal"
        }
    }

    func badgeTitle(compact: Bool) -> String {
        switch self {
        case .pi: return "Pi"
        case .agyACP: return compact ? "ACP" : "Antigravity"
        case .codexAppServer: return "Codex"
        }
    }

    var cliCommandLabel: String {
        switch self {
        case .pi: return "Pi (pi --mode rpc)"
        case .agyACP: return "Antigravity (agy acp)"
        case .codexAppServer: return "Codex (codex app-server)"
        }
    }
}

// MARK: - Searchable Model Picker Popover

struct PiModelPickerPopover: View {
    @Bindable var appState: PiTaskAppState
    let taskId: String
    @Binding var isPresented: Bool

    @State private var searchText = ""
    @State private var hoveredModelId: String?
    @State private var defaultID: String?
    @State private var preferenceError: String?
    private let preferences = PiDefaultModelStore()

    private func refreshDefault() {
        do {
            defaultID = try preferences.defaultID()
            preferenceError = nil
        } catch {
            preferenceError = L10n.t("无法读取 Pi 默认模型，请检查 settings.json。", "Cannot read Pi defaults. Check settings.json.")
        }
    }

    private func defaultButton(_ model: PiModelInfo) -> some View {
        let isDefault = model.id == defaultID
        let label = isDefault ? L10n.t("已是 Pi 默认模型", "Pi default model") : L10n.t("设为 Pi 新会话默认模型", "Set as default for new Pi sessions")
        return Button {
            do {
                try preferences.setDefault(model)
                defaultID = model.id
                preferenceError = nil
            } catch {
                preferenceError = L10n.t("未能保存默认模型，请检查 Pi 配置或稍后重试。", "Could not save the default. Check Pi settings or retry later.")
            }
        } label: {
            Image(systemName: isDefault ? "star.fill" : "star")
                .foregroundStyle(isDefault ? Color.orange : Color.secondary)
                .frame(width: 28, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDefault)
        .accessibilityLabel(label)
        .help(label)
    }

    private var runtime: AgentRuntimeKind {
        appState.runtimeKind(for: taskId)
    }

    private var isExternalRuntime: Bool {
        runtime != .pi
    }

    private var runtimeModels: [PiModelInfo] {
        appState.availableModels(for: taskId)
    }

    private var groupedModels: [(provider: String, models: [PiModelInfo])] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let models = runtimeModels
        let filtered = q.isEmpty ? models : models.filter {
            $0.name.lowercased().contains(q)
                || $0.modelId.lowercased().contains(q)
                || $0.provider.lowercased().contains(q)
        }
        let grouped = Dictionary(grouping: filtered, by: \.provider)
        return grouped.keys.sorted().map { provider in
            (provider, (grouped[provider] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PiTaskSearchField(L10n.t("搜索模型 / ID / 提供商...", "Search models..."), text: $searchText)
                Button {
                    refreshDefault()
                    appState.loadPiCapabilities(for: taskId, force: true)
                } label: {
                    if appState.isLoadingPiCapabilities {
                        ProgressView().controlSize(.small).frame(width: 14, height: 14)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5))
                    }
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .help(L10n.t("刷新可用模型列表", "Refresh available models"))
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if appState.isLoadingPiCapabilities && runtimeModels.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("正在从 \(runtime.displayName) 加载可用模型…", "Loading models from \(runtime.displayName)…"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 140)
            } else if groupedModels.isEmpty {
                PiTaskEmptyState(
                    icon: "cpu",
                    title: runtimeModels.isEmpty ? L10n.t("暂未获取到模型列表", "No Models Available") : L10n.t("无匹配模型", "No Matching Models"),
                    subtitle: L10n.t("点击右上角刷新按钮从 \(runtime.displayName) 读取可用模型", "Click refresh to load models from \(runtime.displayName)"),
                    accent: PiTaskModuleAccent.task.color
                )
                .frame(minHeight: 160)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(groupedModels, id: \.provider) { group in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.provider.uppercased())
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 8)
                                    .padding(.bottom, 2)

                                ForEach(group.models) { model in
                                    let isSelected = model.provider == appState.currentProvider && model.modelId == appState.currentModelId
                                    let isHovered = hoveredModelId == model.id
                                    HStack(spacing: 2) {
                                    Button {
                                        appState.selectModel(model, for: taskId)
                                        isPresented = false
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(isSelected ? PiTaskTheme.accent : .clear)
                                                .frame(width: 12)

                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(model.name)
                                                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Text(model.modelId)
                                                    .font(.system(size: 10, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }

                                            Spacer(minLength: 6)

                                            if model.reasoning {
                                                Text(L10n.t("推理", "Think"))
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1)
                                                    .background(PiTaskTheme.accent.opacity(0.16), in: Capsule())
                                                    .foregroundStyle(PiTaskTheme.accent)
                                            }

                                            if let cw = model.contextWindowLabel {
                                                Text(cw)
                                                    .font(.system(size: 10, design: .monospaced))
                                                    .foregroundStyle(.tertiary)
                                            }
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(isSelected ? PiTaskTheme.accent.opacity(0.15) : (isHovered ? PiTaskTheme.surfaceElevated : Color.clear))
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .onHover { hovering in
                                        if hovering { hoveredModelId = model.id }
                                        else if hoveredModelId == model.id { hoveredModelId = nil }
                                    }
                                    if !isExternalRuntime {
                                        defaultButton(model)
                                    }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                }
            }
            if !isExternalRuntime {
                Divider()
                VStack(alignment: .leading, spacing: 3) {
                    if let preferenceError {
                        Text(preferenceError).foregroundStyle(PiTaskTheme.errorColor)
                    } else {
                        Text(L10n.t("Pi 默认：", "Pi default: ") + (defaultID ?? L10n.t("自动选择", "Automatic")))
                            .lineLimit(1).truncationMode(.middle)
                        Text(L10n.t("点 ☆ 设为新会话默认，不切换当前任务。", "Star a model for new sessions only."))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .padding(.horizontal, 12).padding(.bottom, 9)
            }
        }
        .frame(width: 380, height: 440)
        .background(PiTaskTheme.cardBackground)
        .onAppear {
            if !isExternalRuntime { refreshDefault() }
            if runtimeModels.isEmpty {
                appState.loadPiCapabilities(for: taskId)
            }
        }
    }
}

// MARK: - Thinking Level Picker Popover

struct PiThinkingPickerPopover: View {
    @Bindable var appState: PiTaskAppState
    let taskId: String
    @Binding var isPresented: Bool

    @State private var hoveredLevel: ThinkingLevel?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L10n.t("思考强度（Thinking Level）", "Thinking Level"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)

            ForEach(ThinkingLevel.allCases, id: \.self) { level in
                let isSelected = appState.selectedThinkingLevel == level
                let isHovered = hoveredLevel == level
                Button {
                    appState.setThinkingLevel(level, for: taskId)
                    isPresented = false
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(isSelected ? PiTaskTheme.accent : .clear)
                            .frame(width: 12)
                        Text(level.rawValue)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium, design: .monospaced))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(thinkingDescription(level))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected ? PiTaskTheme.accent.opacity(0.15) : (isHovered ? PiTaskTheme.surfaceElevated : Color.clear))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering { hoveredLevel = level }
                    else if hoveredLevel == level { hoveredLevel = nil }
                }
            }
        }
        .padding(6)
        .frame(width: 230)
        .background(PiTaskTheme.cardBackground)
    }

    private func thinkingDescription(_ level: ThinkingLevel) -> String {
        switch level {
        case .off: return L10n.t("关闭推理", "Disabled")
        case .minimal: return L10n.t("极简", "Minimal")
        case .low: return L10n.t("轻量", "Light")
        case .medium: return L10n.t("均衡", "Balanced")
        case .high: return L10n.t("深度", "Deep")
        case .xhigh: return L10n.t("极致", "Maximum")
        }
    }
}

// MARK: - ACP Official Permission Mode Picker Popover

struct ACPPermissionModePickerPopover: View {
    @Bindable var appState: PiTaskAppState
    let taskId: String
    @Binding var isPresented: Bool

    @State private var hoveredMode: ACPPermissionMode?

    var body: some View {
        let runtime = appState.runtimeKind(for: taskId)
        let activeMode = appState.effectiveACPPermissionMode(for: taskId)
        let skipAll = runtime == .codexAppServer
            ? appState.config.codexAutoApprovePermissions
            : appState.config.agyAutoApprovePermissions
        VStack(alignment: .leading, spacing: 2) {
            Text(L10n.t("审批模式（\(runtime.shortName)）", "Permission Mode (\(runtime.shortName))"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)

            ForEach(ACPPermissionMode.allCases, id: \.self) { mode in
                let isSelected = activeMode == mode
                let isHovered = hoveredMode == mode
                Button {
                    appState.setACPPermissionMode(mode, for: taskId)
                    isPresented = false
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(isSelected ? PiTaskTheme.accent : .clear)
                            .frame(width: 12, height: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(L10n.t(mode.shortTitleZh, mode.shortTitleEn))
                                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(.primary)
                                Text(mode.rawValue)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                            Text(modeSubtitle(mode))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected ? PiTaskTheme.accent.opacity(0.15) : (isHovered ? PiTaskTheme.surfaceElevated : Color.clear))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering { hoveredMode = mode }
                    else if hoveredMode == mode { hoveredMode = nil }
                }
            }

            if skipAll {
                Divider()
                    .padding(.vertical, 4)
                Text(L10n.t(
                    "当前已开启全局全跳过（设置 → 高级），此处模式将在关闭全跳过后生效",
                    "Global skip-all is enabled in Settings → Advanced"
                ))
                .font(.system(size: 10.5))
                .foregroundStyle(PiTaskTheme.warnColor)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            }
        }
        .padding(6)
        .frame(width: 280)
        .background(PiTaskTheme.cardBackground)
    }

    private func modeSubtitle(_ mode: ACPPermissionMode) -> String {
        switch mode {
        case .auto:
            return L10n.t("工作区编辑与安全命令自动放行，高危操作确认", "Auto-approve workspace edits & safe commands")
        case .acceptEdits:
            return L10n.t("自动放行工作区文件编辑，命令仍需确认", "Auto-approve workspace edits; ask on commands")
        case .defaultAsk:
            return L10n.t("所有文件编辑与命令均需手动确认", "Ask before every edit and command")
        case .plan:
            return L10n.t("只读规划分析，不修改代码或执行写入", "Read-only planning without modifications")
        }
    }
}

// MARK: - Slash Commands & Skills Picker Popover

struct PiCommandsPickerPopover: View {
    @Bindable var appState: PiTaskAppState
    let taskId: String
    @Binding var isPresented: Bool
    let onInsertCommand: (String) -> Void

    @State private var searchText = ""
    @State private var hoveredId: String?

    private var filteredCommands: [PiCommandInfo] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return appState.availableCommands }
        return appState.availableCommands.filter {
            $0.name.lowercased().contains(q) || $0.description.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PiTaskSearchField(L10n.t("搜索 Pi 命令与技能...", "Search Pi commands & skills..."), text: $searchText)
                Button {
                    appState.loadPiCapabilities(for: taskId, force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if filteredCommands.isEmpty {
                PiTaskEmptyState(
                    icon: "command",
                    title: L10n.t("暂无可用命令或技能", "No Commands Found"),
                    accent: PiTaskModuleAccent.task.color
                )
                .frame(minHeight: 140)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filteredCommands) { cmd in
                            let isHovered = hoveredId == cmd.id
                            Button {
                                onInsertCommand("/\(cmd.name) ")
                                isPresented = false
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text("/\(cmd.name)")
                                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(PiTaskTheme.accent)
                                        Spacer()
                                        Text(cmd.source)
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                    }
                                    if !cmd.description.isEmpty {
                                        Text(cmd.description)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isHovered ? PiTaskTheme.surfaceElevated : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                if hovering { hoveredId = cmd.id }
                                else if hoveredId == cmd.id { hoveredId = nil }
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                }
            }
        }
        .frame(width: 340, height: 340)
        .background(PiTaskTheme.cardBackground)
        .onAppear {
            if appState.availableCommands.isEmpty {
                appState.loadPiCapabilities(for: taskId)
            }
        }
    }
}

// MARK: - Pi Session Actions Popover (Compact / Auto-Compact / Relay / Restart)

struct PiSessionActionsPopover: View {
    @Bindable var appState: PiTaskAppState
    let taskId: String
    let status: TaskStreamStatus
    @Binding var isPresented: Bool
    var onOpenPromptInspector: (() -> Void)? = nil

    @State private var hoveredKey: String?

    var body: some View {
        let currentRuntime = appState.runtimeKind(for: taskId)
        let otherRuntimes = AgentRuntimeKind.allCases.filter { $0 != currentRuntime }
        let isCompacting = appState.isCompactingByTask[taskId] ?? false
        let autoCompact = appState.autoCompactionEnabledByTask[taskId] ?? true

        VStack(alignment: .leading, spacing: 3) {
            Text(L10n.t("\(currentRuntime.displayName) 会话控制", "\(currentRuntime.displayName) Session Controls"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)

            if currentRuntime.supportsCompactionControls {
                actionRow(
                    key: "compact",
                    icon: "arrow.down.right.and.arrow.up.left",
                    title: isCompacting ? L10n.t("正在压缩上下文…", "Compacting…") : L10n.t("压缩上下文（Compact）", "Compact Context"),
                    subtitle: L10n.t("总结当前段历史消息以释放上下文窗口", "Summarize history to free context window"),
                    disabled: isCompacting || status == .running || status == .relaying
                ) {
                    appState.compactSession(for: taskId)
                    isPresented = false
                }

                actionRow(
                    key: "auto-compact",
                    icon: autoCompact ? "checkmark.circle.fill" : "circle",
                    iconColor: autoCompact ? PiTaskTheme.okColor : .secondary,
                    title: L10n.t("自动压缩上下文", "Auto-Compaction"),
                    subtitle: autoCompact ? L10n.t("已开启（上下文接近上限时自动压缩）", "Enabled") : L10n.t("已关闭", "Disabled"),
                    disabled: false
                ) {
                    appState.toggleAutoCompaction(for: taskId)
                }

                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1).padding(.vertical, 3)
            }

            if !appState.runtime.segmentStore.hasConversationActivity(taskId: taskId) {
                ForEach(otherRuntimes, id: \.rawValue) { targetRuntime in
                    actionRow(
                        key: "switch-empty-runtime-\(targetRuntime.rawValue)",
                        icon: targetRuntime.iconName,
                        iconColor: PiTaskTheme.accent,
                        title: L10n.t("切换引擎至 \(targetRuntime.displayName)", "Switch Engine to \(targetRuntime.displayName)"),
                        subtitle: L10n.t("当前对话尚无消息，原地更换启动引擎", "Switch runtime cleanly before the first message"),
                        disabled: status.isBusy || appState.switchingModelTasks.contains(taskId)
                    ) {
                        appState.switchEmptyConversationRuntime(taskId: taskId, to: targetRuntime)
                        isPresented = false
                    }
                }
            }

            if !appState.isTemporarySession(taskId) {
                let relayBusy = appState.switchingModelTasks.contains(taskId) || status.isBusy
                actionRow(
                    key: "relay",
                    icon: "bolt.horizontal.circle",
                    title: L10n.t("同引擎接力（\(currentRuntime.shortName)）", "Same-Engine Relay (\(currentRuntime.shortName))"),
                    subtitle: L10n.t("落盘任务状态并开启新段注入最新 TaskBrief", "Flush state to SQLite and start fresh segment"),
                    disabled: relayBusy
                ) {
                    appState.triggerStructuredRelay(taskId: taskId)
                    isPresented = false
                }

                ForEach(otherRuntimes, id: \.rawValue) { targetRuntime in
                    actionRow(
                        key: "relay-switch-\(targetRuntime.rawValue)",
                        icon: "arrow.triangle.swap",
                        iconColor: PiTaskTheme.accent,
                        title: L10n.t("接力并切换至 \(targetRuntime.displayName)", "Relay & Switch to \(targetRuntime.displayName)"),
                        subtitle: L10n.t("封存当前段并在新引擎开启连续分段", "Seal current segment and continue on \(targetRuntime.shortName)"),
                        disabled: relayBusy
                    ) {
                        appState.triggerStructuredRelay(taskId: taskId, targetRuntime: targetRuntime, skipFlushPrompt: false)
                        isPresented = false
                    }
                }

                actionRow(
                    key: "external-relay",
                    icon: "doc.on.clipboard",
                    title: L10n.t("总结并复制给外部 Agent", "Summarize & Copy for External Agent"),
                    subtitle: L10n.t("先总结落盘再复制交接提示词给 agy / Codex", "Flush summary then copy handoff prompt for agy / Codex"),
                    disabled: relayBusy
                ) {
                    appState.triggerExternalAgentRelay(taskId: taskId)
                    isPresented = false
                }

                actionRow(
                    key: "copy-handoff",
                    icon: "doc.on.doc",
                    title: L10n.t("仅复制当前状态提示词", "Copy Current State Prompt Only"),
                    subtitle: L10n.t("零等待直接复制当前已落盘状态的交接提示词", "Instantly copy handoff prompt from persisted state"),
                    disabled: false
                ) {
                    appState.copyExternalHandoffPrompt(taskId: taskId)
                    isPresented = false
                }

                actionRow(
                    key: "distill-repo",
                    icon: "book.pages",
                    title: L10n.t("沉淀阶段成果到代码库…", "Distill Knowledge to Repo…"),
                    subtitle: L10n.t("先盘点呈报沉淀清单，经你审核确认后再写入代码库", "Propose docs to promote into repo, write only after your review"),
                    disabled: relayBusy
                ) {
                    appState.triggerRepoDistillation(taskId: taskId)
                    isPresented = false
                }
            }

            actionRow(
                key: "refresh",
                icon: "arrow.clockwise",
                title: currentRuntime != .pi ? L10n.t("刷新可用模型列表", "Refresh Available Models") : L10n.t("刷新模型与命令列表", "Refresh Models & Commands"),
                subtitle: currentRuntime != .pi
                    ? L10n.t("重新从 \(currentRuntime.displayName) 读取最新模型与思考档位", "Reload negotiated models from \(currentRuntime.displayName)")
                    : L10n.t("重新从 Pi RPC 读取最新模型与技能", "Reload models and commands from Pi"),
                disabled: false
            ) {
                appState.loadPiCapabilities(for: taskId, force: true)
                isPresented = false
            }

            if currentRuntime == .pi, let onOpenPromptInspector {
                actionRow(
                    key: "prompt-inspector",
                    icon: "ladybug",
                    iconColor: PiTaskTheme.accent,
                    title: L10n.t("调试：查看完整提示词与请求…", "Debug: Inspect Full Prompt & Request…"),
                    subtitle: L10n.t("按需捕获下次发往模型的完整系统提示词与 Payload", "Capture next provider payload (sanitized, ephemeral)"),
                    disabled: false
                ) {
                    isPresented = false
                    onOpenPromptInspector()
                }
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1).padding(.vertical, 3)

            actionRow(
                key: "restart",
                icon: "arrow.counterclockwise",
                iconColor: PiTaskTheme.warnColor,
                title: L10n.t("重启 \(currentRuntime.shortName) 进程", "Restart \(currentRuntime.shortName) Process"),
                subtitle: L10n.t("优雅终止并重新挂载当前任务段", "Gracefully restart subprocess on active segment"),
                disabled: status == .relaying
            ) {
                appState.restartSession(for: taskId)
                isPresented = false
            }
        }
        .padding(8)
        .frame(width: 280)
        .background(PiTaskTheme.cardBackground)
    }

    private func actionRow(
        key: String,
        icon: String,
        iconColor: Color = .secondary,
        title: String,
        subtitle: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredKey == key && !disabled
        return Button(action: action) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(disabled ? Color.secondary.opacity(0.45) : iconColor)
                    .frame(width: 16, height: 16)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(disabled ? Color.secondary.opacity(0.5) : Color.primary)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? PiTaskTheme.surfaceElevated : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering in
            if hovering { hoveredKey = key }
            else if hoveredKey == key { hoveredKey = nil }
        }
    }
}

// MARK: - Token & Context Usage Detail Popover

struct PiSessionStatsPopover: View {
    private enum StatsScope: String, CaseIterable, Hashable {
        case segment
        case taskTotal
    }

    @Bindable var appState: PiTaskAppState
    let taskId: String
    let segmentIndex: Int
    let status: TaskStreamStatus
    @Binding var isPresented: Bool
    @State private var scope: StatsScope = .segment

    var body: some View {
        let stats = appState.sessionStatsByTask[taskId]
        let ctxTokens = stats?.contextTokens ?? (appState.usageByTask[taskId]?.totalTokens ?? 0)
        let ctxWindow = stats?.contextWindow ?? appState.currentContextWindow
        let ctxPct: Double = {
            if let stats, stats.contextPercent > 0 { return stats.contextPercent }
            guard ctxWindow > 0 else { return 0 }
            return Double(ctxTokens) / Double(ctxWindow) * 100.0
        }()
        let ctxColor: Color = ctxPct >= 85 ? PiTaskTheme.errorColor : (ctxPct >= 60 ? PiTaskTheme.warnColor : PiTaskTheme.accent)
        let autoCompact = appState.autoCompactionEnabledByTask[taskId] ?? true

        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ctxColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.t("上下文与 Token 消耗", "Context & Token Usage"))
                        .font(.system(size: 13, weight: .semibold))
                    Text("\(appState.currentModelLabel) · " + L10n.t("第 \(segmentIndex) 段", "Segment #\(segmentIndex)"))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    appState.refreshSessionStats(for: taskId)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .help(L10n.t("刷新统计", "Refresh Stats"))
            }

            // Context Window Bar
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.t("当前上下文窗口", "Context Window"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Self.formatCompact(ctxTokens)) / \(ctxWindow > 0 ? Self.formatCompact(ctxWindow) : "—")")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    Text(String(format: "%.1f%%", min(100, ctxPct)))
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(ctxColor)
                }
                PiTaskProgressBar(value: min(100, ctxPct), tint: ctxColor, height: 6)
                HStack {
                    Text(autoCompact ? L10n.t("自动压缩：已开启", "Auto-compaction: On") : L10n.t("自动压缩：已关闭", "Auto-compaction: Off"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    if ctxWindow > 0 {
                        let remaining = max(0, ctxWindow - ctxTokens)
                        Text(L10n.t("剩余 \(Self.formatCompact(remaining))", "\(Self.formatCompact(remaining)) left"))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(10)
            .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))

            // Since Last Structured Relay (Turns & Compactions -> Relay Readiness)
            if let stats, !appState.isTemporarySession(taskId) {
                let recommendRelay = stats.recommendsStructuredRelay
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: recommendRelay ? "exclamationmark.triangle.fill" : "bolt.horizontal.circle")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(recommendRelay ? PiTaskTheme.warnColor : PiTaskTheme.accent)
                        Text(segmentIndex > 1
                             ? L10n.t("自上次结构化交接以来（第 \(segmentIndex) 段）", "Since Last Relay (Seg #\(segmentIndex))")
                             : L10n.t("当前分段健康度（第 1 段）", "Current Segment Health (Seg #1)"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(recommendRelay ? PiTaskTheme.warnColor : .secondary)
                        Spacer()
                    }

                    HStack(spacing: 8) {
                        miniStatPill(
                            L10n.t("对话轮次", "Turns"),
                            "\(stats.userMessages)",
                            highlight: nil
                        )
                        miniStatPill(
                            L10n.t("已压缩次数", "Compactions"),
                            "\(stats.compactionCountSinceRelay)",
                            highlight: stats.compactionCountSinceRelay >= 5 ? PiTaskTheme.warnColor : nil
                        )
                        miniStatPill(
                            L10n.t("工具调用", "Tool Calls"),
                            "\(stats.toolCalls)",
                            highlight: nil
                        )
                    }

                    if recommendRelay {
                        Text(L10n.t("建议执行「结构化接力」：将结论落盘后开启干净新段，避免长上下文衰减。", "Structured Relay recommended: flush state and start a clean segment."))
                            .font(.system(size: 10.5))
                            .foregroundStyle(PiTaskTheme.warnColor)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(L10n.t("上下文状态健康，暂无需结构化交接。", "Context is healthy — no relay needed yet."))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(recommendRelay ? PiTaskTheme.warnColor.opacity(0.08) : PiTaskTheme.inputBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(recommendRelay ? PiTaskTheme.warnColor.opacity(0.35) : PiTaskTheme.subtleBorder, lineWidth: 1)
                )

                // Cumulative Token Breakdown (Current Segment vs Full Task Cumulative)
                let cumulative = stats.taskTotal
                let showTaskScope = scope == .taskTotal && cumulative != nil
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(showTaskScope
                             ? L10n.t("自任务开始累计（共 \(cumulative?.segmentCount ?? segmentIndex) 段）", "Task Cumulative (\(cumulative?.segmentCount ?? segmentIndex) Segs)")
                             : L10n.t("本段累计 Token 明细", "Segment Token Breakdown"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if cumulative != nil {
                            PiTaskSegmentedBar(
                                selection: $scope,
                                items: [
                                    PiTaskSegmentedItem(StatsScope.segment, title: L10n.t("本段", "Seg")),
                                    PiTaskSegmentedItem(StatsScope.taskTotal, title: L10n.t("全任务", "All")),
                                ],
                                compact: true
                            )
                        }
                    }

                    if let cum = cumulative, showTaskScope {
                        statRow(L10n.t("累计对话 / 工具 / 压缩", "Turns / Tools / Compactions"), value: "\(cum.userMessages) / \(cum.toolCalls) / \(cum.compactionCount)")
                        statRow(L10n.t("输入 (Input)", "Input"), value: Self.formatFull(cum.inputTokens))
                        statRow(L10n.t("输出 (Output)", "Output"), value: Self.formatFull(cum.outputTokens))
                        statRow(
                            L10n.t("缓存命中 (Cache Read)", "Cache Read"),
                            value: Self.formatFull(cum.cacheReadTokens),
                            badge: cum.cacheHitRate.map { String(format: "%.0f%%", $0) },
                            badgeTone: .ok
                        )
                        if cum.cacheWriteTokens > 0 {
                            statRow(L10n.t("缓存写入 (Cache Write)", "Cache Write"), value: Self.formatFull(cum.cacheWriteTokens))
                        }

                        Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1).padding(.vertical, 2)

                        statRow(L10n.t("任务总计 (Total)", "Task Total"), value: Self.formatFull(cum.totalTokens), bold: true)
                        if cum.cost > 0 {
                            statRow(L10n.t("累计预估费用", "Cumulative Cost"), value: String(format: "$%.4f", cum.cost), bold: true, valueColor: PiTaskTheme.okColor)
                        }
                    } else {
                        statRow(L10n.t("输入 (Input)", "Input"), value: Self.formatFull(stats.inputTokens))
                        statRow(L10n.t("输出 (Output)", "Output"), value: Self.formatFull(stats.outputTokens))
                        statRow(
                            L10n.t("缓存命中 (Cache Read)", "Cache Read"),
                            value: Self.formatFull(stats.cacheReadTokens),
                            badge: stats.cacheHitRate.map { String(format: "%.0f%%", $0) },
                            badgeTone: .ok
                        )
                        if stats.cacheWriteTokens > 0 {
                            statRow(L10n.t("缓存写入 (Cache Write)", "Cache Write"), value: Self.formatFull(stats.cacheWriteTokens))
                        }

                        Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1).padding(.vertical, 2)

                        statRow(L10n.t("本段总计 (Total)", "Total"), value: Self.formatFull(stats.totalTokens), bold: true)
                        if stats.cost > 0 {
                            statRow(L10n.t("预估费用 (Cost)", "Estimated Cost"), value: String(format: "$%.4f", stats.cost), bold: true, valueColor: PiTaskTheme.okColor)
                        }
                        if let cum = cumulative, cum.segmentCount > 1 {
                            HStack(spacing: 4) {
                                Text(L10n.t("任务累计（共 \(cum.segmentCount) 段）", "Task Total (\(cum.segmentCount) segs)"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                                Spacer()
                                Text(cum.cost > 0
                                     ? "\(Self.formatCompact(cum.totalTokens)) · \(String(format: "$%.2f", cum.cost))"
                                     : Self.formatCompact(cum.totalTokens))
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.top, 2)
                        }
                    }
                }
            }

            // Quick Actions
            HStack(spacing: 8) {
                Button {
                    appState.compactSession(for: taskId)
                    isPresented = false
                } label: {
                    Label(L10n.t("压缩上下文", "Compact"), systemImage: "arrow.down.right.and.arrow.up.left")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .disabled((appState.isCompactingByTask[taskId] ?? false) || status == .running || status == .relaying)

            if !appState.isTemporarySession(taskId) {
                    let relayBusy = appState.switchingModelTasks.contains(taskId) || (status != .idle && status != .stopped)
                    Menu {
                        Button {
                            appState.triggerStructuredRelay(taskId: taskId)
                            isPresented = false
                        } label: {
                            Label(L10n.t("PiTask 内部接力（新开分段）", "PiTask Internal Relay (New Segment)"), systemImage: "bolt.horizontal.circle")
                        }
                        .disabled(relayBusy)

                        Button {
                            appState.triggerExternalAgentRelay(taskId: taskId)
                            isPresented = false
                        } label: {
                            Label(L10n.t("总结并复制给外部 Agent", "Summarize & Copy for External Agent"), systemImage: "doc.on.clipboard")
                        }
                        .disabled(relayBusy)

                        Divider()

                        Button {
                            appState.copyExternalHandoffPrompt(taskId: taskId)
                            isPresented = false
                        } label: {
                            Label(L10n.t("仅复制当前状态提示词", "Copy Current State Prompt Only"), systemImage: "doc.on.doc")
                        }

                        Divider()

                        Button {
                            appState.triggerRepoDistillation(taskId: taskId)
                            isPresented = false
                        } label: {
                            Label(L10n.t("沉淀阶段成果到代码库（审核确认）", "Distill Knowledge to Repo (Review)"), systemImage: "book.pages")
                        }
                        .disabled(relayBusy)
                    } label: {
                        Label(L10n.t("结构化接力", "Relay"), systemImage: "bolt.horizontal.circle")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.primary.opacity(0.04))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
                            )
                    }
                    .menuStyle(.borderlessButton)
                }
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(PiTaskTheme.cardBackground)
        .onAppear {
            appState.refreshSessionStats(for: taskId)
        }
    }

    private func statRow(
        _ label: String,
        value: String,
        badge: String? = nil,
        badgeTone: PiTaskBadgeTone = .neutral,
        bold: Bool = false,
        valueColor: Color = .primary
    ) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 11.5, weight: bold ? .semibold : .regular))
                .foregroundStyle(bold ? .primary : .secondary)
            if let badge {
                PiTaskStatusBadge(badge, tone: badgeTone)
            }
            Spacer()
            Text(value)
                .font(.system(size: 11.5, weight: bold ? .bold : .medium, design: .monospaced))
                .foregroundStyle(valueColor)
        }
    }

    private func miniStatPill(_ label: String, _ value: String, highlight: Color? = nil) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(highlight ?? .primary)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(PiTaskTheme.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke((highlight ?? PiTaskTheme.subtleBorder).opacity(highlight != nil ? 0.45 : 1.0), lineWidth: 1)
        )
    }

    static func formatCompact(_ n: Int) -> String {
        if n >= 1_000_000 {
            return String(format: "%.1fM", Double(n) / 1_000_000.0).replacingOccurrences(of: ".0M", with: "M")
        }
        if n >= 1_000 {
            return String(format: "%.1fK", Double(n) / 1_000.0).replacingOccurrences(of: ".0K", with: "K")
        }
        return "\(n)"
    }

    static func formatFull(_ n: Int) -> String {
        let fmt = NumberFormatter()
        fmt.numberStyle = .decimal
        return fmt.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}

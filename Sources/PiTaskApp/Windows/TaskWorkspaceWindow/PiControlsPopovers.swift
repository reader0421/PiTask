import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

// MARK: - Searchable Model Picker Popover

struct PiModelPickerPopover: View {
    @Bindable var appState: PiTaskAppState
    let taskId: String
    @Binding var isPresented: Bool

    @State private var searchText = ""
    @State private var hoveredModelId: String?

    private var groupedModels: [(provider: String, models: [PiModelInfo])] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = q.isEmpty ? appState.availableModels : appState.availableModels.filter {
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

            if appState.isLoadingPiCapabilities && appState.availableModels.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("正在从 Pi 加载可用模型…", "Loading models from Pi…"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 140)
            } else if groupedModels.isEmpty {
                PiTaskEmptyState(
                    icon: "cpu",
                    title: appState.availableModels.isEmpty ? L10n.t("暂未获取到模型列表", "No Models Available") : L10n.t("无匹配模型", "No Matching Models"),
                    subtitle: L10n.t("点击右上角刷新按钮从 Pi 读取可用模型", "Click refresh to load models from Pi"),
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
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                }
            }
        }
        .frame(width: 350, height: 390)
        .background(PiTaskTheme.cardBackground)
        .onAppear {
            if appState.availableModels.isEmpty {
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

    @State private var hoveredKey: String?

    var body: some View {
        let isCompacting = appState.isCompactingByTask[taskId] ?? false
        let autoCompact = appState.autoCompactionEnabledByTask[taskId] ?? true

        VStack(alignment: .leading, spacing: 3) {
            Text(L10n.t("Pi 会话控制", "Pi Session Controls"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)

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

            actionRow(
                key: "relay",
                icon: "bolt.horizontal.circle",
                title: L10n.t("结构化接力（新开分段）", "Structured Relay (New Segment)"),
                subtitle: L10n.t("落盘任务状态并开启新段注入最新 TaskBrief", "Flush state to SQLite and start fresh segment"),
                disabled: status != .idle && status != .stopped
            ) {
                appState.triggerStructuredRelay(taskId: taskId)
                isPresented = false
            }

            actionRow(
                key: "refresh",
                icon: "arrow.clockwise",
                title: L10n.t("刷新模型与命令列表", "Refresh Models & Commands"),
                subtitle: L10n.t("重新从 Pi RPC 读取最新模型与技能", "Reload models and commands from Pi"),
                disabled: false
            ) {
                appState.loadPiCapabilities(for: taskId, force: true)
                isPresented = false
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1).padding(.vertical, 3)

            actionRow(
                key: "restart",
                icon: "arrow.counterclockwise",
                iconColor: PiTaskTheme.warnColor,
                title: L10n.t("重启 Pi 进程", "Restart Pi Process"),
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

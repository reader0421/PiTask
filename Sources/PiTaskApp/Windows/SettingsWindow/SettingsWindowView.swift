import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case piEngine
    case openers
    case interop
    case data

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return L10n.t("通用", "General")
        case .piEngine: return L10n.t("Pi 引擎与策略", "Pi Engine")
        case .openers: return L10n.t("外部打开方式", "Openers")
        case .interop: return L10n.t("协议与互联", "Interop & Hooks")
        case .data: return L10n.t("数据与维护", "Data & Storage")
        }
    }

    var icon: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .piEngine: return "cpu"
        case .openers: return "arrow.up.forward.app"
        case .interop: return "point.3.connected.trianglepath.dotted"
        case .data: return "externaldrive"
        }
    }
}

struct SettingsWindowView: View {
    @Bindable var appState: PiTaskAppState

    @State private var selectedSection: SettingsSection = .general
    @State private var appearance: PiTaskAppearanceMode = PiTaskAppearance.current
    @State private var language: PiTaskLanguage = L10n.preferredLanguage
    @AppStorage(TaskTreeDisplayMode.storageKey) private var sidebarDisplayModeRaw: String = TaskTreeDisplayMode.compact.rawValue
    @State private var piBinaryPath: String = "pi"
    @State private var agyBinaryPath: String = "agy"
    @State private var agyDefaultMode: ACPPermissionMode = .auto
    @State private var agyAutoApprovePermissions: Bool = false
    @State private var agyProbeStatus: String? = nil
    @State private var agyProbeOK: Bool = false
    @State private var isProbingAgy: Bool = false
    @State private var codexBinaryPath: String = "codex"
    @State private var codexDefaultMode: ACPPermissionMode = .auto
    @State private var codexAutoApprovePermissions: Bool = false
    @State private var autoApproveCommandPrefixesText: String = ""
    @State private var codexProbeStatus: String? = nil
    @State private var codexProbeOK: Bool = false
    @State private var isProbingCodex: Bool = false
    @State private var subtaskDispatchMode: SubtaskDispatchMode = .confirm
    @State private var defaultWakePolicy: WakePolicy = .onAttention
    @State private var wakeDebounceText: String = "3000"
    @State private var maxWakesText: String = "20"
    @State private var quietHoursText: String = ""
    @State private var globalBudgetText: String = "5.0"
    @State private var taskBudgetText: String = "2.0"
    @State private var autoWakeMaxTurnsText: String = "30"
    @State private var autoWakeRestrictedMode: Bool = true
    @State private var blockSecretDirectoryAccess: Bool = true
    @State private var systemNotificationsEnabled: Bool = true

    @State private var hookRules: [HookRule] = []
    @State private var showAddHookForm = false
    @State private var newHookId: String = ""
    @State private var newHookCommand: String = ""
    @State private var newHookArgsText: String = ""
    @State private var newHookEvents: Set<String> = ["pi.agent_ended", "pi.waiting_input"]

    @State private var piProbeStatus: String?
    @State private var piProbeOK: Bool = false
    @State private var isProbingPi = false
    @State private var feedbackBanner: String?
    @State private var showOpenerSheet = false

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: L10n.t("设置", "Settings"),
                subtitle: L10n.t("全局偏好 · Pi 引擎 · 打开方式 · 外部互联与数据维护", "Preferences · Pi Engine · Openers · Interop & Data"),
                module: .task
            ) {
                HStack(spacing: 8) {
                    if let feedbackBanner {
                        PiTaskStatusBadge(feedbackBanner, tone: .ok, showDot: true)
                    }
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([appState.env.paths.configFile])
                    } label: {
                        Label(L10n.t("查看 pitask.json", "Reveal pitask.json"), systemImage: "doc.text")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }
            }

            PiTaskSplitLayout(sidebarWidth: 210, minSidebarWidth: 180, maxSidebarWidth: 260) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(SettingsSection.allCases) { section in
                        Button {
                            selectedSection = section
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: section.icon)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(selectedSection == section ? PiTaskTheme.accent : .secondary)
                                    .frame(width: 18)
                                Text(section.title)
                                    .font(.system(size: 12.5, weight: selectedSection == section ? .semibold : .medium))
                                    .foregroundStyle(selectedSection == section ? .primary : .secondary)
                                Spacer()
                            }
                            .pitaskSidebarRow(isSelected: selectedSection == section, accent: PiTaskTheme.accent)
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("PiTask v0.7.0")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text(L10n.t("纯原生 Swift 6 · macOS 15+", "Native Swift 6 · macOS 15+"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .padding(8)
            } detail: {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch selectedSection {
                        case .general:
                            generalSection
                        case .piEngine:
                            piEngineSection
                        case .openers:
                            openersSection
                        case .interop:
                            interopSection
                        case .data:
                            dataSection
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: 680, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(PiTaskTheme.canvasBackground)
            }
        }
        .background(PiTaskTheme.canvasBackground)
        .frame(minWidth: 780, minHeight: 540)
        .onAppear {
            syncFromConfig()
        }
        .sheet(isPresented: $showOpenerSheet) {
            CodeOpenerSettingsSheet()
                .environment(appState)
        }
    }

    // MARK: - 1. General

    @ViewBuilder
    private var generalSection: some View {
        sectionHeader(
            title: L10n.t("通用设置", "General"),
            subtitle: L10n.t("外观主题、界面语言与核心目录路径配置", "Appearance, interface language and workspace directories")
        )

        VStack(alignment: .leading, spacing: 14) {
            PiTaskFormField(
                L10n.t("外观主题", "Appearance"),
                hint: L10n.t("支持跟随 macOS 系统深浅色自动切换，或手动指定主题（立即生效）", "Follow macOS Light/Dark mode automatically or pick manually (applies immediately)")
            ) {
                PiTaskSegmentedBar(
                    selection: $appearance,
                    items: [
                        PiTaskSegmentedItem(PiTaskAppearanceMode.system, title: L10n.t("跟随系统", "System")),
                        PiTaskSegmentedItem(PiTaskAppearanceMode.light, title: L10n.t("浅色", "Light")),
                        PiTaskSegmentedItem(PiTaskAppearanceMode.dark, title: L10n.t("深色", "Dark")),
                    ],
                    compact: true
                )
                .onChange(of: appearance) { _, newValue in
                    PiTaskAppearance.apply(newValue)
                    let label: String = {
                        switch newValue {
                        case .system: return L10n.t("已切换为跟随系统", "Following system appearance")
                        case .light: return L10n.t("已切换为浅色主题", "Switched to Light theme")
                        case .dark: return L10n.t("已切换为深色主题", "Switched to Dark theme")
                        }
                    }()
                    flashFeedback(label)
                }
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            PiTaskFormField(
                L10n.t("任务树显示模式", "Task Tree Density"),
                hint: L10n.t(
                    "精简模式仅保留状态/运行动效、标题、未读回执与待办数；详细模式额外展示里程碑、最新检查点与任务 ID（立即生效）",
                    "Compact shows status/running indicator, title, unread inbox and todos only; Detailed adds milestone, checkpoint preview and task ID (applies immediately)"
                )
            ) {
                PiTaskSegmentedBar(
                    selection: Binding(
                        get: { TaskTreeDisplayMode(rawValue: sidebarDisplayModeRaw) ?? .compact },
                        set: { newValue in
                            sidebarDisplayModeRaw = newValue.rawValue
                            flashFeedback(
                                newValue == .compact
                                    ? L10n.t("已切换为任务树精简模式", "Switched to Compact task tree")
                                    : L10n.t("已切换为任务树详细模式", "Switched to Detailed task tree")
                            )
                        }
                    ),
                    items: [
                        PiTaskSegmentedItem(TaskTreeDisplayMode.compact, title: L10n.t("精简模式", "Compact")),
                        PiTaskSegmentedItem(TaskTreeDisplayMode.detailed, title: L10n.t("详细模式", "Detailed")),
                    ],
                    compact: true
                )
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            PiTaskFormField(
                L10n.t("界面语言", "Interface Language"),
                hint: L10n.t("切换后重启 PiTask 即可全面生效", "Restart PiTask to apply across all windows")
            ) {
                PiTaskSegmentedBar(
                    selection: $language,
                    items: [
                        PiTaskSegmentedItem(PiTaskLanguage.system, title: L10n.t("跟随系统", "System")),
                        PiTaskSegmentedItem(PiTaskLanguage.zhHans, title: "简体中文"),
                        PiTaskSegmentedItem(PiTaskLanguage.en, title: "English"),
                    ],
                    compact: true
                )
                .onChange(of: language) { _, newValue in
                    L10n.preferredLanguage = newValue
                    flashFeedback(L10n.t("语言已保存（重启生效）", "Language saved"))
                }
            }
        }
        .pitaskCard(padding: 14)

        VStack(alignment: .leading, spacing: 10) {
            PiTaskSectionLabel(L10n.catalog("Temporary Session"))
            Toggle(L10n.t("全局快捷键 ⌃⌥⌘N 新建临时会话（PiTask 运行时）", "Global shortcut ⌃⌥⌘N for a new temporary session while PiTask is running"), isOn: Binding(
                get: { appState.sessionHotKeyEnabled }, set: { appState.setSessionHotKey($0) }
            ))
            Stepper(value: $appState.sessionRetentionDays, in: 0...365) {
                LabeledContent(L10n.catalog("Delete after inactive days"), value: appState.sessionRetentionDays == 0
                    ? L10n.catalog("Never") : String(appState.sessionRetentionDays))
            }
            Text(L10n.catalog("0 disables cleanup. Pinned, running and pending sessions are kept."))
                .font(.callout).foregroundStyle(.secondary)
        }
        .pitaskCard(padding: 14)

        VStack(alignment: .leading, spacing: 10) {
            PiTaskSectionLabel(L10n.t("本地提醒与系统通知", "Local Alerts & Notifications"))
            Toggle(
                L10n.t(
                    "后台任务回复、等待确认、等待填凭据或异常退出时发送 macOS 系统通知",
                    "Send macOS notifications when background tasks finish, wait for confirmation/secrets, or exit with error"
                ),
                isOn: $systemNotificationsEnabled
            )
            .font(.system(size: 12.5))
            .onChange(of: systemNotificationsEnabled) { _, newVal in
                var cfg = appState.config
                cfg.systemNotificationsEnabled = newVal
                if (try? cfg.save(to: appState.env.paths)) != nil {
                    appState.config = cfg
                    flashFeedback(newVal ? L10n.t("已开启系统通知", "Notifications enabled") : L10n.t("已关闭系统通知", "Notifications disabled"))
                }
            }
        }
        .pitaskCard(padding: 14)

        VStack(alignment: .leading, spacing: 12) {
            PiTaskSectionLabel(L10n.t("四层存储目录", "Storage Locations"))

            pathRow(
                label: L10n.t("用户数据目录（任务 / 文档 / 快照）", "User Data Directory (Tasks / Docs / Snapshots)"),
                path: appState.env.paths.dataDir.path
            )
            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
            pathRow(
                label: L10n.t("本机运行态目录（SQLite / 日志 / 临时槽）", "Local Runtime Directory (SQLite / Logs / Secrets)"),
                path: appState.env.paths.appSupportDir.path
            )
            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
            pathRow(
                label: L10n.t("全局配置文件", "Global Config File"),
                path: appState.env.paths.configFile.path
            )
        }
        .pitaskCard(padding: 14)
    }

    // MARK: - 2. Pi Engine

    @ViewBuilder
    private var piEngineSection: some View {
        sectionHeader(
            title: L10n.t("Pi 引擎与策略", "Pi Engine & Policies"),
            subtitle: L10n.t("配置底层 pi CLI 路径、子任务派发确认与收件箱自动唤醒熔断规则", "Configure pi binary path, subtask dispatch, and auto-wake circuit breaker")
        )

        VStack(alignment: .leading, spacing: 12) {
            PiTaskFormField(
                L10n.t("Pi 可执行文件路径", "Pi Executable Path"),
                hint: L10n.t("默认 `pi`（自动从登录 Shell PATH 解析）", "Defaults to `pi` via login shell PATH")
            ) {
                HStack(spacing: 8) {
                    PiTaskTextField("pi", text: $piBinaryPath, monospaced: true)
                    Button {
                        probePiBinary()
                    } label: {
                        if isProbingPi {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(L10n.t("检测", "Test"), systemImage: "stethoscope")
                        }
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .disabled(isProbingPi)
                }
            }

            if let piProbeStatus {
                HStack(spacing: 6) {
                    Image(systemName: piProbeOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(piProbeOK ? PiTaskTheme.okColor : PiTaskTheme.errorColor)
                    Text(piProbeStatus)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(piProbeOK ? .secondary : PiTaskTheme.errorColor)
                        .textSelection(.enabled)
                }
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            PiTaskFormField(
                L10n.t("Antigravity CLI (ACP) 路径", "Antigravity CLI (ACP) Path"),
                hint: L10n.t("默认 `agy`（复用 ~/.gemini/antigravity-cli 登录态，不重复造认证界面）", "Defaults to `agy` using ~/.gemini/antigravity-cli login")
            ) {
                HStack(spacing: 8) {
                    PiTaskTextField("agy", text: $agyBinaryPath, monospaced: true)
                    Button {
                        probeAgyBinary()
                    } label: {
                        if isProbingAgy {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(L10n.t("检测", "Test"), systemImage: "stethoscope")
                        }
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .disabled(isProbingAgy)
                }
            }

            if let agyProbeStatus {
                HStack(spacing: 6) {
                    Image(systemName: agyProbeOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(agyProbeOK ? PiTaskTheme.okColor : PiTaskTheme.errorColor)
                    Text(agyProbeStatus)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(agyProbeOK ? .secondary : PiTaskTheme.errorColor)
                        .textSelection(.enabled)
                }
            }

            PiTaskFormField(
                L10n.t("ACP 默认审批策略", "Default ACP Permission Mode"),
                hint: L10n.t("推荐「智能自动 (Auto)」：工作区与引用项目内编辑与安全命令自动放行，仅不可逆高危操作弹窗确认", "Recommended Auto: approves edits and safe commands inside workspace & referenced dirs")
            ) {
                PiTaskSelect(
                    selection: $agyDefaultMode,
                    options: ACPPermissionMode.allCases.map { mode in
                        PiTaskSelectOption(mode, title: L10n.t(mode.descriptionZh, mode.descriptionEn))
                    },
                    compact: true
                )
            }

            Toggle(
                L10n.t("ACP 会话完全跳过所有权限询问（--dangerously-skip-permissions，谨慎开启）", "Skip all ACP permission prompts (--dangerously-skip-permissions)"),
                isOn: $agyAutoApprovePermissions
            )
            .font(.system(size: 12.5))

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            PiTaskFormField(
                L10n.t("Codex CLI (App Server) 路径", "Codex CLI (App Server) Path"),
                hint: L10n.t("默认 `codex`（复用 ~/.codex 登录态与配置，通过 codex app-server --stdio 通信）", "Defaults to `codex` using ~/.codex auth and config via codex app-server --stdio")
            ) {
                HStack(spacing: 8) {
                    PiTaskTextField("codex", text: $codexBinaryPath, monospaced: true)
                    Button {
                        probeCodexBinary()
                    } label: {
                        if isProbingCodex {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(L10n.t("检测", "Test"), systemImage: "stethoscope")
                        }
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .disabled(isProbingCodex)
                }
            }

            if let codexProbeStatus {
                HStack(spacing: 6) {
                    Image(systemName: codexProbeOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(codexProbeOK ? PiTaskTheme.okColor : PiTaskTheme.errorColor)
                    Text(codexProbeStatus)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(codexProbeOK ? .secondary : PiTaskTheme.errorColor)
                        .textSelection(.enabled)
                }
            }

            PiTaskFormField(
                L10n.t("Codex 默认审批策略", "Default Codex Permission Mode"),
                hint: L10n.t("推荐「智能自动 (Auto)」：开启 workspace-write 沙箱并对异常提权/危险命令弹窗确认", "Recommended Auto: uses workspace-write sandbox and asks on untrusted escalations")
            ) {
                PiTaskSelect(
                    selection: $codexDefaultMode,
                    options: ACPPermissionMode.allCases.map { mode in
                        PiTaskSelectOption(mode, title: L10n.t(mode.descriptionZh, mode.descriptionEn))
                    },
                    compact: true
                )
            }

            Toggle(
                L10n.t("Codex 会话完全跳过所有权限询问（approvalPolicy=never，谨慎开启）", "Skip all Codex permission prompts (approvalPolicy=never)"),
                isOn: $codexAutoApprovePermissions
            )
            .font(.system(size: 12.5))

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            PiTaskFormField(
                L10n.t("智能自动模式 · 通用命令白名单（Codex / ACP 通用）", "Auto Mode · Command Prefix Whitelist (Codex & ACP)"),
                hint: L10n.t(
                    "每行一个命令前缀（如 `git status`、`swift test`）。自动剥离 `/bin/zsh -lc` 壳包装并拦截链式注入；在审批卡片点「永久允许此类命令」也会自动追加到此列表，保存后对运行中会话即时生效。",
                    "One command prefix per line (e.g. `git status`, `swift test`). Automatically unwraps `/bin/zsh -lc` and blocks chained injections. Clicking \"Always Allow Prefix\" on approval cards also appends here and takes effect immediately."
                )
            ) {
                TextEditor(text: $autoApproveCommandPrefixesText)
                    .font(.system(size: 12, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 84, maxHeight: 140)
                    .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
                    )
            }
        }
        .pitaskCard(padding: 14)

        VStack(alignment: .leading, spacing: 12) {
            PiTaskSectionLabel(L10n.t("任务协作与自动唤醒", "Task Collaboration & Auto-Wake"))

            PiTaskFormField(L10n.t("子任务派发策略", "Subtask Dispatch Mode")) {
                PiTaskSelect(
                    selection: $subtaskDispatchMode,
                    options: [
                        PiTaskSelectOption(SubtaskDispatchMode.confirm, title: L10n.t("人工确认（推荐）", "Confirm Before Starting")),
                        PiTaskSelectOption(SubtaskDispatchMode.auto, title: L10n.t("自动开跑", "Auto Start")),
                    ],
                    compact: true
                )
            }

            PiTaskFormField(L10n.t("默认收件箱自动唤醒策略", "Default Inbox Wake Policy")) {
                PiTaskSelect(
                    selection: $defaultWakePolicy,
                    options: [
                        PiTaskSelectOption(WakePolicy.manual, title: L10n.t("手动（仅提醒，不自动唤醒 Pi）", "Manual")),
                        PiTaskSelectOption(WakePolicy.onAttention, title: L10n.t("高优唤醒（warn / error 自动唤醒）", "On Attention (warn / error)")),
                        PiTaskSelectOption(WakePolicy.always, title: L10n.t("总是唤醒", "Always")),
                    ],
                    compact: true
                )
            }

            HStack(spacing: 12) {
                PiTaskFormField(L10n.t("唤醒防抖时间（毫秒）", "Wake Debounce (ms)")) {
                    PiTaskTextField("3000", text: $wakeDebounceText, monospaced: true)
                }
                PiTaskFormField(L10n.t("每小时最大唤醒次数（熔断）", "Max Auto-Wakes / Hour")) {
                    PiTaskTextField("20", text: $maxWakesText, monospaced: true)
                }
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            PiTaskSectionLabel(L10n.t("自动唤醒与安全防护", "Auto-Wake & Safety"))

            HStack(spacing: 12) {
                PiTaskFormField(
                    L10n.t("免打扰时段（HH:mm-HH:mm）", "Quiet Hours (HH:mm-HH:mm)"),
                    hint: L10n.t("如 00:00-08:00；留空表示关闭", "e.g. 00:00-08:00; leave blank to disable")
                ) {
                    PiTaskTextField("00:00-08:00", text: $quietHoursText, monospaced: true)
                }
                PiTaskFormField(
                    L10n.t("自动唤醒单轮步数上限", "Auto-Wake Max Turns"),
                    hint: L10n.t("0 表示不限制", "0 = unlimited")
                ) {
                    PiTaskTextField("30", text: $autoWakeMaxTurnsText, monospaced: true)
                }
            }

            HStack(spacing: 12) {
                PiTaskFormField(
                    L10n.t("全局每日唤醒预算（USD）", "Global Daily Wake Budget (USD)"),
                    hint: L10n.t("超出自动降级为手动", "Downgrades to manual when exceeded")
                ) {
                    PiTaskTextField("5.0", text: $globalBudgetText, monospaced: true)
                }
                PiTaskFormField(
                    L10n.t("单任务每日唤醒预算（USD）", "Per-Task Daily Budget (USD)"),
                    hint: L10n.t("0 表示不限制", "0 = unlimited")
                ) {
                    PiTaskTextField("2.0", text: $taskBudgetText, monospaced: true)
                }
            }

            Toggle(
                L10n.t(
                    "自动唤醒时，写入绑定仓库、执行高风险命令或自动启动子任务前需确认",
                    "Require confirmation for repo writes, risky commands and automatic subtask launches during auto-wake"
                ),
                isOn: $autoWakeRestrictedMode
            )
            .font(.system(size: 12))

            Toggle(
                L10n.t(
                    "拦截直接读取 ephemeral-configs 凭据目录或通过 bash 调用 pitask secret",
                    "Block direct access to ephemeral-configs directory or invoking pitask secret via bash"
                ),
                isOn: $blockSecretDirectoryAccess
            )
            .font(.system(size: 12))

            HStack {
                Spacer()
                Button {
                    savePiEngineConfig()
                } label: {
                    Label(L10n.t("保存引擎配置", "Save Engine Settings"), systemImage: "checkmark")
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskTheme.accent))
            }
        }
        .pitaskCard(padding: 14)
    }

    // MARK: - 3. Openers

    @ViewBuilder
    private var openersSection: some View {
        sectionHeader(
            title: L10n.t("外部打开方式（Openers）", "External Openers"),
            subtitle: L10n.t("配置在「代码」与「任务」中一键打开目录时使用的编辑器或终端", "Configure external editors and terminals for repositories and task folders")
        )

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PiTaskSectionLabel(L10n.t("已配置工具 (\(appState.config.openers.count))", "Configured Openers (\(appState.config.openers.count))"))
                Spacer()
                Button {
                    appState.redetectInstalledOpeners()
                    flashFeedback(L10n.t("已重新探测本机已安装编辑器", "Detected installed editors"))
                } label: {
                    Label(L10n.t("重新探测", "Detect Installed"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                Button {
                    showOpenerSheet = true
                } label: {
                    Label(L10n.t("编辑与新增 Opener…", "Manage Openers…"), systemImage: "slider.horizontal.3")
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.code.color))
            }

            let editorOpeners = appState.config.openers.filter { $0.mode == .gui }
            let terminalOpeners = appState.config.openers.filter { $0.mode == .terminal }

            if !editorOpeners.isEmpty {
                Text(L10n.t("编辑器 / GUI 应用（全局默认编辑器）", "Editors / GUI Apps (Default Editor)"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                ForEach(editorOpeners) { opener in
                    settingsOpenerRow(opener, isDefault: appState.config.defaultOpenerId == opener.id, defaultBadge: L10n.t("默认编辑器", "Default Editor"), buttonLabel: L10n.t("设为默认编辑器", "Set Default Editor")) {
                        appState.setGlobalDefaultEditorOpener(opener.id)
                        flashFeedback(L10n.t("默认编辑器已更新", "Default editor updated"))
                    }
                }
            }

            if !terminalOpeners.isEmpty {
                Text(L10n.t("终端工具（全局默认终端）", "Terminals (Default Terminal)"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                ForEach(terminalOpeners) { opener in
                    settingsOpenerRow(opener, isDefault: appState.config.defaultTerminalOpenerId == opener.id, defaultBadge: L10n.t("默认终端", "Default Terminal"), buttonLabel: L10n.t("设为默认终端", "Set Default Terminal")) {
                        appState.setGlobalDefaultTerminalOpener(opener.id)
                        flashFeedback(L10n.t("默认终端已更新", "Default terminal updated"))
                    }
                }
            }
        }
        .pitaskCard(padding: 14)
    }

    private func settingsOpenerRow(
        _ opener: OpenerDefinition,
        isDefault: Bool,
        defaultBadge: String,
        buttonLabel: String,
        onSetDefault: @escaping () -> Void
    ) -> some View {
        let cmdPreview = ([opener.command] + opener.args).joined(separator: " ")
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(opener.name)
                        .font(.system(size: 13, weight: .semibold))
                    PiTaskStatusBadge(opener.id, tone: .neutral)
                    PiTaskStatusBadge(opener.mode == .gui ? "GUI" : L10n.t("终端", "Terminal"), tone: opener.mode == .gui ? .info : .neutral)
                    if isDefault {
                        PiTaskStatusBadge(defaultBadge, tone: .ok, showDot: true)
                    }
                }
                Text(cmdPreview)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if !isDefault {
                Button(buttonLabel, action: onSetDefault)
                    .buttonStyle(PiTaskGhostButtonStyle())
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isDefault ? PiTaskTheme.okColor.opacity(0.08) : PiTaskTheme.inputBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isDefault ? PiTaskTheme.okColor.opacity(0.35) : PiTaskTheme.subtleBorder, lineWidth: 1)
        )
    }

    // MARK: - 4. Interop & Hooks

    private var remoteReplySettings: some View {
        let bridge = appState.remoteReplyBridge
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                PiTaskSectionLabel(remoteReplyText("Remote Reply Bridge"))
                Spacer()
                PiTaskStatusBadge(remoteReplyStatus(bridge.status), tone: bridge.status == .connected ? .ok : .neutral)
                Button {
                    bridge.reconnect()
                } label: {
                    Label(remoteReplyText("Reconnect"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .disabled(!bridge.enabled || bridge.status == .starting || bridge.status == .stopping)
            }
            Toggle(remoteReplyText("Enable remote replies"), isOn: Binding(
                get: { bridge.enabled }, set: { appState.setRemoteReplyEnabled($0) }
            ))
            Toggle(remoteReplyText("Allow remote confirmations"), isOn: Binding(
                get: { bridge.approvalsEnabled }, set: { appState.setRemoteApprovalsEnabled($0) }
            ))
            Text(remoteReplyText("Only enable a trusted executable. Remote confirmations apply only to pending yes/no prompts, never to text fields or secrets."))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Text(bridge.configurationURL.path)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text(verbatim: #"{"executable":"/absolute/path/to/bridge","args":[]}"#)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .pitaskCard(padding: 14)
    }

    private func remoteReplyText(_ key: String) -> String {
        L10n.catalog(key)
    }

    private func remoteReplyStatus(_ status: RemoteReplyBridgeStatus) -> String {
        switch status {
        case .disabled: remoteReplyText("Bridge off")
        case .unconfigured: remoteReplyText("No bridge configuration")
        case .starting: remoteReplyText("Connecting bridge…")
        case .connected: remoteReplyText("Bridge connected")
        case .stopping: remoteReplyText("Stopping bridge…")
        case .invalidConfiguration: remoteReplyText("Invalid bridge configuration")
        case .launchFailed: remoteReplyText("Bridge could not start")
        case .connectionFailed: remoteReplyText("Bridge connection lost or timed out")
        case let .exited(code): "\(remoteReplyText("Bridge exited")) (\(code))"
        }
    }

    @ViewBuilder
    private var interopSection: some View {
        let cliPath = ShellEnvironmentResolver.shared.resolveExecutable("pitask") ?? "~/.local/bin/pitask"
        let mcpSnippet = """
        {
          "mcpServers": {
            "pitask": {
              "command": "\(cliPath)",
              "args": ["mcp"]
            }
          }
        }
        """

        sectionHeader(
            title: L10n.t("外部协议与互联", "Interop & Hooks"),
            subtitle: L10n.t("通过 CLI、MCP Server、Event Hooks 与 pitask:// URL Scheme 与任意外部工具无插件互联", "Connect PiTask with external tools via CLI, MCP, Hooks, and URL Scheme")
        )

        remoteReplySettings

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                PiTaskSectionLabel("MCP Server (stdio JSON-RPC 2.0)")
                Spacer()
                Button {
                    appState.copyToClipboard(mcpSnippet)
                    flashFeedback(L10n.t("已复制 MCP 配置 JSON", "Copied MCP JSON"))
                } label: {
                    Label(L10n.t("复制配置", "Copy JSON"), systemImage: "doc.on.doc")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }
            Text(mcpSnippet)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
        }
        .pitaskCard(padding: 14)

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                PiTaskSectionLabel(L10n.t("事件钩子与外部通知通道（hooks.json）", "Event Hooks & External Channels (hooks.json)"))
                Spacer()
                Button {
                    reloadHookRules()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .help(L10n.t("重新加载 hooks.json", "Reload hooks.json"))

                Button {
                    showAddHookForm.toggle()
                } label: {
                    Label(L10n.t("新增 Hook", "Add Hook"), systemImage: "plus")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }

            Text(L10n.t(
                "所有外部通知通道（如飞书、Slack、Telegram 或自定义脚本）默认关闭，可在此随时开关或编辑。状态实时写回 hooks.json。",
                "External channels (e.g. Lark, Slack, Telegram, custom scripts) are opt-in and toggled here. Changes save immediately to hooks.json."
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)

            if hookRules.isEmpty {
                Text(L10n.t("尚未配置任何 Hook 规则。点击右上角「新增 Hook」或编辑 hooks.json 添加。", "No hook rules configured yet."))
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 8) {
                    ForEach(hookRules) { rule in
                        HStack(alignment: .top, spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: { rule.enabled },
                                set: { enabled in
                                    toggleHookRule(id: rule.id, enabled: enabled)
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(rule.id)
                                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                    PiTaskStatusBadge(
                                        rule.enabled ? L10n.t("已启用", "Enabled") : L10n.t("已停用", "Disabled"),
                                        tone: rule.enabled ? .ok : .neutral
                                    )
                                }
                                Toggle(L10n.t("受底栏「远程通知」开关控制", "Respect sidebar Remote Notifications switch"), isOn: Binding(
                                    get: { rule.remoteNotification == true },
                                    set: { value in
                                        var updated = hookRules
                                        guard let index = updated.firstIndex(where: { $0.id == rule.id }) else { return }
                                        updated[index].remoteNotification = value
                                        saveHookRules(updated, message: L10n.t("已保存通知规则", "Notification rule saved"))
                                    }
                                ))
                                .font(.caption)
                                .disabled(rule.enabled && rule.remoteNotification == true)
                                .help(L10n.t("普通自动化脚本不受此开关控制。解除关联前请先停用规则。", "Regular automation is independent. Disable the rule before unlinking it."))
                                if rule.enabled && rule.remoteNotification == true && !appState.remoteNotificationsEnabled {
                                    Text(L10n.t("远程通知已关闭，当前不会推送。", "Remote notifications are off. Delivery paused."))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Text(([rule.command] + rule.args).joined(separator: " "))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .textSelection(.enabled)
                                HStack(spacing: 5) {
                                    ForEach(rule.events, id: \.self) { ev in
                                        Text(ev)
                                            .font(.system(size: 10, design: .monospaced))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(PiTaskTheme.surfaceElevated, in: Capsule())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }

                            Spacer()

                            Button {
                                deleteHookRule(id: rule.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(PiTaskTheme.errorColor.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                            .help(L10n.t("删除此 Hook 规则", "Delete hook rule"))
                        }
                        .padding(10)
                        .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
                    }
                }
            }

            if showAddHookForm {
                VStack(alignment: .leading, spacing: 10) {
                    PiTaskSectionLabel(L10n.t("新建 Hook 规则（默认停用，创建后可手动开启）", "New Hook Rule (disabled by default)"))
                    HStack(spacing: 10) {
                        PiTaskFormField(L10n.t("规则 ID", "Rule ID")) {
                            PiTaskTextField("my-notify-hook", text: $newHookId, monospaced: true)
                        }
                        PiTaskFormField(L10n.t("可执行命令路径", "Command Path")) {
                            PiTaskTextField("/usr/bin/env", text: $newHookCommand, monospaced: true)
                        }
                    }
                    PiTaskFormField(L10n.t("参数（空格分隔，可选）", "Arguments (space-separated, optional)")) {
                        PiTaskTextField("node /path/to/script.mjs", text: $newHookArgsText, monospaced: true)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.t("监听事件", "Events"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        let allEvents = ["pi.agent_ended", "pi.waiting_input", "secret.requested", "pi.process_exited", "inbox.received", "pi.turn_ended"]
                        HStack(spacing: 6) {
                            ForEach(allEvents, id: \.self) { ev in
                                let selected = newHookEvents.contains(ev)
                                Button {
                                    if selected {
                                        newHookEvents.remove(ev)
                                    } else {
                                        newHookEvents.insert(ev)
                                    }
                                } label: {
                                    Text(ev)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 4)
                                        .background(selected ? PiTaskTheme.accent.opacity(0.16) : PiTaskTheme.surfaceElevated, in: Capsule())
                                        .foregroundStyle(selected ? PiTaskTheme.accent : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    HStack {
                        Spacer()
                        Button(L10n.t("取消", "Cancel")) {
                            showAddHookForm = false
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())

                        Button(L10n.t("添加规则", "Add Rule")) {
                            addHookRule()
                        }
                        .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskTheme.accent))
                        .disabled(
                            newHookId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                            newHookCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                            newHookEvents.isEmpty
                        )
                    }
                }
                .padding(12)
                .background(PiTaskTheme.surfaceElevated.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
            }

            pathRow(
                label: L10n.t("配置文件路径", "Hooks Config Path"),
                path: appState.env.paths.hooksFile.path
            )
            HStack(spacing: 8) {
                Button {
                    openOrCreateHooksFile()
                } label: {
                    Label(L10n.t("编辑 hooks.json", "Edit hooks.json"), systemImage: "square.and.pencil")
                }
                .buttonStyle(PiTaskGhostButtonStyle())

                Button {
                    try? FileManager.default.createDirectory(at: appState.env.paths.hookLogsDir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(appState.env.paths.hookLogsDir)
                } label: {
                    Label(L10n.t("打开执行日志目录", "Open Hook Logs"), systemImage: "folder")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }
        }
        .pitaskCard(padding: 14)

        VStack(alignment: .leading, spacing: 6) {
            PiTaskSectionLabel("URL Scheme")
            Text("pitask://task/<task_id>  ·  pitask://code  ·  pitask://project  ·  pitask://scheduler  ·  pitask://secret")
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 14)
    }

    // MARK: - 5. Data & Maintenance

    @ViewBuilder
    private var dataSection: some View {
        sectionHeader(
            title: L10n.t("数据与维护", "Data & Maintenance"),
            subtitle: L10n.t("确定性 JSON 快照导出、SQLite 索引重建与过期凭据清理", "Deterministic JSON snapshots, SQLite rebuild, and secret hygiene")
        )

        VStack(alignment: .leading, spacing: 12) {
            maintenanceRow(
                title: L10n.t("导出确定性 JSON 快照", "Export Deterministic Snapshots"),
                subtitle: L10n.t("将当前 SQLite 中的项目、任务、里程碑、收件箱、待办与清单导出至用户数据目录", "Export projects, tasks, milestones, inbox, todos, and lists to JSON"),
                buttonTitle: L10n.t("立即导出", "Export Now"),
                accent: PiTaskTheme.accent
            ) {
                do {
                    try appState.env.snapshots.exportAll(from: appState.env.db)
                    flashFeedback(L10n.t("快照导出成功", "Snapshots exported"))
                } catch {
                    appState.errorBanner = error.localizedDescription
                }
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            maintenanceRow(
                title: L10n.t("从 JSON 快照重建 SQLite 索引", "Rebuild SQLite from Snapshots"),
                subtitle: L10n.t("迁移机器或更换环境后，从 snapshots/ 目录完整恢复本地 SQLite 数据库", "Reconstruct local SQLite index from JSON snapshots"),
                buttonTitle: L10n.t("重建索引", "Rebuild"),
                accent: PiTaskTheme.warnColor
            ) {
                do {
                    _ = try appState.env.snapshots.rebuild(into: appState.env.db)
                    appState.reloadAll()
                    flashFeedback(L10n.t("SQLite 索引已重建", "SQLite rebuilt"))
                } catch {
                    appState.errorBanner = error.localizedDescription
                }
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            maintenanceRow(
                title: L10n.t("清理已过期临时环境变量槽", "Purge Expired Secret Slots"),
                subtitle: L10n.t("立即扫描并销毁超过 TTL 的本机 0600 临时凭据文件", "Delete expired local 0600 secret files immediately"),
                buttonTitle: L10n.t("立即清理", "Purge"),
                accent: PiTaskModuleAccent.secret.color
            ) {
                _ = appState.env.secrets.purgeExpired()
                appState.reloadAll()
                flashFeedback(L10n.t("已清理过期凭据槽", "Expired slots purged"))
            }
        }
        .pitaskCard(padding: 14)
    }

    // MARK: - Helpers

    private func sectionHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    private func pathRow(label: String, path: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                Text(path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer()
            Button {
                appState.copyToClipboard(path)
                flashFeedback(L10n.t("已复制路径", "Path copied"))
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(PiTaskGhostButtonStyle())
            .help(L10n.t("复制路径", "Copy Path"))

            Button {
                let url = URL(fileURLWithPath: path)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                    NSWorkspace.shared.open(url)
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(PiTaskGhostButtonStyle())
            .help(L10n.t("在访达中打开", "Reveal in Finder"))
        }
    }

    private func maintenanceRow(
        title: String,
        subtitle: String,
        buttonTitle: String,
        accent: Color,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(buttonTitle, action: action)
                .buttonStyle(PiTaskGhostButtonStyle())
        }
    }

    private func syncFromConfig() {
        let cfg = (try? PiTaskConfig.load(from: appState.env.paths)) ?? appState.config
        appState.config = cfg
        piBinaryPath = cfg.piBinaryPath
        agyBinaryPath = cfg.agyBinaryPath
        agyDefaultMode = cfg.agyDefaultMode
        agyAutoApprovePermissions = cfg.agyAutoApprovePermissions
        codexBinaryPath = cfg.codexBinaryPath
        codexDefaultMode = cfg.codexDefaultMode
        codexAutoApprovePermissions = cfg.codexAutoApprovePermissions
        autoApproveCommandPrefixesText = cfg.autoApproveCommandPrefixes.joined(separator: "\n")
        subtaskDispatchMode = cfg.subtaskDispatchMode
        defaultWakePolicy = cfg.defaultWakePolicy
        wakeDebounceText = "\(cfg.wakeDebounceMs)"
        maxWakesText = "\(cfg.maxAutoWakesPerHour)"
        quietHoursText = cfg.quietHours
        globalBudgetText = String(format: "%.2f", cfg.autoWakeBudgetUsdPerDay)
        taskBudgetText = String(format: "%.2f", cfg.autoWakeBudgetUsdPerTaskPerDay)
        autoWakeMaxTurnsText = "\(cfg.autoWakeMaxTurns)"
        autoWakeRestrictedMode = cfg.autoWakeRestrictedMode
        blockSecretDirectoryAccess = cfg.blockSecretDirectoryAccess
        systemNotificationsEnabled = cfg.systemNotificationsEnabled
        language = L10n.preferredLanguage
        reloadHookRules()
    }

    private func reloadHookRules() {
        let url = appState.env.paths.hooksFile
        guard FileManager.default.fileExists(atPath: url.path),
              let cfg = try? CanonicalJSON.decode(HooksConfigFile.self, from: url)
        else {
            hookRules = []
            return
        }
        hookRules = cfg.hooks
    }

    private func saveHookRules(_ rules: [HookRule], message: String) {
        do {
            try FileManager.default.createDirectory(at: appState.env.paths.hooksDir, withIntermediateDirectories: true)
            try CanonicalJSON.atomicWrite(HooksConfigFile(hooks: rules), to: appState.env.paths.hooksFile)
            hookRules = rules
            flashFeedback(message)
        } catch {
            appState.errorBanner = error.localizedDescription
        }
    }

    private func toggleHookRule(id: String, enabled: Bool) {
        var updated = hookRules
        guard let idx = updated.firstIndex(where: { $0.id == id }) else { return }
        updated[idx].enabled = enabled
        saveHookRules(
            updated,
            message: enabled
                ? L10n.t("已启用 Hook「\(id)」", "Enabled hook \"\(id)\"")
                : L10n.t("已停用 Hook「\(id)」", "Disabled hook \"\(id)\"")
        )
    }

    private func deleteHookRule(id: String) {
        let updated = hookRules.filter { $0.id != id }
        saveHookRules(updated, message: L10n.t("已删除 Hook「\(id)」", "Deleted hook \"\(id)\""))
    }

    private func addHookRule() {
        let id = newHookId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cmd = newHookCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !cmd.isEmpty, !newHookEvents.isEmpty else { return }
        let args = newHookArgsText
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        var updated = hookRules.filter { $0.id != id }
        updated.append(HookRule(
            id: id,
            events: newHookEvents.sorted(),
            command: cmd,
            args: args,
            timeoutSeconds: 15,
            enabled: false,
            remoteNotification: true
        ))
        saveHookRules(updated, message: L10n.t("已添加 Hook「\(id)」（默认停用）", "Added hook \"\(id)\" (disabled by default)"))
        newHookId = ""
        newHookCommand = ""
        newHookArgsText = ""
        showAddHookForm = false
    }

    private func savePiEngineConfig() {
        var cfg = appState.config
        let trimmedBin = piBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.piBinaryPath = trimmedBin.isEmpty ? "pi" : trimmedBin
        let trimmedAgy = agyBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.agyBinaryPath = trimmedAgy.isEmpty ? "agy" : trimmedAgy
        cfg.agyDefaultMode = agyDefaultMode
        cfg.agyAutoApprovePermissions = agyAutoApprovePermissions
        let trimmedCodex = codexBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.codexBinaryPath = trimmedCodex.isEmpty ? "codex" : trimmedCodex
        cfg.codexDefaultMode = codexDefaultMode
        cfg.codexAutoApprovePermissions = codexAutoApprovePermissions
        cfg.autoApproveCommandPrefixes = CommandWhitelistApprovalPolicy.parsePrefixesText(autoApproveCommandPrefixesText)
        autoApproveCommandPrefixesText = cfg.autoApproveCommandPrefixes.joined(separator: "\n")
        cfg.subtaskDispatchMode = subtaskDispatchMode
        cfg.defaultWakePolicy = defaultWakePolicy
        cfg.wakeDebounceMs = max(200, Int(wakeDebounceText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 3000)
        cfg.maxAutoWakesPerHour = max(1, Int(maxWakesText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 20)
        cfg.quietHours = quietHoursText.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.autoWakeBudgetUsdPerDay = max(0, Double(globalBudgetText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 5.0)
        cfg.autoWakeBudgetUsdPerTaskPerDay = max(0, Double(taskBudgetText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 2.0)
        cfg.autoWakeMaxTurns = max(0, Int(autoWakeMaxTurnsText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 30)
        cfg.autoWakeRestrictedMode = autoWakeRestrictedMode
        cfg.blockSecretDirectoryAccess = blockSecretDirectoryAccess
        do {
            try cfg.save(to: appState.env.paths)
            appState.config = cfg
            flashFeedback(L10n.t("引擎设置已保存", "Engine settings saved"))
        } catch {
            appState.errorBanner = error.localizedDescription
        }
    }

    private func probePiBinary() {
        isProbingPi = true
        let target = piBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "pi" : piBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        Task.detached {
            guard let resolved = ShellEnvironmentResolver.shared.resolveExecutable(target) else {
                await MainActor.run {
                    piProbeOK = false
                    piProbeStatus = L10n.t("未在登录 Shell PATH 中找到 `\(target)`", "Could not locate `\(target)` in login shell PATH")
                    isProbingPi = false
                }
                return
            }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: resolved)
            proc.arguments = ["--version"]
            proc.environment = ShellEnvironmentResolver.shared.childEnvironment()
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = FileHandle.nullDevice
            var version = ""
            if (try? proc.run()) != nil {
                proc.waitUntilExit()
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                version = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            let finalVersion = version
            await MainActor.run {
                piProbeOK = true
                piProbeStatus = finalVersion.isEmpty ? resolved : "\(resolved) (\(finalVersion))"
                isProbingPi = false
            }
        }
    }

    private func probeAgyBinary() {
        isProbingAgy = true
        let target = agyBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "agy" : agyBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        Task.detached {
            guard let resolved = ShellEnvironmentResolver.shared.resolveExecutable(target) else {
                await MainActor.run {
                    agyProbeOK = false
                    agyProbeStatus = L10n.t("未在登录 Shell PATH 中找到 `\(target)`", "Could not locate `\(target)` in login shell PATH")
                    isProbingAgy = false
                }
                return
            }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: resolved)
            proc.arguments = ["--version"]
            proc.environment = ShellEnvironmentResolver.shared.childEnvironment()
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = FileHandle.nullDevice
            var version = ""
            if (try? proc.run()) != nil {
                proc.waitUntilExit()
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                version = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            let finalVersion = version
            await MainActor.run {
                agyProbeOK = true
                agyProbeStatus = finalVersion.isEmpty ? resolved : "\(resolved) (\(finalVersion))"
                isProbingAgy = false
            }
        }
    }

    private func probeCodexBinary() {
        isProbingCodex = true
        let target = codexBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "codex" : codexBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        Task.detached {
            guard let resolved = ShellEnvironmentResolver.shared.resolveExecutable(target) else {
                await MainActor.run {
                    codexProbeOK = false
                    codexProbeStatus = L10n.t("未在登录 Shell PATH 中找到 `\(target)`", "Could not locate `\(target)` in login shell PATH")
                    isProbingCodex = false
                }
                return
            }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: resolved)
            proc.arguments = ["--version"]
            proc.environment = ShellEnvironmentResolver.shared.childEnvironment()
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = FileHandle.nullDevice
            var version = ""
            if (try? proc.run()) != nil {
                proc.waitUntilExit()
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                version = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            let finalVersion = version
            await MainActor.run {
                codexProbeOK = true
                codexProbeStatus = finalVersion.isEmpty ? resolved : "\(resolved) (\(finalVersion))"
                isProbingCodex = false
            }
        }
    }

    private func openOrCreateHooksFile() {
        let url = appState.env.paths.hooksFile
        if !FileManager.default.fileExists(atPath: url.path) {
            let template = "{\n  \"hooks\": []\n}\n"
            try? template.write(to: url, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(url)
    }

    private func flashFeedback(_ text: String) {
        feedbackBanner = text
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if feedbackBanner == text {
                feedbackBanner = nil
            }
        }
    }
}

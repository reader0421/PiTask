import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

private enum SubscriptionListFilter: String, CaseIterable, Identifiable {
    case active
    case all

    var id: String { rawValue }
    var label: String {
        switch self {
        case .active: return L10n.t("等待中", "Active")
        case .all: return L10n.t("全部", "All")
        }
    }
}

private func formatRemainingTTL(_ seconds: Int) -> String {
    if seconds <= 0 { return L10n.t("已到期", "Expired") }
    if seconds < 60 { return "\(seconds)s" }
    let mins = seconds / 60
    if mins < 60 { return "\(mins)m" }
    let hours = mins / 60
    let remMins = mins % 60
    if hours < 24 { return remMins > 0 ? "\(hours)h\(remMins)m" : "\(hours)h" }
    let days = hours / 24
    return "\(days)d\(hours % 24)h"
}

private func subscriptionStatusTone(_ status: SubscriptionStatus) -> PiTaskBadgeTone {
    switch status {
    case .active: return .info
    case .fulfilled: return .ok
    case .expired: return .warn
    case .cancelled: return .neutral
    }
}

private func subscriptionStatusLabel(_ status: SubscriptionStatus) -> String {
    switch status {
    case .active: return L10n.t("等待中", "Active")
    case .fulfilled: return L10n.t("已完成", "Fulfilled")
    case .expired: return L10n.t("已超时", "Expired")
    case .cancelled: return L10n.t("已取消", "Cancelled")
    }
}

// MARK: - Task Detail Subscriptions Tab

struct TaskSubscriptionsTabView: View {
    @Bindable var appState: PiTaskAppState
    let taskId: String

    @State private var filter: SubscriptionListFilter = .all
    @State private var showCreateSheet = false
    @State private var emitTarget: TaskSubscriptionRecord?
    @State private var expandedSubIDs: Set<String> = []
    @State private var copiedId: String?

    private var taskSubscriptions: [TaskSubscriptionRecord] {
        appState.allSubscriptions.filter { $0.taskId == taskId }
    }

    private var filteredSubscriptions: [TaskSubscriptionRecord] {
        switch filter {
        case .active: return taskSubscriptions.filter { $0.status == .active }
        case .all: return taskSubscriptions
        }
    }

    var body: some View {
        let activeCount = taskSubscriptions.filter { $0.status == .active }.count

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PiTaskSegmentedBar(
                    selection: $filter,
                    items: [
                        PiTaskSegmentedItem(SubscriptionListFilter.all, title: L10n.t("全部", "All"), badge: "\(taskSubscriptions.count)"),
                        PiTaskSegmentedItem(SubscriptionListFilter.active, title: L10n.t("等待中", "Active"), badge: activeCount > 0 ? "\(activeCount)" : nil),
                    ],
                    compact: true
                )
                Spacer()
                Button {
                    showCreateSheet = true
                } label: {
                    Label(L10n.t("新建订阅通道", "New Channel"), systemImage: "plus")
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
            }

            if filteredSubscriptions.isEmpty {
                PiTaskEmptyState(
                    icon: "antenna.radiowaves.left.and.right",
                    title: filter == .active
                        ? L10n.t("暂无等待中的订阅通道", "No Active Subscriptions")
                        : L10n.t("暂无订阅通道", "No Subscription Channels"),
                    subtitle: L10n.t(
                        "AI 可调用 `pitask_subscribe` 或手动新建通道，外部脚本/Webhook 通过 `pitask sub emit` 投递即可立即唤醒任务（不受被动收件箱预算限制）。",
                        "Allocate a subscription channel so external scripts or webhooks can emit completion/progress events and wake this task immediately without passive budget caps."
                    ),
                    accent: PiTaskModuleAccent.task.color
                )
                .frame(minHeight: 220)
            } else {
                ForEach(filteredSubscriptions) { sub in
                    subscriptionCard(sub, showTaskLink: false, onSelectTask: nil)
                }
            }
        }
        .sheet(isPresented: $showCreateSheet) {
            CreateSubscriptionSheet(appState: appState, taskId: taskId)
        }
        .sheet(item: $emitTarget) { sub in
            ManualEmitSubscriptionSheet(appState: appState, subscription: sub)
        }
        .onChange(of: appState.subscriptionRequest) { _, req in
            guard let req, req.task == taskId else { return }
            if let subId = req.subscriptionId {
                expandedSubIDs.insert(subId)
            }
        }
    }

    @ViewBuilder
    private func subscriptionCard(
        _ sub: TaskSubscriptionRecord,
        showTaskLink: Bool,
        onSelectTask: ((String) -> Void)?
    ) -> some View {
        let isExpanded = expandedSubIDs.contains(sub.id)
        let deliveries = isExpanded ? appState.loadSubscriptionDeliveries(subscriptionId: sub.id) : []

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(sub.status == .active ? PiTaskTheme.accent : .secondary)
                Text(sub.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                PiTaskStatusBadge(subscriptionStatusLabel(sub.status), tone: subscriptionStatusTone(sub.status), showDot: sub.status == .active)
                PiTaskStatusBadge(
                    sub.mode == .oneshot ? L10n.t("一次性", "Oneshot") : L10n.t("持续", "Persistent"),
                    tone: .neutral
                )
                Spacer(minLength: 4)
                if sub.status == .active {
                    Text(L10n.t("剩余 \(formatRemainingTTL(sub.remainingSeconds()))", "\(formatRemainingTTL(sub.remainingSeconds())) left"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Text(sub.id)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text(L10n.t("已投递 \(sub.deliveryCount)/\(sub.maxDeliveries)", "Delivered \(sub.deliveryCount)/\(sub.maxDeliveries)"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text(sub.onTimeout == .notify ? L10n.t("超时提醒", "Notify on timeout") : L10n.t("超时静默", "Silent timeout"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                if !sub.matchRef.isEmpty {
                    Text("ref: \(sub.matchRef)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }

            if !sub.resumeHint.isEmpty {
                Text(L10n.t("续接提示：\(sub.resumeHint)", "Resume: \(sub.resumeHint)"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            if !sub.lastSummary.isEmpty {
                Text(L10n.t("最近投递：\(sub.lastSummary)", "Last delivery: \(sub.lastSummary)"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
            }

            HStack(spacing: 6) {
                Text(sub.emitCommand)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .textSelection(.enabled)

                Button {
                    appState.copyToClipboard(sub.emitCommand)
                    copiedId = sub.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        if copiedId == sub.id { copiedId = nil }
                    }
                } label: {
                    Label(copiedId == sub.id ? L10n.t("已复制", "Copied") : L10n.t("复制命令", "Copy"), systemImage: copiedId == sub.id ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(PiTaskGhostButtonStyle())

                if sub.status == .active {
                    Button {
                        emitTarget = sub
                    } label: {
                        Label(L10n.t("投递", "Emit"), systemImage: "paperplane")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button {
                        appState.cancelSubscription(id: sub.id)
                    } label: {
                        Text(L10n.t("取消", "Cancel"))
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }

                if sub.deliveryCount > 0 {
                    Button {
                        if isExpanded {
                            expandedSubIDs.remove(sub.id)
                        } else {
                            expandedSubIDs.insert(sub.id)
                        }
                    } label: {
                        Label(
                            isExpanded ? L10n.t("收起记录", "Hide") : L10n.t("投递记录 (\(sub.deliveryCount))", "Deliveries (\(sub.deliveryCount))"),
                            systemImage: isExpanded ? "chevron.up" : "chevron.down"
                        )
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }

                if showTaskLink, let onSelectTask {
                    Spacer()
                    Button(L10n.t("跳转任务", "Open Task")) {
                        onSelectTask(sub.taskId)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }
            }

            if isExpanded && !deliveries.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(deliveries) { d in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("#\(d.sequence)")
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                PiTaskStatusBadge(d.level.rawValue.uppercased(), tone: d.level == .error ? .error : (d.level == .warn ? .warn : .ok))
                                Text(d.actor)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                Spacer()
                                Text(PiTaskTimeFormat.shortTimestamp(d.deliveredAt))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                            Text(d.summary)
                                .font(.system(size: 11.5))
                                .textSelection(.enabled)
                            if !d.payloadJson.isEmpty {
                                Text(d.payloadJson)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(4)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(8)
                        .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 12, highlighted: sub.status == .active, accent: PiTaskTheme.accent)
        .opacity(sub.status == .active ? 1.0 : 0.8)
    }
}

// MARK: - Global Subscriptions Summary Panel

struct GlobalSubscriptionsView: View {
    @Bindable var appState: PiTaskAppState
    let onSelectTask: (String) -> Void

    @State private var filter: SubscriptionListFilter = .active
    @State private var searchText = ""
    @State private var emitTarget: TaskSubscriptionRecord?
    @State private var copiedId: String?

    private var filtered: [TaskSubscriptionRecord] {
        let base = filter == .active
            ? appState.allSubscriptions.filter { $0.status == .active }
            : appState.allSubscriptions
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.title.lowercased().contains(q)
                || $0.id.lowercased().contains(q)
                || $0.taskId.lowercased().contains(q)
                || $0.lastSummary.lowercased().contains(q)
        }
    }

    var body: some View {
        let activeCount = appState.activeSubscriptionsCount
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                PiTaskSegmentedBar(
                    selection: $filter,
                    items: [
                        PiTaskSegmentedItem(SubscriptionListFilter.active, title: L10n.t("等待中", "Active"), badge: activeCount > 0 ? "\(activeCount)" : nil),
                        PiTaskSegmentedItem(SubscriptionListFilter.all, title: L10n.t("全部", "All"), badge: "\(appState.allSubscriptions.count)"),
                    ],
                    compact: true
                )
                PiTaskSearchField(L10n.t("搜索通道、任务 ID 或摘要...", "Search channels, task IDs, or summary..."), text: $searchText)
                    .frame(maxWidth: 280)
                Spacer()
                Button {
                    appState.reloadAll()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            if filtered.isEmpty {
                PiTaskEmptyState(
                    icon: "antenna.radiowaves.left.and.right",
                    title: filter == .active
                        ? L10n.t("当前没有等待中的订阅通道", "No Active Subscriptions")
                        : L10n.t("暂无订阅通道记录", "No Subscription Channels"),
                    subtitle: L10n.t("任务通过 `pitask_subscribe` 申请的订阅通道会实时汇总在这里，支持一键跳转任务、复制投递命令或取消等待。", "Active and historical subscription channels across all tasks appear here."),
                    accent: PiTaskTheme.accent
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(filtered) { sub in
                            let taskTitle = appState.allTasks.first(where: { $0.id == sub.taskId })?.title ?? sub.taskId
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Image(systemName: "antenna.radiowaves.left.and.right")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(sub.status == .active ? PiTaskTheme.accent : .secondary)
                                    Text(sub.title)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .lineLimit(1)
                                    PiTaskStatusBadge(subscriptionStatusLabel(sub.status), tone: subscriptionStatusTone(sub.status), showDot: sub.status == .active)
                                    PiTaskStatusBadge(sub.mode == .oneshot ? L10n.t("一次性", "Oneshot") : L10n.t("持续", "Persistent"), tone: .neutral)
                                    Spacer()
                                    Button {
                                        onSelectTask(sub.taskId)
                                    } label: {
                                        Label("\(sub.taskId) · \(taskTitle)", systemImage: "arrow.turn.down.right")
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(PiTaskModuleAccent.task.color)
                                            .lineLimit(1)
                                    }
                                    .buttonStyle(.plain)
                                }

                                HStack(spacing: 12) {
                                    Text(sub.id)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Text(L10n.t("已投递 \(sub.deliveryCount)/\(sub.maxDeliveries)", "Delivered \(sub.deliveryCount)/\(sub.maxDeliveries)"))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    if sub.status == .active {
                                        Text(L10n.t("剩余 \(formatRemainingTTL(sub.remainingSeconds()))", "\(formatRemainingTTL(sub.remainingSeconds())) left"))
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(PiTaskTheme.accent)
                                    }
                                    if !sub.resumeHint.isEmpty {
                                        Text(sub.resumeHint)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }

                                HStack(spacing: 8) {
                                    Text(sub.emitCommand)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .textSelection(.enabled)

                                    Button {
                                        appState.copyToClipboard(sub.emitCommand)
                                        copiedId = sub.id
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                                            if copiedId == sub.id { copiedId = nil }
                                        }
                                    } label: {
                                        Label(copiedId == sub.id ? L10n.t("已复制", "Copied") : L10n.t("复制命令", "Copy"), systemImage: copiedId == sub.id ? "checkmark" : "doc.on.doc")
                                    }
                                    .buttonStyle(PiTaskGhostButtonStyle())

                                    if sub.status == .active {
                                        Button {
                                            emitTarget = sub
                                        } label: {
                                            Label(L10n.t("手动投递", "Emit"), systemImage: "paperplane")
                                        }
                                        .buttonStyle(PiTaskGhostButtonStyle())

                                        Button {
                                            appState.cancelSubscription(id: sub.id)
                                        } label: {
                                            Text(L10n.t("取消", "Cancel"))
                                        }
                                        .buttonStyle(PiTaskGhostButtonStyle())
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .pitaskCard(padding: 12, highlighted: sub.status == .active, accent: PiTaskTheme.accent)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .sheet(item: $emitTarget) { sub in
            ManualEmitSubscriptionSheet(appState: appState, subscription: sub)
        }
    }
}

// MARK: - Create & Manual Emit Sheets

private struct CreateSubscriptionSheet: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.dismiss) private var dismiss
    let taskId: String

    @State private var title = ""
    @State private var mode: SubscriptionMode = .oneshot
    @State private var ttlMinutes = "120"
    @State private var onTimeout: SubscriptionTimeoutBehavior = .notify
    @State private var resumeHint = ""
    @State private var matchRef = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t("新建订阅通道", "New Subscription Channel"))
                .font(.headline)

            PiTaskFormField(L10n.t("通道标题", "Title")) {
                PiTaskTextField(L10n.t("例如：等待测试服流水线完成", "e.g. Wait for staging pipeline"), text: $title)
            }

            HStack(spacing: 12) {
                PiTaskFormField(L10n.t("订阅模式", "Mode")) {
                    PiTaskSegmentedBar(
                        selection: $mode,
                        items: [
                            PiTaskSegmentedItem(SubscriptionMode.oneshot, title: L10n.t("一次性", "Oneshot")),
                            PiTaskSegmentedItem(SubscriptionMode.persistent, title: L10n.t("持续订阅", "Persistent")),
                        ],
                        compact: true
                    )
                }
                PiTaskFormField(L10n.t("超时（分钟）", "TTL (minutes)")) {
                    PiTaskTextField("120", text: $ttlMinutes, monospaced: true)
                        .frame(width: 90)
                }
                PiTaskFormField(L10n.t("超时行为", "On Timeout")) {
                    PiTaskSegmentedBar(
                        selection: $onTimeout,
                        items: [
                            PiTaskSegmentedItem(SubscriptionTimeoutBehavior.notify, title: L10n.t("提醒唤醒", "Notify")),
                            PiTaskSegmentedItem(SubscriptionTimeoutBehavior.silent, title: L10n.t("静默过期", "Silent")),
                        ],
                        compact: true
                    )
                }
            }

            PiTaskFormField(L10n.t("续接提示（可选）", "Resume Hint (optional)")) {
                PiTaskTextField(L10n.t("唤醒后希望 AI 接着执行的步骤", "What the task should do upon wake"), text: $resumeHint)
            }

            PiTaskFormField(L10n.t("兼容 Inbox Ref（可选）", "Match Inbox Ref (optional)")) {
                PiTaskTextField(L10n.t("如 env-proposal:EP-123 或 pipeline:*", "e.g. env-proposal:EP-123"), text: $matchRef, monospaced: true)
            }

            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { dismiss() }
                    .buttonStyle(PiTaskGhostButtonStyle())
                Button(L10n.t("创建通道", "Create")) {
                    let mins = max(1, Int(ttlMinutes.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 120)
                    if appState.createSubscription(
                        taskId: taskId,
                        title: title,
                        mode: mode,
                        ttlSeconds: mins * 60,
                        onTimeout: onTimeout,
                        resumeHint: resumeHint,
                        matchRef: matchRef
                    ) != nil {
                        dismiss()
                    }
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 520)
    }
}

private struct ManualEmitSubscriptionSheet: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.dismiss) private var dismiss
    let subscription: TaskSubscriptionRecord

    @State private var summary = ""
    @State private var level: CheckpointLevel = .ok
    @State private var payload = ""
    @State private var closeChannel = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.t("向通道投递事件", "Emit Event to Channel"))
                    .font(.headline)
                Spacer()
                PiTaskStatusBadge(subscription.id, tone: .neutral)
            }

            PiTaskFormField(L10n.t("事件摘要", "Summary")) {
                PiTaskTextField(L10n.t("例如：构建成功，镜像已推送", "e.g. Build succeeded"), text: $summary)
            }

            HStack(spacing: 12) {
                PiTaskFormField(L10n.t("级别", "Level")) {
                    PiTaskSegmentedBar(
                        selection: $level,
                        items: [
                            PiTaskSegmentedItem(CheckpointLevel.ok, title: "OK"),
                            PiTaskSegmentedItem(CheckpointLevel.warn, title: "WARN"),
                            PiTaskSegmentedItem(CheckpointLevel.error, title: "ERROR"),
                        ],
                        compact: true
                    )
                }
                if subscription.mode == .persistent {
                    Toggle(L10n.t("投递后关闭通道", "Close channel after emit"), isOn: $closeChannel)
                        .toggleStyle(.checkbox)
                        .padding(.top, 16)
                }
            }

            PiTaskFormField(L10n.t("附加内容 / JSON（可选）", "Payload / JSON (optional)")) {
                PiTaskTextField("{\"status\":\"ok\"}", text: $payload, monospaced: true)
            }

            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { dismiss() }
                    .buttonStyle(PiTaskGhostButtonStyle())
                Button(L10n.t("立即投递并唤醒", "Emit & Wake")) {
                    appState.emitSubscription(
                        id: subscription.id,
                        summary: summary,
                        level: level,
                        payloadJson: payload,
                        closeChannel: closeChannel,
                        actor: "user"
                    )
                    dismiss()
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskTheme.accent))
                .disabled(summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 480)
    }
}

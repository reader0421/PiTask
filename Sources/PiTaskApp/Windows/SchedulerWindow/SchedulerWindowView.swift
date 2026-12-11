import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct SchedulerWindowView: View {
    @Bindable var appState: PiTaskAppState
    @State private var jobs: [JobRecord] = []
    @State private var selectedJobId: String?
    @State private var runs: [JobRunRecord] = []
    @State private var showCreateSheet = false
    @State private var runningJobId: String?

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: L10n.t("定时", "Scheduled"),
                subtitle: L10n.t("0-Token 确定性 Shell 巡检 · 异常自动入箱", "0-Token Deterministic Shell Jobs"),
                module: .scheduler
            ) {
                HStack(spacing: 6) {
                    Button { reloadJobs() } label: {
                        Label(L10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button { showCreateSheet = true } label: {
                        Label(L10n.t("新建定时任务", "New Job"), systemImage: "plus")
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.scheduler.color))
                }
            }

            PiTaskSplitLayout(sidebarWidth: 270, minSidebarWidth: 220, maxSidebarWidth: 360) {
                if jobs.isEmpty {
                    PiTaskEmptyState(
                        icon: "clock.arrow.2.circlepath",
                        title: L10n.t("暂无定时任务", "No Scheduled Jobs"),
                        subtitle: L10n.t("0-Token 确定性 Shell 定时任务按周期运行，异常或结果自动投递至目标任务收件箱。", "0-Token deterministic shell jobs run on schedule and deliver alerts to Task Inbox."),
                        accent: PiTaskModuleAccent.scheduler.color
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(jobs) { job in
                                Button {
                                    selectedJobId = job.id
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(job.title)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Spacer()
                                            PiTaskStatusBadge(job.status.rawValue, tone: job.status == .active ? .ok : .neutral)
                                        }
                                        HStack(spacing: 6) {
                                            Text(job.id).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                                            Text("\(job.intervalSeconds)s").font(.system(size: 10.5)).foregroundStyle(.secondary)
                                            Spacer()
                                            if !job.lastStatus.isEmpty {
                                                PiTaskStatusBadge(job.lastStatus, tone: job.lastStatus == "ok" ? .ok : .error)
                                            }
                                        }
                                    }
                                    .pitaskSidebarRow(isSelected: selectedJobId == job.id, accent: PiTaskModuleAccent.scheduler.color)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                    }
                }
            } detail: {
                if let id = selectedJobId, let job = jobs.first(where: { $0.id == id }) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(job.title).font(.system(size: 17, weight: .semibold))
                                    Text("\(job.id) · \(job.scheduleKind.rawValue) (\(job.intervalSeconds)s) · Trigger: \(job.inboxTrigger.rawValue)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    runningJobId = job.id
                                    Task {
                                        _ = try? await appState.scheduler.runNow(jobId: job.id)
                                        runningJobId = nil
                                        reloadJobs()
                                        appState.reloadAll()
                                    }
                                } label: {
                                    Label(runningJobId == job.id ? L10n.t("执行中…", "Running…") : L10n.t("立即执行", "Run Now"), systemImage: "play.fill")
                                }
                                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.scheduler.color))
                                .disabled(runningJobId != nil)

                                Button(job.status == .active ? L10n.t("暂停", "Pause") : L10n.t("恢复", "Resume")) {
                                    let next: JobStatus = (job.status == .active) ? .paused : .active
                                    _ = try? appState.scheduler.updateJobStatus(job.id, status: next)
                                    reloadJobs()
                                }
                                .buttonStyle(PiTaskGhostButtonStyle())
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                PiTaskSectionLabel(L10n.t("Shell 命令（0-Token 确定性脚本）", "Shell Command (0-Token Deterministic)"))
                                Text(job.shellCommand)
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .textSelection(.enabled)
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(PiTaskTheme.inputBackground)
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .pitaskCard(padding: 12)

                            VStack(alignment: .leading, spacing: 8) {
                                PiTaskSectionLabel(L10n.t("最近运行记录 (\(runs.count))", "Recent Runs (\(runs.count))"))
                                if runs.isEmpty {
                                    Text(L10n.t("暂无运行记录。", "No runs recorded yet."))
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                } else {
                                    ForEach(runs) { run in
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack {
                                                PiTaskStatusBadge("#\(run.id) \(run.status)", tone: run.status == "ok" ? .ok : .error)
                                                Text("exit=\(run.exitCode ?? -1) · \(run.durationMs)ms")
                                                    .font(.system(size: 11, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                                Spacer()
                                                Text(run.startedAt).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                                            }
                                            Text(run.summary).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
                                        }
                                        .padding(.vertical, 4)
                                        Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .pitaskCard(padding: 12)
                        }
                        .padding(20)
                    }
                } else {
                    PiTaskEmptyState(
                        icon: "clock",
                        title: L10n.t("请选择定时任务", "Select a Scheduled Job"),
                        subtitle: L10n.t("可随时手动立即执行、暂停/恢复，或查看每次运行日志。", "Run immediately, pause/resume, or inspect run logs."),
                        accent: PiTaskModuleAccent.scheduler.color
                    )
                }
            }
        }
        .background(PiTaskTheme.canvasBackground)
        .onAppear { reloadJobs() }
        .onChange(of: selectedJobId) { _, _ in reloadRuns() }
        .sheet(isPresented: $showCreateSheet) {
            CreateJobSheet(appState: appState, isPresented: $showCreateSheet) { createdId in
                reloadJobs()
                selectedJobId = createdId
            }
        }
    }

    private func reloadJobs() {
        jobs = (try? appState.scheduler.listJobs()) ?? []
        if selectedJobId == nil {
            selectedJobId = jobs.first?.id
        }
        reloadRuns()
    }

    private func reloadRuns() {
        guard let id = selectedJobId else {
            runs = []
            return
        }
        runs = (try? appState.scheduler.listRuns(jobId: id)) ?? []
    }
}

private struct CreateJobSheet: View {
    @Bindable var appState: PiTaskAppState
    @Binding var isPresented: Bool
    let onCreated: (String) -> Void

    @State private var title = ""
    @State private var shellCommand = ""
    @State private var intervalText = "300"
    @State private var targetTaskId = ""
    @State private var inboxTrigger: JobInboxTrigger = .onFailure

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                PiTaskModuleIconBadge(.scheduler, size: 26)
                Text(L10n.t("新建 0-Token 定时任务", "New 0-Token Scheduled Job"))
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }

            PiTaskFormField(L10n.t("任务标题", "Job Title")) {
                PiTaskTextField(L10n.t("例如：API 健康检查", "e.g. API Health Check"), text: $title)
            }

            PiTaskFormField(L10n.t("Shell 命令", "Shell Command")) {
                PiTaskTextField("curl -sf https://api.example.com/health", text: $shellCommand, monospaced: true)
            }

            HStack(spacing: 12) {
                PiTaskFormField(L10n.t("执行间隔（秒）", "Interval (sec)")) {
                    PiTaskTextField("300", text: $intervalText, monospaced: true)
                }
                .frame(width: 130)

                PiTaskFormField(L10n.t("入箱触发条件", "Inbox Trigger")) {
                    PiTaskSelect(
                        selection: $inboxTrigger,
                        options: JobInboxTrigger.allCases.map { PiTaskSelectOption($0, title: $0.rawValue) },
                        compact: true
                    )
                }
            }

            PiTaskFormField(L10n.t("告警投递的目标任务（可选）", "Target Task for Inbox Alerts (optional)")) {
                PiTaskSelect(
                    selection: $targetTaskId,
                    options: [PiTaskSelectOption("", title: L10n.t("无（仅记录日志）", "None (Log Only)"))]
                        + appState.allTasks.filter { $0.status != .archived }.map { PiTaskSelectOption($0.id, title: "\($0.id) · \($0.title)") },
                    icon: "checklist",
                    compact: true
                )
            }

            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { isPresented = false }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("创建", "Create")) {
                    let secs = max(10, Int(intervalText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 300)
                    if let job = try? appState.scheduler.createJob(
                        title: title,
                        shellCommand: shellCommand,
                        taskId: targetTaskId.isEmpty ? nil : targetTaskId,
                        intervalSeconds: secs,
                        inboxTrigger: inboxTrigger
                    ) {
                        onCreated(job.id)
                        isPresented = false
                    }
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.scheduler.color))
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || shellCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(PiTaskTheme.cardBackground)
    }
}

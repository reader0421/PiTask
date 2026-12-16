import AppKit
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
    private enum JobResultFilter {
        case all, ok, failed

        func matches(_ job: JobRecord) -> Bool {
            switch self {
            case .all: true
            case .ok: job.lastStatus == "ok"
            case .failed: !job.lastStatus.isEmpty && job.lastStatus != "ok"
            }
        }
    }

    @State private var statusFilter: JobStatus? = nil
    @State private var resultFilter: JobResultFilter = .all
    @State private var searchText: String = ""

    private var searchedJobs: [JobRecord] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return jobs.filter { job in
            guard !q.isEmpty else { return true }
            return job.title.lowercased().contains(q)
                || job.id.lowercased().contains(q)
                || job.shellCommand.lowercased().contains(q)
                || (job.taskId?.lowercased().contains(q) ?? false)
        }
    }

    private var statusJobs: [JobRecord] {
        searchedJobs.filter { statusFilter == nil || $0.status == statusFilter }
    }

    private var filteredJobs: [JobRecord] {
        statusJobs.filter(resultFilter.matches)
    }

    private func formatInterval(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        if seconds % 3600 == 0 { return "\(seconds / 3600)h" }
        if seconds % 60 == 0 { return "\(seconds / 60)m" }
        return "\(seconds)s"
    }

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

            PiTaskSplitLayout(sidebarWidth: 280, minSidebarWidth: 230, maxSidebarWidth: 380) {
                VStack(alignment: .leading, spacing: 8) {
                    PiTaskSearchField(L10n.t("搜索标题 / ID / 命令...", "Search title / ID / command..."), text: $searchText)
                        .padding(.horizontal, 10)
                        .padding(.top, 10)

                    PiTaskFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                        statusFilterChip(
                            title: L10n.t("全部", "All"),
                            count: searchedJobs.count,
                            color: PiTaskModuleAccent.scheduler.color,
                            isSelected: statusFilter == nil && resultFilter == .all
                        ) {
                            statusFilter = nil
                            resultFilter = .all
                        }
                        ForEach([JobStatus.active, .paused, .done, .cancelled], id: \.self) { st in
                            let cnt = searchedJobs.filter { $0.status == st && resultFilter.matches($0) }.count
                            statusFilterChip(
                                title: jobStatusLabel(st),
                                count: cnt,
                                color: jobStatusColor(st),
                                isSelected: statusFilter == st
                            ) {
                                statusFilter = (statusFilter == st) ? nil : st
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .fixedSize(horizontal: false, vertical: true)

                    PiTaskFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                        Text(L10n.t("最近结果", "Last run")).font(.caption).foregroundStyle(.secondary)
                            .padding(.vertical, 3)
                        ForEach([JobResultFilter.ok, .failed], id: \.self) { result in
                            statusFilterChip(
                                title: result == .ok ? "OK" : L10n.t("异常", "Error"),
                                count: statusJobs.filter(result.matches).count,
                                color: result == .ok ? PiTaskTheme.okColor : PiTaskTheme.errorColor,
                                isSelected: resultFilter == result
                            ) {
                                resultFilter = resultFilter == result ? .all : result
                            }
                        }
                    }
                    .padding(.horizontal, 10)

                    Rectangle()
                        .fill(PiTaskTheme.subtleBorder)
                        .frame(height: 1)

                    if filteredJobs.isEmpty {
                        PiTaskEmptyState(
                            icon: "clock.arrow.2.circlepath",
                            title: jobs.isEmpty ? L10n.t("暂无定时任务", "No Scheduled Jobs") : L10n.t("无匹配定时任务", "No Matching Jobs"),
                            subtitle: jobs.isEmpty
                                ? L10n.t("0-Token 确定性 Shell 定时任务按周期运行，异常或结果自动投递至目标任务收件箱。", "0-Token deterministic shell jobs run on schedule and deliver alerts to Task Inbox.")
                                : L10n.t("调整状态筛选或搜索关键字后查看。", "Try adjusting status filter or search query."),
                            accent: PiTaskModuleAccent.scheduler.color
                        )
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(filteredJobs) { job in
                                    Button {
                                        selectedJobId = job.id
                                    } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Circle()
                                                    .fill(jobStatusColor(job.status))
                                                    .frame(width: 6.5, height: 6.5)
                                                Text(job.title)
                                                    .font(.system(size: 12.5, weight: selectedJobId == job.id ? .semibold : .medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                            }
                                            HStack(spacing: 6) {
                                                Text(jobStatusLabel(job.status))
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(.secondary)
                                                Text("·").foregroundStyle(.quaternary)
                                                Text(job.scheduleKind == .once ? L10n.t("单次", "Once") : formatInterval(job.intervalSeconds))
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                    .foregroundStyle(.tertiary)
                                                Spacer(minLength: 4)
                                                if !job.lastStatus.isEmpty {
                                                    if job.lastStatus == "ok" {
                                                        Text("OK")
                                                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                                                            .foregroundStyle(PiTaskTheme.okColor)
                                                    } else {
                                                        Text(job.lastStatus)
                                                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                                            .padding(.horizontal, 5)
                                                            .padding(.vertical, 1)
                                                            .background(PiTaskTheme.errorColor.opacity(0.16), in: Capsule())
                                                            .foregroundStyle(PiTaskTheme.errorColor)
                                                    }
                                                }
                                            }
                                            .padding(.leading, 12.5)
                                        }
                                        .pitaskSidebarRow(isSelected: selectedJobId == job.id, accent: PiTaskModuleAccent.scheduler.color)
                                    }
                                    .buttonStyle(.plain)
                                    .help(job.title + "\n" + job.id)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.bottom, 8)
                        }
                    }
                }
            } detail: {
                if let id = selectedJobId, let job = filteredJobs.first(where: { $0.id == id }) {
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
                                        do { _ = try await appState.scheduler.runNow(jobId: job.id) }
                                        catch { appState.errorBanner = error.localizedDescription }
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
                                jobLocation(job)
                                PiTaskSectionLabel(L10n.t("Shell 命令", "Shell Command"))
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
                                                Text(ISO8601Clock.formatLocal(run.startedAt)).font(.system(size: 10.5)).foregroundStyle(.tertiary)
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
        .onChange(of: resultFilter) { _, _ in syncSelectionToFiltered() }
        .onChange(of: statusFilter) { _, _ in syncSelectionToFiltered() }
        .onChange(of: searchText) { _, _ in syncSelectionToFiltered() }
        .sheet(isPresented: $showCreateSheet) {
            CreateJobSheet(appState: appState, isPresented: $showCreateSheet) { createdId in
                reloadJobs()
                selectedJobId = createdId
            }
        }
    }

    private func jobLocation(_ job: JobRecord) -> some View {
        let info = appState.scheduler.location(for: job)
        let source = info.ancestorTitle.map { L10n.t("（来自父任务：\($0)）", " (via parent: \($0))") } ?? ""
        let task = [info.taskTitle, job.taskId].compactMap { $0 }.joined(separator: " · ")
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            GridRow {
                Text(L10n.t("项目", "Project")).foregroundStyle(.secondary)
                Text((info.projectName ?? L10n.t("未绑定", "Unassigned")) + source).textSelection(.enabled)
            }
            GridRow {
                Text(L10n.t("关联任务", "Task")).foregroundStyle(.secondary)
                Text(task.isEmpty ? L10n.t("未绑定", "Unassigned") : task).textSelection(.enabled)
            }
            pathRow(L10n.t("工作目录", "Directory"), info.directory)
            if let script = info.script { pathRow(L10n.t("脚本路径", "Script"), script) }
        }
        .font(.system(size: 12))
        .padding(.bottom, 6)
    }

    private func pathRow(_ label: String, _ url: URL) -> some View {
        let exists = FileManager.default.fileExists(atPath: url.path)
        return GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(url.path).font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                if !exists { Text(L10n.t("未找到", "Not found")).foregroundStyle(.secondary) }
                Button { appState.copyToClipboard(url.path) } label: { Image(systemName: "doc.on.doc") }
                    .help(L10n.t("复制绝对路径", "Copy absolute path"))
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: { Image(systemName: "folder") }
                .disabled(!exists)
                .help(L10n.t("在访达中显示", "Show in Finder"))
            }.buttonStyle(.borderless)
        }
    }

    private func statusFilterChip(title: String, count: Int, color: Color, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .fixedSize()
                    .padding(.horizontal, 4)
                    .padding(.vertical, 0.5)
                    .background(
                        Capsule().fill(isSelected ? color.opacity(0.22) : PiTaskTheme.surfaceElevated)
                    )
            }
            .fixedSize()
            .foregroundStyle(isSelected ? color : .secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? color.opacity(0.14) : PiTaskTheme.inputBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isSelected ? color.opacity(0.45) : PiTaskTheme.subtleBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func jobStatusLabel(_ status: JobStatus) -> String {
        switch status {
        case .active: return L10n.t("运行中", "Active")
        case .paused: return L10n.t("已暂停", "Paused")
        case .done: return L10n.t("已完成", "Done")
        case .cancelled: return L10n.t("已取消", "Cancelled")
        }
    }

    private func jobStatusColor(_ status: JobStatus) -> Color {
        switch status {
        case .active: return PiTaskTheme.okColor
        case .paused: return PiTaskTheme.warnColor
        case .done: return PiTaskTheme.infoColor
        case .cancelled: return .secondary
        }
    }

    private func syncSelectionToFiltered() {
        if let id = selectedJobId, filteredJobs.contains(where: { $0.id == id }) {
            return
        }
        selectedJobId = filteredJobs.first?.id
    }

    private func reloadJobs() {
        jobs = (try? appState.scheduler.listJobs()) ?? []
        syncSelectionToFiltered()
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

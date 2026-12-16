import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

private enum TaskJobListFilter: String, CaseIterable, Identifiable {
    case all
    case active

    var id: String { rawValue }
}

/// Compact per-task scheduled jobs tab inside `TaskInspectorPaneView`.
struct TaskJobsTabView: View {
    @Bindable var appState: PiTaskAppState
    let taskId: String

    @Environment(\.openWindow) private var openWindow
    @State private var filter: TaskJobListFilter = .all
    @State private var jobs: [JobRecord] = []
    @State private var expandedJobIDs: Set<String> = []
    @State private var runsByJob: [String: [JobRunRecord]] = [:]
    @State private var runningJobId: String?

    private var filteredJobs: [JobRecord] {
        switch filter {
        case .all: return jobs
        case .active: return jobs.filter { $0.status == .active }
        }
    }

    var body: some View {
        let activeCount = jobs.filter { $0.status == .active }.count

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PiTaskSegmentedBar(
                    selection: $filter,
                    items: [
                        PiTaskSegmentedItem(TaskJobListFilter.all, title: L10n.t("全部", "All"), badge: "\(jobs.count)"),
                        PiTaskSegmentedItem(TaskJobListFilter.active, title: L10n.t("运行中", "Active"), badge: activeCount > 0 ? "\(activeCount)" : nil),
                    ],
                    compact: true
                )
                Spacer()
                Button { reload() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .help(L10n.t("刷新定时任务", "Refresh scheduled jobs"))

                Button { openWindow(id: "scheduler") } label: {
                    Label(L10n.t("定时窗口", "Scheduler"), systemImage: "clock")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }

            if filteredJobs.isEmpty {
                PiTaskEmptyState(
                    icon: "clock",
                    title: filter == .active
                        ? L10n.t("暂无运行中的定时任务", "No Active Scheduled Jobs")
                        : L10n.t("暂无关联的定时任务", "No Scheduled Jobs"),
                    subtitle: L10n.t(
                        "0-Token Shell 巡检任务可绑定到当前任务，异常或产出将自动投递到收件箱。",
                        "0-Token shell jobs bound to this task deliver alerts or output directly into its inbox."
                    ),
                    accent: PiTaskModuleAccent.scheduler.color
                )
                .padding(.top, 18)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(filteredJobs.enumerated()), id: \.element.id) { idx, job in
                        jobRow(job)
                        if idx < filteredJobs.count - 1 {
                            Rectangle()
                                .fill(PiTaskTheme.subtleBorder)
                                .frame(height: 1)
                        }
                    }
                }
            }
        }
        .onAppear { reload() }
        .onChange(of: taskId) { _, _ in
            expandedJobIDs.removeAll()
            runsByJob.removeAll()
            reload()
        }
        .onChange(of: appState.turnEndedCounter) { _, _ in reload() }
    }

    private func jobRow(_ job: JobRecord) -> some View {
        let isExpanded = expandedJobIDs.contains(job.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    toggleExpand(job.id)
                } label: {
                    HStack(alignment: .center, spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(job.title)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                statusLabel(job.status)
                                if !job.lastStatus.isEmpty {
                                    Text(job.lastStatus == "ok" ? "OK" : L10n.t("异常", "Error"))
                                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                                        .foregroundStyle(job.lastStatus == "ok" ? PiTaskTheme.okColor : PiTaskTheme.errorColor)
                                }
                            }
                            Text("\(job.id) · \(scheduleSummary(job)) · \(job.inboxTrigger.rawValue)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Button {
                        runNow(job)
                    } label: {
                        Image(systemName: runningJobId == job.id ? "hourglass" : "play.fill")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .disabled(runningJobId != nil)
                    .help(L10n.t("立即执行", "Run Now"))

                    if job.status == .active || job.status == .paused {
                        Button {
                            let next: JobStatus = job.status == .active ? .paused : .active
                            _ = try? appState.scheduler.updateJobStatus(job.id, status: next)
                            reload()
                        } label: {
                            Image(systemName: job.status == .active ? "pause.fill" : "play.circle")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                        .help(job.status == .active ? L10n.t("暂停", "Pause") : L10n.t("恢复", "Resume"))
                    }
                }
            }

            if isExpanded {
                expandedDetail(job)
                    .padding(.leading, 18)
                    .padding(.top, 2)
            }
        }
        .padding(.vertical, 8)
    }

    private func expandedDetail(_ job: JobRecord) -> some View {
        let info = appState.scheduler.location(for: job)
        let runs = runsByJob[job.id] ?? []
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                if !job.nextRunAt.isEmpty {
                    GridRow {
                        Text(L10n.t("下次执行", "Next run")).foregroundStyle(.secondary)
                        Text(ISO8601Clock.formatLocal(job.nextRunAt)).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    }
                }
                pathRow(L10n.t("工作目录", "Directory"), info.directory)
                if let script = info.script {
                    pathRow(L10n.t("脚本路径", "Script"), script)
                }
            }
            .font(.system(size: 11.5))

            Text(job.shellCommand)
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            if !runs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("最近运行（\(runs.prefix(5).count)）", "Recent runs (\(runs.prefix(5).count))"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    ForEach(Array(runs.prefix(5))) { run in
                        HStack(spacing: 6) {
                            Text(run.status == "ok" ? "OK" : run.status.uppercased())
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(run.status == "ok" ? PiTaskTheme.okColor : PiTaskTheme.errorColor)
                            Text("exit=\(run.exitCode ?? -1) · \(run.durationMs)ms")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(ISO8601Clock.formatLocal(run.startedAt))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        if !run.summary.isEmpty {
                            Text(run.summary)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
    }

    private func pathRow(_ label: String, _ url: URL) -> some View {
        let exists = FileManager.default.fileExists(atPath: url.path)
        return GridRow {
            Text(label).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Text(url.path)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                Button { appState.copyToClipboard(url.path) } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help(L10n.t("复制绝对路径", "Copy absolute path"))

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .disabled(!exists)
                .help(L10n.t("在访达中显示", "Show in Finder"))
            }
        }
    }

    private func statusLabel(_ status: JobStatus) -> some View {
        let (title, color): (String, Color) = switch status {
        case .active: (L10n.t("运行中", "Active"), PiTaskTheme.okColor)
        case .paused: (L10n.t("已暂停", "Paused"), PiTaskTheme.warnColor)
        case .done: (L10n.t("已完成", "Done"), PiTaskTheme.infoColor)
        case .cancelled: (L10n.t("已取消", "Cancelled"), .secondary)
        }
        return Text(title)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(color)
    }

    private func scheduleSummary(_ job: JobRecord) -> String {
        if job.scheduleKind == .once {
            return L10n.t("一次性", "once")
        }
        let s = job.intervalSeconds
        if s < 60 { return "\(s)s" }
        if s % 3600 == 0 { return "\(s / 3600)h" }
        if s % 60 == 0 { return "\(s / 60)m" }
        return "\(s)s"
    }

    private func toggleExpand(_ jobId: String) {
        if expandedJobIDs.contains(jobId) {
            expandedJobIDs.remove(jobId)
        } else {
            expandedJobIDs.insert(jobId)
            runsByJob[jobId] = (try? appState.scheduler.listRuns(jobId: jobId)) ?? []
        }
    }

    private func runNow(_ job: JobRecord) {
        runningJobId = job.id
        Task {
            do { _ = try await appState.scheduler.runNow(jobId: job.id) }
            catch { appState.errorBanner = error.localizedDescription }
            runningJobId = nil
            reload()
            if expandedJobIDs.contains(job.id) {
                runsByJob[job.id] = (try? appState.scheduler.listRuns(jobId: job.id)) ?? []
            }
            appState.reloadAll()
        }
    }

    private func reload() {
        let all = (try? appState.scheduler.listJobs()) ?? []
        jobs = all.filter { $0.taskId == taskId }
    }
}

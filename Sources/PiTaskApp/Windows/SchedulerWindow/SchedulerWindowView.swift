import PiTaskCore
import SwiftUI

struct SchedulerWindowView: View {
    @Bindable var appState: PiTaskAppState
    @State private var jobs: [JobRecord] = []
    @State private var selectedJobId: String?
    @State private var runs: [JobRunRecord] = []
    @State private var showCreateSheet = false
    @State private var runningJobId: String?

    var body: some View {
        NavigationSplitView {
            List(jobs, selection: $selectedJobId) { job in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(job.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        Spacer()
                        Text(job.status.rawValue)
                            .font(.caption2.bold())
                            .foregroundStyle(job.status == .active ? .green : .secondary)
                    }
                    HStack(spacing: 6) {
                        Text(job.id).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        Text("every \(job.intervalSeconds)s").font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                        if !job.lastStatus.isEmpty {
                            Text(job.lastStatus)
                                .font(.caption2.bold())
                                .foregroundStyle(job.lastStatus == "ok" ? .green : .red)
                        }
                    }
                }
                .tag(job.id)
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 280)
            .overlay {
                if jobs.isEmpty {
                    ContentUnavailableView(
                        "No Scheduled Jobs",
                        systemImage: "clock.arrow.2.circlepath",
                        description: Text("0-Token deterministic shell jobs run on schedule and deliver alerts to Task Inbox.")
                    )
                }
            }
        } detail: {
            if let id = selectedJobId, let job = jobs.first(where: { $0.id == id }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(job.title).font(.title3.bold())
                                Text("\(job.id) · \(job.scheduleKind.rawValue) (\(job.intervalSeconds)s) · Trigger: \(job.inboxTrigger.rawValue)")
                                    .font(.caption.monospaced())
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
                                Label(runningJobId == job.id ? "Running…" : "Run Now", systemImage: "play.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(runningJobId != nil)

                            Button(job.status == .active ? "Pause" : "Resume") {
                                let next: JobStatus = (job.status == .active) ? .paused : .active
                                _ = try? appState.scheduler.updateJobStatus(job.id, status: next)
                                reloadJobs()
                            }
                            .buttonStyle(.bordered)
                        }

                        GroupBox("Shell Command (0-Token Deterministic)") {
                            Text(job.shellCommand)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        GroupBox("Recent Runs (\(runs.count))") {
                            if runs.isEmpty {
                                Text("No runs recorded yet.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(runs) { run in
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack {
                                                Text("#\(run.id) [\(run.status)]")
                                                    .font(.caption.monospaced().bold())
                                                    .foregroundStyle(run.status == "ok" ? .green : .red)
                                                Text("exit=\(run.exitCode ?? -1) · \(run.durationMs)ms")
                                                    .font(.caption2.monospaced())
                                                    .foregroundStyle(.secondary)
                                                Spacer()
                                                Text(run.startedAt).font(.caption2).foregroundStyle(.tertiary)
                                            }
                                            Text(run.summary).font(.caption.monospaced()).foregroundStyle(.secondary)
                                        }
                                        Divider()
                                    }
                                }
                            }
                        }
                    }
                    .padding(20)
                }
            } else {
                ContentUnavailableView("Select a Scheduled Job", systemImage: "clock")
            }
        }
        .onAppear { reloadJobs() }
        .onChange(of: selectedJobId) { _, _ in reloadRuns() }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button { reloadJobs() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                Button { showCreateSheet = true } label: { Label("New Job", systemImage: "plus") }
            }
        }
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
    @State private var intervalSeconds = 300
    @State private var targetTaskId = ""
    @State private var inboxTrigger: JobInboxTrigger = .onFailure

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New 0-Token Scheduled Job").font(.headline)
            TextField("Job Title", text: $title).textFieldStyle(.roundedBorder)
            TextField("Shell Command (e.g. curl -sf https://api.example.com/health)", text: $shellCommand)
                .textFieldStyle(.roundedBorder)
            HStack {
                Text("Interval (seconds):")
                TextField("300", value: $intervalSeconds, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
            }
            TextField("Target Task ID for Inbox alerts (optional)", text: $targetTaskId)
                .textFieldStyle(.roundedBorder)
            Picker("Inbox Trigger", selection: $inboxTrigger) {
                ForEach(JobInboxTrigger.allCases, id: \.self) { t in
                    Text(t.rawValue).tag(t)
                }
            }

            HStack {
                Button("Cancel") { isPresented = false }
                Spacer()
                Button("Create") {
                    if let job = try? appState.scheduler.createJob(
                        title: title,
                        shellCommand: shellCommand,
                        taskId: targetTaskId.isEmpty ? nil : targetTaskId,
                        intervalSeconds: intervalSeconds,
                        inboxTrigger: inboxTrigger
                    ) {
                        onCreated(job.id)
                        isPresented = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || shellCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

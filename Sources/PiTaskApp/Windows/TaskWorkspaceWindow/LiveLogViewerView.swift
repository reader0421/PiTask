import AppKit
import Observation
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

// MARK: - Task Inspector "Logs" Tab

struct TaskLiveLogsTabView: View {
    @Bindable var appState: PiTaskAppState
    let taskId: String

    @State private var selectedLogId: String?
    @State private var showArchived = false
    @State private var showCreatePopover = false
    @State private var newLogTitle = ""

    private func resolvedSelectedStream(in streams: [LogStreamRecord]) -> LogStreamRecord? {
        if let selectedLogId, let match = streams.first(where: { $0.id == selectedLogId }) {
            return match
        }
        return streams.first
    }

    var body: some View {
        let currentStreams = appState.logStreams(for: taskId, includeArchived: showArchived)
        let activeStream = resolvedSelectedStream(in: currentStreams)

        VStack(alignment: .leading, spacing: 0) {
            // Stream selector + actions bar
            HStack(spacing: 6) {
                if !currentStreams.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(currentStreams) { stream in
                                let isSelected = activeStream?.id == stream.id
                                Button {
                                    selectedLogId = stream.id
                                } label: {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(logStatusColor(stream))
                                            .frame(width: 6, height: 6)
                                        Text(stream.title)
                                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(isSelected ? .primary : .secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(isSelected ? PiTaskTheme.accent.opacity(0.14) : PiTaskTheme.inputBackground)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .stroke(isSelected ? PiTaskTheme.accent.opacity(0.45) : PiTaskTheme.subtleBorder, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else {
                    Text(L10n.t("托管输出端口", "Managed Output Ports"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                Button {
                    showCreatePopover = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .help(L10n.t("手动申请一个新的输出端口", "Allocate a new stdout output port"))
                .popover(isPresented: $showCreatePopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.t("新建托管输出端口", "New Managed Output Port"))
                            .font(.system(size: 12.5, weight: .semibold))
                        TextField(L10n.t("例如：数据迁移脚本输出", "e.g. Data Migration Output"), text: $newLogTitle)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                            .onSubmit { createManualLog() }
                        HStack {
                            Spacer()
                            Button(L10n.t("取消", "Cancel")) { showCreatePopover = false }
                                .buttonStyle(PiTaskGhostButtonStyle())
                            Button(L10n.t("创建", "Create")) { createManualLog() }
                                .buttonStyle(PiTaskPrimaryButtonStyle())
                                .disabled(newLogTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(12)
                }

                Button {
                    showArchived.toggle()
                } label: {
                    Image(systemName: showArchived ? "archivebox.fill" : "archivebox")
                        .font(.system(size: 11))
                        .foregroundStyle(showArchived ? PiTaskTheme.accent : .secondary)
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .help(showArchived ? L10n.t("隐藏已归档输出", "Hide archived outputs") : L10n.t("显示已归档输出", "Show archived outputs"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if let stream = activeStream {
                LiveLogStreamConsoleView(
                    appState: appState,
                    stream: stream,
                    compactHeader: true,
                    onJumpToTask: nil
                )
            } else {
                VStack(spacing: 12) {
                    PiTaskEmptyState(
                        icon: "terminal.fill",
                        title: L10n.t("暂无托管输出流", "No Live Output Streams"),
                        subtitle: L10n.t(
                            "AI 运行迁移/批处理脚本时可调用 pitask_log 申请输出端口，脚本只需重定向 stdout 到分配的地址，即可在此实时流式查看、暂停复制 ID，关闭 PiTask 也不受影响。",
                            "AI can call pitask_log to allocate a managed stdout port for long-running scripts. Stream, pause, filter, and copy IDs here even across PiTask restarts."
                        ),
                        accent: PiTaskModuleAccent.task.color
                    )
                    Button {
                        showCreatePopover = true
                    } label: {
                        Label(L10n.t("申请输出端口", "Allocate Output Port"), systemImage: "plus")
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(16)
            }
        }
        .onChange(of: appState.outputRequest, initial: true) { _, request in
            guard let request, request.task == taskId else { return }
            appState.outputRequest = nil
            guard let id = request.stream else { return }
            guard let stream = appState.logStreams(for: taskId, includeArchived: true).first(where: { $0.id == id }) else {
                appState.errorBanner = L10n.t("当前任务中找不到该输出流。", "Output stream not found in this task.")
                return
            }
            if stream.status == .archived { showArchived = true }
            selectedLogId = id
        }
    }

    private func createManualLog() {
        let title = newLogTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        if let rec = appState.createLogStream(taskId: taskId, title: title) {
            selectedLogId = rec.id
            appState.copyToClipboard(rec.filePath)
        }
        newLogTitle = ""
        showCreatePopover = false
    }
}

// MARK: - Global Live Logs Window Content

struct GlobalLiveLogsView: View {
    @Bindable var appState: PiTaskAppState
    let onOpenTask: (String) -> Void

    private enum FilterMode: String, CaseIterable, Identifiable {
        case active
        case all
        case archived

        var id: String { rawValue }
    }

    @State private var filter: FilterMode = .all
    @State private var searchText = ""
    @State private var selectedLogId: String?

    private func computeFilteredStreams() -> [LogStreamRecord] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return appState.allLogStreams.filter { rec in
            switch filter {
            case .active:
                if rec.status != .active { return false }
            case .all:
                if rec.status == .archived { return false }
            case .archived:
                break
            }
            guard !q.isEmpty else { return true }
            return rec.title.lowercased().contains(q)
                || rec.taskId.lowercased().contains(q)
                || rec.id.lowercased().contains(q)
                || rec.command.lowercased().contains(q)
        }
    }

    private func resolvedSelectedStream(in streams: [LogStreamRecord]) -> LogStreamRecord? {
        if let selectedLogId, let match = streams.first(where: { $0.id == selectedLogId }) {
            return match
        }
        return streams.first
    }

    var body: some View {
        let currentStreams = computeFilteredStreams()
        let activeStream = resolvedSelectedStream(in: currentStreams)
        let taskTitlesById = Dictionary(appState.taskDirectory.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })

        PiTaskSplitLayout(sidebarWidth: 280, minSidebarWidth: 220, maxSidebarWidth: 400) {
            VStack(alignment: .leading, spacing: 8) {
                PiTaskSearchField(L10n.t("搜索输出标题 / 任务 ID...", "Search output title / task ID..."), text: $searchText)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)

                HStack(spacing: 4) {
                    filterPill(L10n.t("活跃", "Active"), mode: .active)
                    filterPill(L10n.t("全部", "All"), mode: .all)
                    filterPill(L10n.t("含归档", "Archived"), mode: .archived)
                    Spacer()
                }
                .padding(.horizontal, 10)

                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

                if currentStreams.isEmpty {
                    PiTaskEmptyState(
                        icon: "terminal.fill",
                        title: L10n.t("暂无输出流", "No Output Streams"),
                        subtitle: L10n.t("当 AI 或你在任意任务中申请输出端口后，将在此集中实时监控。", "Output streams allocated in any task appear here for live monitoring."),
                        accent: PiTaskModuleAccent.task.color
                    )
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(currentStreams) { stream in
                                let isSelected = activeStream?.id == stream.id
                                Button {
                                    selectedLogId = stream.id
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Circle()
                                                .fill(logStatusColor(stream))
                                                .frame(width: 7, height: 7)
                                            Text(stream.title)
                                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            Text(logStatusLabel(stream))
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundStyle(logStatusColor(stream))
                                        }

                                        HStack(spacing: 6) {
                                            Text(taskTitlesById[stream.taskId] ?? stream.taskId)
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            Text(stream.id)
                                                .font(.system(size: 9.5, design: .monospaced))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(isSelected ? PiTaskModuleAccent.task.color.opacity(0.15) : Color.clear)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(6)
                    }
                }
            }
        } detail: {
            if let stream = activeStream {
                LiveLogStreamConsoleView(
                    appState: appState,
                    stream: stream,
                    compactHeader: false,
                    onJumpToTask: { onOpenTask(stream.taskId) }
                )
            } else {
                PiTaskEmptyState(
                    icon: "terminal.fill",
                    title: L10n.t("选择一个输出流开始实时查看", "Select an Output Stream"),
                    subtitle: L10n.t("支持流式跟随、随时暂停复制 ID、关键字过滤与多任务并行监控。", "Supports live tailing, instant pause-to-copy, filtering, and multi-task monitoring."),
                    accent: PiTaskModuleAccent.task.color
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func filterPill(_ title: String, mode: FilterMode) -> some View {
        let selected = filter == mode
        return Button {
            filter = mode
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? PiTaskTheme.accent : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected ? PiTaskTheme.accent.opacity(0.14) : PiTaskTheme.inputBackground)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Live Log Console (Background Incremental Tail + O(Delta) NSTextStorage)

fileprivate enum LogLevelFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case warnOrError
    case errorOnly

    var id: String { rawValue }
}

struct LiveLogStreamConsoleView: View {
    @Bindable var appState: PiTaskAppState
    let stream: LogStreamRecord
    let compactHeader: Bool
    let onJumpToTask: (() -> Void)?

    @State private var controller = LogConsoleController()
    @State private var filterText: String = ""
    @State private var levelFilter: LogLevelFilter = .all
    @State private var wrapLines: Bool = true
    @State private var copiedPath: Bool = false

    private var isActivelyWriting: Bool {
        if stream.isProcessAlive { return true }
        if let mod = controller.lastModifiedAt, Date().timeIntervalSince(mod) < 5.0 {
            return true
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header & status metadata
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if isActivelyWriting && stream.status == .active {
                        StreamStatusDot(status: .running)
                    } else {
                        Circle()
                            .fill(logStatusColor(stream))
                            .frame(width: 7.5, height: 7.5)
                    }

                    Text(stream.title)
                        .font(.system(size: compactHeader ? 12.5 : 13.5, weight: .semibold))
                        .lineLimit(1)

                    PiTaskStatusBadge(
                        isActivelyWriting && stream.status == .active
                            ? L10n.t("写入中", "Streaming")
                            : logStatusLabel(stream),
                        tone: isActivelyWriting && stream.status == .active
                            ? .ok
                            : (stream.status == .failed ? .error : (stream.status == .finished ? .info : .neutral))
                    )

                    if let pid = stream.pid, pid > 0 {
                        Text("PID \(pid)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(stream.isProcessAlive ? PiTaskTheme.okColor : .secondary)
                    }

                    Spacer(minLength: 4)

                    Text(formatBytes(controller.fileSizeBytes))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)

                    if let onJumpToTask {
                        Button {
                            onJumpToTask()
                        } label: {
                            Label(L10n.t("打开任务", "Open Task"), systemImage: "arrow.up.forward.square")
                                .font(.system(size: 10.5))
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                    }
                }

                if !stream.command.isEmpty {
                    Text(stream.command)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }

                // Controls toolbar: Pause/Follow, Filter, Copy Path, Actions
                HStack(spacing: 6) {
                    Button {
                        controller.setFollowing(!controller.isFollowing)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: controller.isFollowing ? "pause.fill" : "play.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(controller.isFollowing ? L10n.t("跟随中", "Following") : L10n.t("已暂停 · 回到底部", "Paused · Follow"))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(controller.isFollowing ? PiTaskTheme.okColor : PiTaskTheme.warnColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill((controller.isFollowing ? PiTaskTheme.okColor : PiTaskTheme.warnColor).opacity(0.14))
                        )
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("向上滚动或选中文字时会自动暂停跟随，方便复制 ID", "Auto-pauses when scrolling up or selecting text so you can copy IDs cleanly"))

                    PiTaskSearchField(L10n.t("过滤行关键字 / ID...", "Filter lines / ID..."), text: $filterText)
                        .frame(minWidth: 110, maxWidth: 210)

                    HStack(spacing: 3) {
                        levelFilterChip(.all, title: L10n.t("全部", "All"), color: PiTaskTheme.accent)
                        levelFilterChip(.warnOrError, title: "WARN+", color: PiTaskTheme.warnColor)
                        levelFilterChip(.errorOnly, title: "ERR", color: PiTaskTheme.errorColor)
                    }

                    Spacer(minLength: 2)

                    Button {
                        appState.copyToClipboard(stream.filePath)
                        copiedPath = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedPath = false }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: copiedPath ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10))
                            if !compactHeader {
                                Text(copiedPath ? L10n.t("已复制路径", "Copied") : L10n.t("复制路径", "Copy Path"))
                                    .font(.system(size: 10.5))
                            }
                        }
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("复制托管输出文件路径（可直接重定向输出或 tail -f）", "Copy managed output file path"))

                    Button {
                        controller.clearBuffer()
                    } label: {
                        Image(systemName: "eraser")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("清空当前屏幕显示（不删除原文件）", "Clear screen buffer (keeps file intact)"))

                    Menu {
                        Button(L10n.t("重新加载最新尾部输出", "Reload Latest Output")) {
                            controller.reloadLatest()
                        }
                        Button(wrapLines ? L10n.t("关闭自动换行", "Disable Line Wrap") : L10n.t("开启自动换行", "Enable Line Wrap")) {
                            wrapLines.toggle()
                        }
                        Button(L10n.t("在访达中显示输出文件", "Reveal Output File in Finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: stream.filePath)])
                        }
                        Divider()
                        if stream.status != .active {
                            Button(L10n.t("标记为活跃", "Mark Active")) {
                                appState.updateLogStreamStatus(id: stream.id, status: .active)
                            }
                        }
                        if stream.status != .finished {
                            Button(L10n.t("标记为已完成", "Mark Finished")) {
                                appState.updateLogStreamStatus(id: stream.id, status: .finished)
                            }
                        }
                        if stream.status != .archived {
                            Button(L10n.t("归档", "Archive")) {
                                appState.updateLogStreamStatus(id: stream.id, status: .archived)
                            }
                        }
                        Divider()
                        Button(L10n.t("删除输出端口与文件", "Delete Output & File"), role: .destructive) {
                            appState.deleteLogStream(id: stream.id)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 11.5))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(PiTaskTheme.sidebarBackground)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            // Reusable native AppKit streaming log viewport with placeholder overlay
            ZStack(alignment: .bottomTrailing) {
                NativeLogTextView(
                    controller: controller,
                    wrapLines: wrapLines
                )
                .background(PiTaskTheme.canvasBackground)

                if controller.isEmpty && controller.fileSizeBytes == 0 {
                    VStack(spacing: 8) {
                        Image(systemName: "waveform")
                            .font(.system(size: 20))
                            .foregroundStyle(.tertiary)
                        Text(L10n.t("等待输出写入…", "Waiting for output…"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(stream.filePath)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .padding(.horizontal, 20)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PiTaskTheme.canvasBackground)
                }

                if !controller.isFollowing && !controller.isEmpty {
                    Button {
                        controller.setFollowing(true)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.to.line")
                                .font(.system(size: 10, weight: .semibold))
                            Text(L10n.t("恢复实时跟随", "Resume Follow"))
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(PiTaskTheme.accent, in: Capsule())
                        .shadow(color: Color.black.opacity(0.22), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: stream.id) {
            controller.switchStream(id: stream.id, filePath: stream.filePath)
            await controller.runTailLoop(streamId: stream.id, filePath: stream.filePath)
        }
        .task(id: filterText) {
            let trimmed = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != controller.currentFilterQuery else { return }
            if !trimmed.isEmpty {
                try? await Task.sleep(for: .milliseconds(150))
                if Task.isCancelled { return }
            }
            controller.setFilter(levelFilter: levelFilter, filterQuery: trimmed)
        }
        .onChange(of: levelFilter) { _, newLevel in
            controller.setFilter(
                levelFilter: newLevel,
                filterQuery: filterText.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    private func formatBytes(_ bytes: UInt64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024.0
        return String(format: "%.2f MB", mb)
    }

    private func levelFilterChip(_ target: LogLevelFilter, title: String, color: Color) -> some View {
        let isSelected = levelFilter == target
        return Button {
            levelFilter = target
        } label: {
            Text(title)
                .font(.system(size: 10, weight: isSelected ? .semibold : .medium, design: .monospaced))
                .foregroundStyle(isSelected ? color : .secondary)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isSelected ? color.opacity(0.14) : Color.primary.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(isSelected ? color.opacity(0.4) : PiTaskTheme.subtleBorder, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Incremental Log Console Controller

@Observable
@MainActor
fileprivate final class LogConsoleController {
    var fileSizeBytes: UInt64 = 0
    var lastModifiedAt: Date? = nil
    var isEmpty: Bool = true
    var isFollowing: Bool = true

    @ObservationIgnored weak var scrollView: NSScrollView?
    @ObservationIgnored weak var textView: NSTextView?
    @ObservationIgnored weak var coordinator: NativeLogTextView.Coordinator?

    @ObservationIgnored private(set) var currentLevelFilter: LogLevelFilter = .all
    @ObservationIgnored private(set) var currentFilterQuery: String = ""

    @ObservationIgnored private var activeStreamId: String = ""
    @ObservationIgnored private var activeFilePath: String = ""
    @ObservationIgnored private var streamGeneration: UInt64 = 0
    @ObservationIgnored private var filterGeneration: UInt64 = 0
    @ObservationIgnored private var currentOffset: UInt64? = nil

    @ObservationIgnored private var rawRingBuffer: String = ""
    @ObservationIgnored private var pendingPartialLine: String = ""
    @ObservationIgnored private var uncommittedTailUTF16Len: Int = 0
    @ObservationIgnored private var needsInitialAttachRender = false

    @ObservationIgnored private var immediatePollTask: Task<Void, Never>?
    @ObservationIgnored private var filterTask: Task<Void, Never>?

    private let maxDisplayUTF16Chars = 200_000
    private let trimTargetUTF16Chars = 160_000
    private let maxPartialLineChars = 8_192

    private enum PollResult: Sendable {
        case unchanged(fileSize: UInt64, modifiedAt: Date?)
        case updated(
            chunk: LogReadChunk,
            completeText: String,
            newPartial: String,
            completeRuns: [ParsedLogRun],
            partialRuns: [ParsedLogRun]
        )
    }

    func attach(scrollView: NSScrollView, textView: NSTextView, coordinator: NativeLogTextView.Coordinator) {
        self.scrollView = scrollView
        self.textView = textView
        self.coordinator = coordinator
        if needsInitialAttachRender {
            needsInitialAttachRender = false
            setFilter(levelFilter: currentLevelFilter, filterQuery: currentFilterQuery)
        }
    }

    func switchStream(id: String, filePath: String) {
        guard activeStreamId != id || activeFilePath != filePath else { return }
        immediatePollTask?.cancel()
        immediatePollTask = nil
        filterTask?.cancel()
        filterTask = nil

        activeStreamId = id
        activeFilePath = filePath
        streamGeneration &+= 1
        currentOffset = nil
        rawRingBuffer = ""
        pendingPartialLine = ""
        uncommittedTailUTF16Len = 0
        needsInitialAttachRender = false

        if fileSizeBytes != 0 { fileSizeBytes = 0 }
        if lastModifiedAt != nil { lastModifiedAt = nil }
        if !isEmpty { isEmpty = true }
        if !isFollowing { isFollowing = true }

        clearTextStorage()
    }

    func setFollowing(_ follow: Bool) {
        guard isFollowing != follow else { return }
        isFollowing = follow
        if follow {
            if let textView, textView.selectedRange().length > 0 {
                textView.setSelectedRange(NSRange(location: (textView.textStorage?.length ?? 0), length: 0))
            }
            scrollToBottomIfFollowing()
            triggerImmediatePoll()
        }
    }

    func clearBuffer() {
        filterTask?.cancel()
        filterTask = nil
        filterGeneration &+= 1
        rawRingBuffer = ""
        pendingPartialLine = ""
        uncommittedTailUTF16Len = 0
        needsInitialAttachRender = false
        clearTextStorage()
        if !isEmpty { isEmpty = true }
    }

    func reloadLatest() {
        immediatePollTask?.cancel()
        immediatePollTask = nil
        streamGeneration &+= 1
        currentOffset = nil
        rawRingBuffer = ""
        pendingPartialLine = ""
        uncommittedTailUTF16Len = 0
        if !isFollowing { isFollowing = true }
        triggerImmediatePoll()
    }

    func setFilter(levelFilter: LogLevelFilter, filterQuery: String) {
        let queryChanged = (currentLevelFilter != levelFilter || currentFilterQuery != filterQuery)
        currentLevelFilter = levelFilter
        currentFilterQuery = filterQuery
        filterTask?.cancel()
        filterGeneration &+= 1
        let targetStreamGen = streamGeneration
        let targetFilterGen = filterGeneration
        let committedSnapshot = rawRingBuffer
        let partialSnapshot = pendingPartialLine

        guard queryChanged || needsInitialAttachRender || (textView?.textStorage?.length == 0 && (!committedSnapshot.isEmpty || !partialSnapshot.isEmpty)) else {
            return
        }

        filterTask = Task { [weak self] in
            let (committedRuns, partialRuns) = await Task.detached(priority: .userInitiated) {
                let cRuns = LogChunkParser.parse(text: committedSnapshot, levelFilter: levelFilter, filterQuery: filterQuery)
                let pRuns = partialSnapshot.isEmpty
                    ? []
                    : LogChunkParser.parse(text: partialSnapshot, levelFilter: levelFilter, filterQuery: filterQuery)
                return (cRuns, pRuns)
            }.value

            guard !Task.isCancelled, let self else { return }
            guard self.streamGeneration == targetStreamGen, self.filterGeneration == targetFilterGen else { return }
            self.replaceTextStorage(completeRuns: committedRuns, partialRuns: partialRuns)
        }
    }

    func runTailLoop(streamId: String, filePath: String) async {
        _ = await pollOnce(expectedStreamId: streamId, filePath: filePath)
        while !Task.isCancelled {
            let activeRecently: Bool
            if let mod = lastModifiedAt, Date().timeIntervalSince(mod) < 5.0 {
                activeRecently = true
            } else {
                activeRecently = false
            }
            let sleepMs = activeRecently ? 250 : 1000
            do {
                try await Task.sleep(for: .milliseconds(sleepMs))
            } catch {
                break
            }
            if Task.isCancelled { break }
            let didUpdate = await pollOnce(expectedStreamId: streamId, filePath: filePath)
            _ = didUpdate
        }
    }

    private func triggerImmediatePoll() {
        immediatePollTask?.cancel()
        let sid = activeStreamId
        let path = activeFilePath
        guard !sid.isEmpty, !path.isEmpty else { return }
        immediatePollTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.pollOnce(expectedStreamId: sid, filePath: path)
        }
    }

    private func pollOnce(expectedStreamId: String, filePath: String) async -> Bool {
        guard activeStreamId == expectedStreamId else { return false }
        let targetStreamGen = streamGeneration
        let targetFilterGen = filterGeneration

        // When paused or selecting text, keep textStorage 100% frozen and only stat the file cheaply off main thread.
        let hasSelection = (textView?.selectedRange().length ?? 0) > 0
        if !isFollowing || hasSelection {
            let (size, mod) = await Task.detached(priority: .utility) {
                LogStreamStore.statFile(filePath: filePath)
            }.value
            guard streamGeneration == targetStreamGen, activeStreamId == expectedStreamId else { return false }
            if fileSizeBytes != size { fileSizeBytes = size }
            if lastModifiedAt != mod { lastModifiedAt = mod }
            return false
        }

        let offsetSnapshot = currentOffset
        let prevPartialSnapshot = pendingPartialLine
        let levelSnapshot = currentLevelFilter
        let querySnapshot = currentFilterQuery
        let maxPartial = maxPartialLineChars

        let result: PollResult = await Task.detached(priority: .utility) {
            let chunk = LogStreamStore.readIncremental(filePath: filePath, fromOffset: offsetSnapshot)
            if !chunk.resetBuffer && chunk.appendedText.isEmpty {
                return .unchanged(fileSize: chunk.fileSize, modifiedAt: chunk.modifiedAt)
            }
            let combined = chunk.resetBuffer ? chunk.appendedText : (prevPartialSnapshot + chunk.appendedText)
            let (completeText, newPartial) = LogChunkParser.splitCompleteAndPartial(combined, maxPartialChars: maxPartial)
            let completeRuns = completeText.isEmpty
                ? []
                : LogChunkParser.parse(text: completeText, levelFilter: levelSnapshot, filterQuery: querySnapshot)
            let partialRuns = newPartial.isEmpty
                ? []
                : LogChunkParser.parse(text: newPartial, levelFilter: levelSnapshot, filterQuery: querySnapshot)
            return .updated(
                chunk: chunk,
                completeText: completeText,
                newPartial: newPartial,
                completeRuns: completeRuns,
                partialRuns: partialRuns
            )
        }.value

        guard !Task.isCancelled, streamGeneration == targetStreamGen, activeStreamId == expectedStreamId else {
            return false
        }

        switch result {
        case let .unchanged(fileSize, modifiedAt):
            if fileSizeBytes != fileSize { fileSizeBytes = fileSize }
            if lastModifiedAt != modifiedAt { lastModifiedAt = modifiedAt }
            return false

        case let .updated(chunk, completeText, newPartial, completeRuns, partialRuns):
            // Drop stale parse result if filter changed while background read was in flight
            guard filterGeneration == targetFilterGen else {
                // Retry immediately with new filter settings
                triggerImmediatePoll()
                return false
            }

            currentOffset = chunk.newOffset
            if fileSizeBytes != chunk.fileSize { fileSizeBytes = chunk.fileSize }
            if lastModifiedAt != chunk.modifiedAt { lastModifiedAt = chunk.modifiedAt }

            if chunk.resetBuffer {
                rawRingBuffer = completeText
                pendingPartialLine = newPartial
                trimRawRingBufferIfNeeded()
                replaceTextStorage(completeRuns: completeRuns, partialRuns: partialRuns)
            } else {
                if !completeText.isEmpty {
                    rawRingBuffer.append(completeText)
                    trimRawRingBufferIfNeeded()
                }
                pendingPartialLine = newPartial
                appendToTextStorage(completeRuns: completeRuns, partialRuns: partialRuns)
            }

            let nowEmpty = rawRingBuffer.isEmpty && pendingPartialLine.isEmpty
            if isEmpty != nowEmpty { isEmpty = nowEmpty }
            return true
        }
    }

    private func trimRawRingBufferIfNeeded() {
        let count = rawRingBuffer.utf16.count
        guard count > maxDisplayUTF16Chars else { return }
        let overflow = count - trimTargetUTF16Chars
        let cutIdx = rawRingBuffer.utf16.index(rawRingBuffer.utf16.startIndex, offsetBy: overflow, limitedBy: rawRingBuffer.utf16.endIndex)
            ?? rawRingBuffer.endIndex
        let charIdx = cutIdx.samePosition(in: rawRingBuffer) ?? rawRingBuffer.endIndex
        if let nl = rawRingBuffer[charIdx...].firstIndex(of: "\n") {
            let afterNL = rawRingBuffer.index(after: nl)
            rawRingBuffer = String(rawRingBuffer[afterNL...])
        } else {
            rawRingBuffer = String(rawRingBuffer[charIdx...])
        }
    }

    private func clearTextStorage() {
        guard let textView, let storage = textView.textStorage else { return }
        coordinator?.isProgrammaticUpdate = true
        defer { coordinator?.isProgrammaticUpdate = false }
        if storage.length > 0 {
            storage.beginEditing()
            storage.deleteCharacters(in: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }
        coordinator?.hasPerformedInitialScroll = false
    }

    private func replaceTextStorage(completeRuns: [ParsedLogRun], partialRuns: [ParsedLogRun]) {
        guard let textView, let storage = textView.textStorage else {
            needsInitialAttachRender = true
            return
        }
        let committedAttr = LogAttributedBuilder.build(completeRuns)
        let partialAttr = LogAttributedBuilder.build(partialRuns)

        coordinator?.isProgrammaticUpdate = true
        storage.beginEditing()
        storage.setAttributedString(committedAttr)
        if partialAttr.length > 0 {
            storage.append(partialAttr)
        }
        storage.endEditing()
        uncommittedTailUTF16Len = partialAttr.length
        coordinator?.isProgrammaticUpdate = false

        scrollToBottomIfFollowing()
    }

    private func appendToTextStorage(completeRuns: [ParsedLogRun], partialRuns: [ParsedLogRun]) {
        guard let textView, let storage = textView.textStorage else {
            needsInitialAttachRender = true
            return
        }
        let committedAttr = LogAttributedBuilder.build(completeRuns)
        let partialAttr = LogAttributedBuilder.build(partialRuns)

        coordinator?.isProgrammaticUpdate = true
        storage.beginEditing()

        if uncommittedTailUTF16Len > 0, storage.length >= uncommittedTailUTF16Len {
            storage.deleteCharacters(in: NSRange(location: storage.length - uncommittedTailUTF16Len, length: uncommittedTailUTF16Len))
        }
        if committedAttr.length > 0 {
            storage.append(committedAttr)
        }
        if partialAttr.length > 0 {
            storage.append(partialAttr)
        }
        uncommittedTailUTF16Len = partialAttr.length

        // Hysteresis trim from head on a newline boundary inside committed prefix
        if storage.length > maxDisplayUTF16Chars {
            let committedLen = max(0, storage.length - uncommittedTailUTF16Len)
            let searchStart = max(0, storage.length - trimTargetUTF16Chars)
            if searchStart < committedLen {
                let searchRange = NSRange(location: searchStart, length: committedLen - searchStart)
                let nlRange = storage.mutableString.range(of: "\n", options: [], range: searchRange)
                let cutEnd = nlRange.location != NSNotFound ? (nlRange.location + 1) : searchStart
                if cutEnd > 0, cutEnd <= committedLen {
                    storage.deleteCharacters(in: NSRange(location: 0, length: cutEnd))
                }
            }
        }

        storage.endEditing()
        coordinator?.isProgrammaticUpdate = false

        scrollToBottomIfFollowing()
    }

    private func scrollToBottomIfFollowing() {
        guard isFollowing,
              let textView,
              textView.selectedRange().length == 0
        else { return }
        coordinator?.scrollToBottomFast()
    }
}

// MARK: - Pure-Swift Off-Main-Thread Log Parser

private enum LogSemanticLevel: Sendable {
    case error
    case warn
    case success
    case debug
    case header
    case normal
}

private enum LogRunColor: Sendable {
    case label
    case secondary
    case tertiary
    case accent
    case red
    case green
    case orange
    case blue
    case purple
    case teal
}

private enum LogRunBackground: Sendable {
    case none
    case errorTint
    case warnTint
}

private struct ParsedLogRun: Sendable {
    let text: String
    let color: LogRunColor
    let background: LogRunBackground
    let isBold: Bool
    let mutedPrefixUTF16Len: Int
    let queryMatchRanges: [NSRange]
}

private nonisolated enum LogChunkParser {
    static func splitCompleteAndPartial(_ text: String, maxPartialChars: Int) -> (complete: String, partial: String) {
        guard !text.isEmpty else { return ("", "") }
        if let lastNL = text.lastIndex(of: "\n") {
            let afterNL = text.index(after: lastNL)
            let complete = String(text[..<afterNL])
            let partial = afterNL < text.endIndex ? String(text[afterNL...]) : ""
            if partial.utf16.count > maxPartialChars {
                return (complete + partial, "")
            }
            return (complete, partial)
        } else {
            if text.utf16.count > maxPartialChars {
                return (text, "")
            }
            return ("", text)
        }
    }

    static func parse(text: String, levelFilter: LogLevelFilter, filterQuery: String) -> [ParsedLogRun] {
        guard !text.isEmpty else { return [] }
        let hasQuery = !filterQuery.isEmpty
        let lowerQuery = hasQuery ? filterQuery.lowercased() : ""
        let needsLevelFilter = levelFilter != .all

        var runs: [ParsedLogRun] = []
        runs.reserveCapacity(max(8, text.utf8.count / 96))

        var cursor = text.startIndex
        while cursor < text.endIndex {
            let lineEnd: String.Index
            let nextCursor: String.Index
            if let nl = text[cursor...].firstIndex(of: "\n") {
                lineEnd = nl
                nextCursor = text.index(after: nl)
            } else {
                lineEnd = text.endIndex
                nextCursor = text.endIndex
            }
            let rawLine = text[cursor..<lineEnd]
            let lineWithNewline = String(text[cursor..<nextCursor])
            cursor = nextCursor

            let hasANSI = rawLine.contains("\u{001B}[")
            if needsLevelFilter || hasQuery {
                let plain = hasANSI ? stripANSI(rawLine) : String(rawLine)
                if needsLevelFilter {
                    let level = classifyPlainLine(plain)
                    switch levelFilter {
                    case .all:
                        break
                    case .warnOrError:
                        guard level == .error || level == .warn else { continue }
                    case .errorOnly:
                        guard level == .error else { continue }
                    }
                }
                if hasQuery, !plain.lowercased().contains(lowerQuery) {
                    continue
                }
            }

            if hasANSI {
                parseANSILine(lineWithNewline, query: filterQuery, into: &runs)
            } else {
                parseSemanticLine(lineWithNewline, rawLine: rawLine, query: filterQuery, into: &runs)
            }
        }
        return runs
    }

    private static func parseSemanticLine(
        _ lineWithNewline: String,
        rawLine: Substring,
        query: String,
        into runs: inout [ParsedLogRun]
    ) {
        let level = classifyPlainLine(rawLine)
        let color: LogRunColor
        let bg: LogRunBackground
        let isBold: Bool

        switch level {
        case .error:
            color = .red
            bg = .errorTint
            isBold = false
        case .warn:
            color = .orange
            bg = .warnTint
            isBold = false
        case .success:
            color = .green
            bg = .none
            isBold = false
        case .debug:
            color = .secondary
            bg = .none
            isBold = false
        case .header:
            color = .accent
            bg = .none
            isBold = true
        case .normal:
            color = .label
            bg = .none
            isBold = false
        }

        let mutedLen: Int
        if level == .normal || level == .debug || level == .success {
            mutedLen = detectLeadingTimestampUTF16Length(rawLine)
        } else {
            mutedLen = 0
        }

        let matches = query.isEmpty ? [] : findQueryRanges(in: lineWithNewline, query: query)
        runs.append(ParsedLogRun(
            text: lineWithNewline,
            color: color,
            background: bg,
            isBold: isBold,
            mutedPrefixUTF16Len: mutedLen,
            queryMatchRanges: matches
        ))
    }

    private static func parseANSILine(_ line: String, query: String, into runs: inout [ParsedLogRun]) {
        let bytes = Array(line.utf8)
        let count = bytes.count
        var cursor = 0
        var segmentStart = 0
        var currentColor: LogRunColor = .label
        var isBold = false

        while cursor < count {
            if bytes[cursor] == 0x1B, cursor + 1 < count, bytes[cursor + 1] == 0x5B { // ESC [
                var scan = cursor + 2
                var valid = true
                while scan < count {
                    let b = bytes[scan]
                    if b == 0x6D { // 'm'
                        break
                    }
                    if !((b >= 0x30 && b <= 0x39) || b == 0x3B) {
                        valid = false
                        break
                    }
                    scan += 1
                }
                if valid, scan < count, bytes[scan] == 0x6D {
                    if cursor > segmentStart {
                        let seg = String(decoding: bytes[segmentStart..<cursor], as: UTF8.self)
                        let matches = query.isEmpty ? [] : findQueryRanges(in: seg, query: query)
                        runs.append(ParsedLogRun(
                            text: seg,
                            color: currentColor,
                            background: .none,
                            isBold: isBold,
                            mutedPrefixUTF16Len: 0,
                            queryMatchRanges: matches
                        ))
                    }
                    applySGRCodes(bytes[(cursor + 2)..<scan], color: &currentColor, isBold: &isBold)
                    cursor = scan + 1
                    segmentStart = cursor
                    continue
                }
            }
            cursor += 1
        }

        if segmentStart < count {
            let tail = String(decoding: bytes[segmentStart..<count], as: UTF8.self)
            let matches = query.isEmpty ? [] : findQueryRanges(in: tail, query: query)
            runs.append(ParsedLogRun(
                text: tail,
                color: currentColor,
                background: .none,
                isBold: isBold,
                mutedPrefixUTF16Len: 0,
                queryMatchRanges: matches
            ))
        }
    }

    private static func applySGRCodes(_ codeBytes: ArraySlice<UInt8>, color: inout LogRunColor, isBold: inout Bool) {
        if codeBytes.isEmpty {
            color = .label
            isBold = false
            return
        }
        var value = 0
        var hasDigit = false
        let flush: (Int, inout LogRunColor, inout Bool) -> Void = { code, color, isBold in
            switch code {
            case 0:
                color = .label
                isBold = false
            case 1:
                isBold = true
            case 2:
                color = .secondary
            case 22:
                isBold = false
            case 30, 90: color = .secondary
            case 31, 91: color = .red
            case 32, 92: color = .green
            case 33, 93: color = .orange
            case 34, 94: color = .blue
            case 35, 95: color = .purple
            case 36, 96: color = .teal
            case 37, 97, 39: color = .label
            default: break
            }
        }
        for b in codeBytes {
            if b == 0x3B { // ';'
                flush(hasDigit ? value : 0, &color, &isBold)
                value = 0
                hasDigit = false
            } else if b >= 0x30 && b <= 0x39 {
                value = value * 10 + Int(b - 0x30)
                hasDigit = true
            }
        }
        if hasDigit {
            flush(value, &color, &isBold)
        }
    }

    private static func stripANSI(_ raw: Substring) -> String {
        let bytes = Array(raw.utf8)
        let count = bytes.count
        var out: [UInt8] = []
        out.reserveCapacity(count)
        var i = 0
        while i < count {
            if bytes[i] == 0x1B, i + 1 < count, bytes[i + 1] == 0x5B {
                var scan = i + 2
                var valid = true
                while scan < count {
                    let b = bytes[scan]
                    if b == 0x6D { break }
                    if !((b >= 0x30 && b <= 0x39) || b == 0x3B) {
                        valid = false
                        break
                    }
                    scan += 1
                }
                if valid, scan < count, bytes[scan] == 0x6D {
                    i = scan + 1
                    continue
                }
            }
            out.append(bytes[i])
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func classifyPlainLine<S: StringProtocol>(_ rawLine: S) -> LogSemanticLevel {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .normal }
        if trimmed.hasPrefix("==>") || trimmed.hasPrefix("---") || trimmed.hasPrefix("===") {
            return .header
        }
        let lower = trimmed.lowercased()
        if lower.contains("fatal") || lower.contains("panic") || lower.contains("traceback")
            || lower.contains("exception") || lower.contains("[err]") || lower.contains("[error]")
            || lower.contains("error:") || lower.contains(" error ") || lower.hasPrefix("error")
            || lower.contains("failed") || trimmed.contains("✘") || trimmed.contains("✗")
        {
            return .error
        }
        if lower.contains("[warn]") || lower.contains("[warning]") || lower.contains("warning:")
            || lower.contains(" warn ") || lower.hasPrefix("warn") || trimmed.contains("⚠")
        {
            return .warn
        }
        if lower.contains("[ok]") || lower.contains("success") || lower.contains("passed")
            || lower.contains("completed") || trimmed.contains("✔") || trimmed.contains("✓")
        {
            return .success
        }
        if lower.contains("[debug]") || lower.contains(" debug ") || lower.contains("[trace]") || lower.hasPrefix("debug") {
            return .debug
        }
        return .normal
    }

    /// Pure-ASCII byte scan for leading `[?YYYY-MM-DD[T ]HH:MM:SS(.fff)?(Z|[+-]HH:?MM)?]?` or `[?HH:MM:SS(.fff)?]?`.
    /// Returns UTF-16 length of the timestamp prefix (same as ASCII byte count).
    private static func detectLeadingTimestampUTF16Length(_ line: Substring) -> Int {
        let bytes = Array(line.utf8.prefix(40))
        let count = bytes.count
        guard count >= 8 else { return 0 }

        var i = 0
        let hasBracket = (bytes[0] == 0x5B) // '['
        if hasBracket { i += 1 }

        func isDigit(_ idx: Int) -> Bool {
            idx < count && bytes[idx] >= 0x30 && bytes[idx] <= 0x39
        }
        func isByte(_ idx: Int, _ target: UInt8) -> Bool {
            idx < count && bytes[idx] == target
        }

        // Optional YYYY-MM-DD[T ]
        if isDigit(i), isDigit(i + 1), isDigit(i + 2), isDigit(i + 3),
           isByte(i + 4, 0x2D),
           isDigit(i + 5), isDigit(i + 6),
           isByte(i + 7, 0x2D),
           isDigit(i + 8), isDigit(i + 9),
           (isByte(i + 10, 0x54) || isByte(i + 10, 0x20))
        {
            i += 11
        }

        // Required HH:MM:SS
        guard isDigit(i), isDigit(i + 1),
              isByte(i + 2, 0x3A),
              isDigit(i + 3), isDigit(i + 4),
              isByte(i + 5, 0x3A),
              isDigit(i + 6), isDigit(i + 7)
        else { return 0 }
        i += 8

        // Optional .\d+
        if isByte(i, 0x2E), isDigit(i + 1) {
            i += 1
            while isDigit(i) { i += 1 }
        }

        // Optional timezone: Z or [+-]HH:?MM
        if isByte(i, 0x5A) {
            i += 1
        } else if (isByte(i, 0x2B) || isByte(i, 0x2D)), isDigit(i + 1), isDigit(i + 2) {
            if isByte(i + 3, 0x3A), isDigit(i + 4), isDigit(i + 5) {
                i += 6
            } else if isDigit(i + 3), isDigit(i + 4) {
                i += 5
            }
        }

        if hasBracket {
            if isByte(i, 0x5D) { // ']'
                i += 1
            } else {
                return 0
            }
        }
        return i
    }

    private static func findQueryRanges(in text: String, query: String) -> [NSRange] {
        let ns = text as NSString
        let fullLength = ns.length
        var ranges: [NSRange] = []
        var searchRange = NSRange(location: 0, length: fullLength)
        while searchRange.location < fullLength {
            let found = ns.range(of: query, options: [.caseInsensitive], range: searchRange)
            if found.location == NSNotFound { break }
            ranges.append(found)
            let nextLoc = found.location + max(1, found.length)
            searchRange = NSRange(location: nextLoc, length: fullLength - nextLoc)
        }
        return ranges
    }
}

// MARK: - Main-Thread Attributed String Builder (Fast Cached Fonts & Colors)

@MainActor
private enum LogAttributedBuilder {
    private static let baseFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private static let boldFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    private static let paragraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3.5
        return style
    }()
    private static let errorTint = NSColor.systemRed.withAlphaComponent(0.07)
    private static let warnTint = NSColor.systemOrange.withAlphaComponent(0.06)
    private static let highlightBg = NSColor.systemYellow.withAlphaComponent(0.32)

    static func build(_ runs: [ParsedLogRun]) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        guard !runs.isEmpty else { return result }

        for run in runs {
            var attrs: [NSAttributedString.Key: Any] = [
                .font: run.isBold ? boldFont : baseFont,
                .foregroundColor: resolveColor(run.color),
                .paragraphStyle: paragraphStyle,
            ]
            switch run.background {
            case .none: break
            case .errorTint: attrs[.backgroundColor] = errorTint
            case .warnTint: attrs[.backgroundColor] = warnTint
            }

            let chunk = NSMutableAttributedString(string: run.text, attributes: attrs)
            if run.mutedPrefixUTF16Len > 0, run.mutedPrefixUTF16Len <= chunk.length {
                chunk.addAttribute(
                    .foregroundColor,
                    value: NSColor.tertiaryLabelColor,
                    range: NSRange(location: 0, length: run.mutedPrefixUTF16Len)
                )
            }
            if !run.queryMatchRanges.isEmpty {
                for r in run.queryMatchRanges {
                    if r.location + r.length <= chunk.length {
                        chunk.addAttribute(.backgroundColor, value: highlightBg, range: r)
                    }
                }
            }
            result.append(chunk)
        }
        return result
    }

    private static func resolveColor(_ color: LogRunColor) -> NSColor {
        switch color {
        case .label: return .labelColor
        case .secondary: return .secondaryLabelColor
        case .tertiary: return .tertiaryLabelColor
        case .accent: return .controlAccentColor
        case .red: return .systemRed
        case .green: return .systemGreen
        case .orange: return .systemOrange
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .teal: return .systemTeal
        }
    }
}

// MARK: - Native AppKit NSTextView (Reusable, Non-Contiguous Layout, Tail-Only Scroll)

fileprivate struct NativeLogTextView: NSViewRepresentable {
    let controller: LogConsoleController
    let wrapLines: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = !wrapLines
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = NSColor.labelColor
        textView.backgroundColor = NSColor.clear
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.autoresizingMask = [.width]
        textView.layoutManager?.allowsNonContiguousLayout = true

        if let container = textView.textContainer {
            container.widthTracksTextView = wrapLines
            container.containerSize = NSSize(
                width: wrapLines ? 0 : CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
        }
        textView.isHorizontallyResizable = !wrapLines
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        scrollView.documentView = textView
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true

        context.coordinator.attach(scrollView: scrollView, textView: textView)
        controller.attach(scrollView: scrollView, textView: textView, coordinator: context.coordinator)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        context.coordinator.controller = controller
        context.coordinator.wrapLines = wrapLines

        scrollView.hasHorizontalScroller = !wrapLines
        if let container = textView.textContainer, container.widthTracksTextView != wrapLines {
            container.widthTracksTextView = wrapLines
            textView.isHorizontallyResizable = !wrapLines
            let targetWidth = max(200, scrollView.contentSize.width - textView.textContainerInset.width * 2)
            container.containerSize = NSSize(
                width: wrapLines ? targetWidth : CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var controller: LogConsoleController?
        var wrapLines: Bool = true
        var isProgrammaticUpdate = false
        var hasPerformedInitialScroll = false
        private weak var scrollView: NSScrollView?
        private weak var textView: NSTextView?
        nonisolated(unsafe) private var boundsObserver: NSObjectProtocol?
        nonisolated(unsafe) private var clipFrameObserver: NSObjectProtocol?

        init(controller: LogConsoleController) {
            self.controller = controller
        }

        deinit {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
            if let clipFrameObserver {
                NotificationCenter.default.removeObserver(clipFrameObserver)
            }
        }

        func attach(scrollView: NSScrollView, textView: NSTextView) {
            self.scrollView = scrollView
            self.textView = textView
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
            if let clipFrameObserver { NotificationCenter.default.removeObserver(clipFrameObserver) }

            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleUserScroll()
                }
            }

            clipFrameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleClipFrameChanged()
                }
            }
        }

        /// Tail-only layout + scroll: avoids forcing full-document layout passes on AppKit's main thread.
        func scrollToBottomFast() {
            guard let scrollView, let textView, let container = textView.textContainer else { return }
            isProgrammaticUpdate = true
            defer { isProgrammaticUpdate = false }

            let clipSize = scrollView.contentView.bounds.size
            if wrapLines, clipSize.width > 1 {
                if abs(textView.frame.width - clipSize.width) > 0.5 {
                    textView.setFrameSize(NSSize(width: clipSize.width, height: textView.frame.height))
                }
                let insetWidth = textView.textContainerInset.width * 2
                let targetContainerWidth = max(1, clipSize.width - insetWidth)
                if abs(container.containerSize.width - targetContainerWidth) > 0.5 {
                    container.containerSize = NSSize(width: targetContainerWidth, height: CGFloat.greatestFiniteMagnitude)
                }
            }

            let totalLen = textView.textStorage?.length ?? 0
            if let lm = textView.layoutManager, totalLen > 0 {
                let tailLen = min(4096, totalLen)
                let tailStart = totalLen - tailLen
                lm.ensureGlyphs(forCharacterRange: NSRange(location: tailStart, length: tailLen))
            }
            textView.scrollRangeToVisible(NSRange(location: totalLen, length: 0))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            hasPerformedInitialScroll = true
        }

        private func handleClipFrameChanged() {
            guard !isProgrammaticUpdate,
                  controller?.isFollowing == true,
                  let textView,
                  textView.selectedRange().length == 0
            else { return }
            scrollToBottomFast()
        }

        private func handleUserScroll() {
            guard !isProgrammaticUpdate,
                  hasPerformedInitialScroll,
                  let controller,
                  controller.isFollowing,
                  let scrollView,
                  let textView,
                  scrollView.window != nil
            else { return }

            let visibleRect = scrollView.contentView.bounds
            guard visibleRect.height > 1 else { return }
            let docHeight = textView.bounds.height
            let distanceFromBottom = docHeight - (visibleRect.origin.y + visibleRect.height)

            if distanceFromBottom > 28 {
                controller.isFollowing = false
            }
        }
    }
}

// MARK: - Helpers

private func logStatusColor(_ stream: LogStreamRecord) -> Color {
    if stream.status == .active {
        return stream.isProcessAlive ? PiTaskTheme.okColor : PiTaskTheme.accent
    }
    switch stream.status {
    case .active: return PiTaskTheme.okColor
    case .finished: return PiTaskTheme.infoColor
    case .failed: return PiTaskTheme.errorColor
    case .archived: return .secondary
    }
}

private func logStatusLabel(_ stream: LogStreamRecord) -> String {
    switch stream.status {
    case .active:
        return stream.isProcessAlive ? L10n.t("运行中", "Running") : L10n.t("活跃", "Active")
    case .finished:
        return L10n.t("已完成", "Finished")
    case .failed:
        return L10n.t("已失败", "Failed")
    case .archived:
        return L10n.t("已归档", "Archived")
    }
}

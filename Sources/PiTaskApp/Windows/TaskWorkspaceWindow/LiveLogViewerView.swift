import AppKit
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

    private var streams: [LogStreamRecord] {
        appState.logStreams(for: taskId, includeArchived: showArchived)
    }

    private var selectedStream: LogStreamRecord? {
        if let selectedLogId, let match = streams.first(where: { $0.id == selectedLogId }) {
            return match
        }
        return streams.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Stream selector + actions bar
            HStack(spacing: 6) {
                if !streams.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(streams) { stream in
                                let isSelected = selectedStream?.id == stream.id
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

            if let stream = selectedStream {
                LiveLogStreamConsoleView(
                    appState: appState,
                    stream: stream,
                    compactHeader: true,
                    onJumpToTask: nil
                )
                .id(stream.id)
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

    private var filteredStreams: [LogStreamRecord] {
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

    private var selectedStream: LogStreamRecord? {
        if let selectedLogId, let match = filteredStreams.first(where: { $0.id == selectedLogId }) {
            return match
        }
        return filteredStreams.first
    }

    var body: some View {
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

                if filteredStreams.isEmpty {
                    PiTaskEmptyState(
                        icon: "terminal.fill",
                        title: L10n.t("暂无输出流", "No Output Streams"),
                        subtitle: L10n.t("当 AI 或你在任意任务中申请输出端口后，将在此集中实时监控。", "Output streams allocated in any task appear here for live monitoring."),
                        accent: PiTaskModuleAccent.task.color
                    )
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(filteredStreams) { stream in
                                let isSelected = selectedStream?.id == stream.id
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
                                            Text(taskTitle(for: stream.taskId))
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
            if let stream = selectedStream {
                LiveLogStreamConsoleView(
                    appState: appState,
                    stream: stream,
                    compactHeader: false,
                    onJumpToTask: { onOpenTask(stream.taskId) }
                )
                .id(stream.id)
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

    private func taskTitle(for taskId: String) -> String {
        appState.allTasks.first(where: { $0.id == taskId })?.title ?? taskId
    }
}

// MARK: - Live Log Console (Incremental Tail + Pause-to-Copy + Filter)

private enum LogLevelFilter: String, CaseIterable, Identifiable {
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

    @State private var rawBuffer: String = ""
    @State private var currentOffset: UInt64? = nil
    @State private var fileSizeBytes: UInt64 = 0
    @State private var lastModifiedAt: Date? = nil
    @State private var isFollowing: Bool = true
    @State private var filterText: String = ""
    @State private var levelFilter: LogLevelFilter = .all
    @State private var wrapLines: Bool = true
    @State private var copiedPath: Bool = false
    @State private var pollTick: Int = 0

    private let maxBufferChars = 520_000

    private var isActivelyWriting: Bool {
        if stream.isProcessAlive { return true }
        if let mod = lastModifiedAt, Date().timeIntervalSince(mod) < 5.0 {
            return true
        }
        return false
    }

    private var displayedText: String {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty || levelFilter != .all else { return rawBuffer }
        let lower = q.lowercased()
        let matched = rawBuffer
            .components(separatedBy: "\n")
            .filter { line in
                if levelFilter != .all {
                    let level = LogTextHighlighter.classifyLine(line)
                    switch levelFilter {
                    case .all: break
                    case .warnOrError:
                        guard level == .error || level == .warn else { return false }
                    case .errorOnly:
                        guard level == .error else { return false }
                    }
                }
                if !lower.isEmpty {
                    return line.lowercased().contains(lower)
                }
                return true
            }
        return matched.joined(separator: "\n")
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

                    Text(formatBytes(fileSizeBytes))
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
                        isFollowing.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isFollowing ? "pause.fill" : "play.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(isFollowing ? L10n.t("跟随中", "Following") : L10n.t("已暂停 · 回到底部", "Paused · Follow"))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(isFollowing ? PiTaskTheme.okColor : PiTaskTheme.warnColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill((isFollowing ? PiTaskTheme.okColor : PiTaskTheme.warnColor).opacity(0.14))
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
                        rawBuffer = ""
                    } label: {
                        Image(systemName: "eraser")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("清空当前屏幕显示（不删除原文件）", "Clear screen buffer (keeps file intact)"))

                    Menu {
                        Button(L10n.t("重新加载最新尾部输出", "Reload Latest Output")) {
                            currentOffset = nil
                            pollLogFile()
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

            // Native high-performance streaming log viewport
            ZStack(alignment: .bottomTrailing) {
                if rawBuffer.isEmpty && fileSizeBytes == 0 {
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
                } else {
                    NativeLogTextView(
                        text: displayedText,
                        highlightQuery: filterText.trimmingCharacters(in: .whitespacesAndNewlines),
                        isFollowing: $isFollowing,
                        wrapLines: wrapLines
                    )
                }

                if !isFollowing && !rawBuffer.isEmpty {
                    Button {
                        isFollowing = true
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
            currentOffset = nil
            pollLogFile()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { break }
                pollLogFile()
            }
        }
    }

    private func pollLogFile() {
        let chunk = LogStreamStore.readIncremental(filePath: stream.filePath, fromOffset: currentOffset)
        fileSizeBytes = chunk.fileSize
        lastModifiedAt = chunk.modifiedAt
        currentOffset = chunk.newOffset

        if chunk.resetBuffer {
            rawBuffer = chunk.appendedText
        } else if !chunk.appendedText.isEmpty {
            rawBuffer.append(chunk.appendedText)
            if rawBuffer.count > maxBufferChars {
                let overflow = rawBuffer.count - maxBufferChars
                let cutIdx = rawBuffer.index(rawBuffer.startIndex, offsetBy: overflow)
                if let nl = rawBuffer[cutIdx...].firstIndex(of: "\n") {
                    rawBuffer = String(rawBuffer[rawBuffer.index(after: nl)...])
                } else {
                    rawBuffer = String(rawBuffer[cutIdx...])
                }
            }
        }
        pollTick &+= 1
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

// MARK: - ANSI + Semantic Log Highlighter

private enum LogSemanticLevel {
    case error
    case warn
    case success
    case debug
    case header
    case normal
}

@MainActor
private enum LogTextHighlighter {
    private static let baseFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private static let boldFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    private static let paragraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3.5
        return style
    }()

    private static let timestampRegex = try? NSRegularExpression(
        pattern: #"^(\[?\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?\]?|\[?\d{2}:\d{2}:\d{2}(?:\.\d+)?\]?)"#
    )
    private static let ansiRegex = try? NSRegularExpression(pattern: #"\u{001B}\[([0-9;]*)m"#)

    static func classifyLine(_ rawLine: String) -> LogSemanticLevel {
        let stripped = stripANSI(rawLine)
        let trimmed = stripped.trimmingCharacters(in: .whitespaces)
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

    static func stripANSI(_ text: String) -> String {
        guard text.contains("\u{001B}["), let ansiRegex else { return text }
        let ns = text as NSString
        return ansiRegex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }

    static func highlight(_ text: String, query: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)

        for (idx, lineSub) in lines.enumerated() {
            let lineStr = String(lineSub)
            let suffix = idx < lines.count - 1 ? "\n" : ""

            if lineStr.contains("\u{001B}[") {
                result.append(renderANSILine(lineStr + suffix))
            } else {
                result.append(renderSemanticLine(lineStr + suffix))
            }
        }

        if !query.isEmpty {
            let fullString = result.string as NSString
            var searchRange = NSRange(location: 0, length: fullString.length)
            let highlightBg = NSColor.systemYellow.withAlphaComponent(0.32)
            while searchRange.location < fullString.length {
                let found = fullString.range(of: query, options: [.caseInsensitive], range: searchRange)
                if found.location == NSNotFound { break }
                result.addAttribute(.backgroundColor, value: highlightBg, range: found)
                let nextLoc = found.location + max(1, found.length)
                searchRange = NSRange(location: nextLoc, length: fullString.length - nextLoc)
            }
        }

        return result
    }

    private static func renderSemanticLine(_ line: String) -> NSAttributedString {
        let level = classifyLine(line)
        let fg: NSColor
        var bg: NSColor? = nil
        var font = baseFont

        switch level {
        case .error:
            fg = NSColor.systemRed
            bg = NSColor.systemRed.withAlphaComponent(0.07)
        case .warn:
            fg = NSColor.systemOrange
            bg = NSColor.systemOrange.withAlphaComponent(0.06)
        case .success:
            fg = NSColor.systemGreen
        case .debug:
            fg = NSColor.secondaryLabelColor
        case .header:
            fg = NSColor.controlAccentColor
            font = boldFont
        case .normal:
            fg = NSColor.labelColor
        }

        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: fg,
            .paragraphStyle: paragraphStyle,
        ]
        if let bg { attrs[.backgroundColor] = bg }
        let attr = NSMutableAttributedString(string: line, attributes: attrs)

        // Mute leading timestamp for cleaner scanning
        if level == .normal || level == .debug || level == .success,
           let tsRegex = timestampRegex
        {
            let ns = line as NSString
            if let match = tsRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                attr.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: match.range)
            }
        }
        return attr
    }

    private static func renderANSILine(_ line: String) -> NSAttributedString {
        guard let ansiRegex else { return renderSemanticLine(line) }
        let ns = line as NSString
        let matches = ansiRegex.matches(in: line, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return renderSemanticLine(line) }

        let output = NSMutableAttributedString()
        var currentColor = NSColor.labelColor
        var isBold = false
        var cursor = 0

        for match in matches {
            if match.range.location > cursor {
                let segment = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                output.append(NSAttributedString(string: segment, attributes: [
                    .font: isBold ? boldFont : baseFont,
                    .foregroundColor: currentColor,
                    .paragraphStyle: paragraphStyle,
                ]))
            }
            let codeStr = ns.substring(with: match.range(at: 1))
            let codes = codeStr.split(separator: ";").compactMap { Int($0) }
            if codes.isEmpty {
                currentColor = NSColor.labelColor
                isBold = false
            } else {
                for code in codes {
                    switch code {
                    case 0:
                        currentColor = NSColor.labelColor
                        isBold = false
                    case 1:
                        isBold = true
                    case 2:
                        currentColor = NSColor.secondaryLabelColor
                    case 22:
                        isBold = false
                    case 30, 90: currentColor = NSColor.secondaryLabelColor
                    case 31, 91: currentColor = NSColor.systemRed
                    case 32, 92: currentColor = NSColor.systemGreen
                    case 33, 93: currentColor = NSColor.systemOrange
                    case 34, 94: currentColor = NSColor.systemBlue
                    case 35, 95: currentColor = NSColor.systemPurple
                    case 36, 96: currentColor = NSColor.systemTeal
                    case 37, 97, 39: currentColor = NSColor.labelColor
                    default: break
                    }
                }
            }
            cursor = match.range.location + match.range.length
        }

        if cursor < ns.length {
            let tail = ns.substring(from: cursor)
            output.append(NSAttributedString(string: tail, attributes: [
                .font: isBold ? boldFont : baseFont,
                .foregroundColor: currentColor,
                .paragraphStyle: paragraphStyle,
            ]))
        }
        return output
    }
}

// MARK: - Native AppKit NSTextView for Smooth Tailing & Effortless ID Selection/Copy

private struct NativeLogTextView: NSViewRepresentable {
    let text: String
    let highlightQuery: String
    @Binding var isFollowing: Bool
    let wrapLines: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isFollowing: $isFollowing)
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
        textView.postsFrameChangedNotifications = true

        context.coordinator.attach(scrollView: scrollView, textView: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        context.coordinator.isFollowingBinding = $isFollowing
        context.coordinator.wrapLines = wrapLines

        scrollView.hasHorizontalScroller = !wrapLines
        if let container = textView.textContainer {
            if container.widthTracksTextView != wrapLines {
                container.widthTracksTextView = wrapLines
                textView.isHorizontallyResizable = !wrapLines
                let targetWidth = max(200, scrollView.contentSize.width - textView.textContainerInset.width * 2)
                container.containerSize = NSSize(
                    width: wrapLines ? targetWidth : CGFloat.greatestFiniteMagnitude,
                    height: CGFloat.greatestFiniteMagnitude
                )
            }
        }

        let needsRender = context.coordinator.lastRenderedText != text
            || context.coordinator.lastRenderedQuery != highlightQuery
        if needsRender {
            let savedSelection = textView.selectedRange()
            let savedOrigin = scrollView.contentView.bounds.origin

            context.coordinator.isProgrammaticUpdate = true
            context.coordinator.lastRenderedText = text
            context.coordinator.lastRenderedQuery = highlightQuery
            let attributed = LogTextHighlighter.highlight(text, query: highlightQuery)
            textView.textStorage?.setAttributedString(attributed)

            if !isFollowing || savedSelection.length > 0 {
                // Preserve exact scroll position and text selection when paused or selecting an ID
                let maxLoc = (textView.string as NSString).length
                if savedSelection.length > 0, savedSelection.location + savedSelection.length <= maxLoc {
                    textView.setSelectedRange(savedSelection)
                }
                scrollView.contentView.scroll(to: savedOrigin)
                scrollView.reflectScrolledClipView(scrollView.contentView)
                context.coordinator.isProgrammaticUpdate = false
            } else {
                context.coordinator.scrollToBottomNowAndAfterLayout()
            }
        } else if isFollowing, textView.selectedRange().length == 0 {
            if !context.coordinator.hasPerformedInitialScroll || !context.coordinator.isAtBottom() {
                context.coordinator.scrollToBottomNowAndAfterLayout()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var isFollowingBinding: Binding<Bool>
        var wrapLines: Bool = true
        var isProgrammaticUpdate = false
        var hasPerformedInitialScroll = false
        var lastRenderedText: String = ""
        var lastRenderedQuery: String = ""
        private weak var scrollView: NSScrollView?
        private weak var textView: NSTextView?
        nonisolated(unsafe) private var boundsObserver: NSObjectProtocol?
        nonisolated(unsafe) private var clipFrameObserver: NSObjectProtocol?
        nonisolated(unsafe) private var docFrameObserver: NSObjectProtocol?

        init(isFollowing: Binding<Bool>) {
            self.isFollowingBinding = isFollowing
        }

        deinit {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
            if let clipFrameObserver {
                NotificationCenter.default.removeObserver(clipFrameObserver)
            }
            if let docFrameObserver {
                NotificationCenter.default.removeObserver(docFrameObserver)
            }
        }

        func attach(scrollView: NSScrollView, textView: NSTextView) {
            self.scrollView = scrollView
            self.textView = textView
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
            if let clipFrameObserver { NotificationCenter.default.removeObserver(clipFrameObserver) }
            if let docFrameObserver { NotificationCenter.default.removeObserver(docFrameObserver) }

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
                    self?.handleLayoutFrameChanged()
                }
            }

            docFrameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: textView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleLayoutFrameChanged()
                }
            }
        }

        func isAtBottom(tolerance: CGFloat = 12) -> Bool {
            guard let scrollView, let textView else { return true }
            let visibleRect = scrollView.contentView.bounds
            guard visibleRect.height > 1 else { return false }
            let docHeight = resolvedDocumentHeight(textView: textView)
            return docHeight - (visibleRect.origin.y + visibleRect.height) <= tolerance
        }

        func scrollToBottomNowAndAfterLayout() {
            scrollToBottom()
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.isFollowingBinding.wrappedValue,
                      let textView = self.textView,
                      textView.selectedRange().length == 0
                else { return }
                self.scrollToBottom()
            }
        }

        func scrollToBottom() {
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

            textView.layoutManager?.ensureLayout(for: container)
            let docHeight = resolvedDocumentHeight(textView: textView)
            if docHeight > textView.frame.height {
                textView.setFrameSize(NSSize(width: max(textView.frame.width, clipSize.width), height: docHeight))
            }

            let visibleHeight = scrollView.contentView.bounds.height
            guard visibleHeight > 1 else { return }
            let targetY = max(0, docHeight - visibleHeight)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            hasPerformedInitialScroll = true
        }

        private func resolvedDocumentHeight(textView: NSTextView) -> CGFloat {
            if let lm = textView.layoutManager, let container = textView.textContainer {
                let used = lm.usedRect(for: container).height + textView.textContainerInset.height * 2
                return max(textView.bounds.height, used)
            }
            return textView.bounds.height
        }

        private func handleLayoutFrameChanged() {
            guard !isProgrammaticUpdate,
                  isFollowingBinding.wrappedValue,
                  let textView,
                  textView.selectedRange().length == 0
            else { return }
            scrollToBottom()
        }

        private func handleUserScroll() {
            guard !isProgrammaticUpdate,
                  hasPerformedInitialScroll,
                  let scrollView,
                  let textView,
                  scrollView.window != nil
            else { return }

            let visibleRect = scrollView.contentView.bounds
            guard visibleRect.height > 1 else { return }
            let docHeight = resolvedDocumentHeight(textView: textView)
            let distanceFromBottom = docHeight - (visibleRect.origin.y + visibleRect.height)

            if distanceFromBottom > 28 {
                if isFollowingBinding.wrappedValue {
                    isFollowingBinding.wrappedValue = false
                }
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

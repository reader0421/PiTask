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
        guard !q.isEmpty else { return rawBuffer }
        let lower = q.lowercased()
        let matched = rawBuffer
            .components(separatedBy: "\n")
            .filter { $0.lowercased().contains(lower) }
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
                        .frame(minWidth: 110, maxWidth: 220)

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
}

// MARK: - Native AppKit NSTextView for Smooth Tailing & Effortless ID Selection/Copy

private struct NativeLogTextView: NSViewRepresentable {
    let text: String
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
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        textView.textColor = NSColor.labelColor
        textView.backgroundColor = NSColor.clear
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 10, height: 10)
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

        let currentString = textView.string
        let textChanged = currentString != text
        if textChanged {
            let savedSelection = textView.selectedRange()
            let savedOrigin = scrollView.contentView.bounds.origin

            context.coordinator.isProgrammaticUpdate = true
            textView.string = text

            if !isFollowing || savedSelection.length > 0 {
                // Preserve exact scroll position and text selection when paused or selecting an ID
                let maxLoc = (text as NSString).length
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

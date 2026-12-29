import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI
import UniformTypeIdentifiers

private struct ScrollBottomState: Equatable {
    let offset: CGFloat
    let bottom: CGFloat
    let contentHeight: CGFloat
    let containerHeight: CGFloat
    let visibleMinY: CGFloat
    let visibleMaxY: CGFloat
    var remaining: CGFloat { bottom - offset }
    var hasOverflow: Bool { bottom > 2 }
}

struct TaskStreamCenterView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow
    @State private var composerText = ""
    @State private var suggestions = ComposerSuggestions()
    @State private var composerHeight: CGFloat = 38
    @State private var floatingComposerTotalHeight: CGFloat = 112
    @State private var isComposerIMEComposing = false
    @State private var attachedPaths: [String] = []
    @State private var draftTextByTask: [String: String] = [:]
    @State private var draftAttachmentsByTask: [String: [String]] = [:]
    @State private var previewImageItem: MediaPreviewItem?
    @State private var previewFileItem: LocalFilePreviewItem?
    @State private var isComposerDropTargeted = false
    @State private var showModelPopover = false
    @State private var showThinkingPopover = false
    @State private var showPermissionModePopover = false

    private func failureHint(_ text: String) -> String {
        if text.contains("Missing text") {
            return L10n.t("请求中的文本块缺少内容。请检查消息和附件，或切换模型后再试。", "A text block is missing content. Check the message and attachments or try another model.")
        }
        if text.contains("429") || text.contains("Rate limit") {
            return L10n.t("请求受到限流，请稍后再试或切换模型。", "Rate limited. Wait before retrying or switch models.")
        }
        return L10n.t("请检查模型配置和网络。重试前请核对已执行的操作。", "Check the model and network. Review completed actions before retrying.")
    }
    @State private var showCommandsPopover = false
    @State private var showSessionActionsPopover = false
    @State private var showPromptInspectorSheet = false
    @State private var showUsagePopover = false
    @State private var highlightedEntryId: String?
    @State private var streamPaneWidth: CGFloat = 820
    @State private var follow = StreamFollowPolicy()
    @State private var pendingScroll: UUID?
    @Environment(\.controlActiveState) private var windowActivity
    @State private var sendRevision = 0
    @State private var hasScrollableOverflow: Bool = false
    @State private var visibleRowLimitByTask: [String: Int] = [:]
    @State private var anchoredStartByTask: [String: Int] = [:]
    @State private var latestScrollState: ScrollBottomState?
    @State private var renderedTaskId: String?
    @State private var renderRevealTask: Task<Void, Never>?
    @State private var deferredCapabilitiesTask: Task<Void, Never>?

    private let readingColumnMaxWidth: CGFloat = 780

    var body: some View {
        streamContent.onChange(of: appState.selectedTaskId) { oldID, newID in
            suggestions.dismiss()
            // Observe outside the selected branch: discard can pass through nil.
            if let oldID {
                draftTextByTask[oldID] = composerText
                draftAttachmentsByTask[oldID] = attachedPaths
                if visibleRowLimitByTask[oldID] == nil {
                    anchoredStartByTask[oldID] = nil
                }
            }
            composerText = newID.flatMap { draftTextByTask[$0] } ?? ""
            attachedPaths = newID.flatMap { draftAttachmentsByTask[$0] } ?? []
            isComposerIMEComposing = false
            scheduleTimelineReveal(for: newID)
        }
        .onChange(of: appState.temporarySessions.map(\.id)) { oldIDs, newIDs in
            for removed in Set(oldIDs).subtracting(newIDs) {
                draftTextByTask[removed] = nil
                draftAttachmentsByTask[removed] = nil
            }
        }
        .onChange(of: appState.composerInsertRequest) { _, request in
            guard let request else { return }
            if request.taskId == appState.selectedTaskId {
                composerText = ComposerReference.appending(request.token, to: composerText)
            } else {
                let existing = draftTextByTask[request.taskId] ?? ""
                draftTextByTask[request.taskId] = ComposerReference.appending(request.token, to: existing)
            }
            appState.composerInsertRequest = nil
        }
    }

    private func scheduleTimelineReveal(for targetId: String?) {
        renderRevealTask?.cancel()
        renderRevealTask = nil
        guard let targetId else {
            renderedTaskId = nil
            return
        }
        guard renderedTaskId != targetId else { return }
        renderRevealTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled, appState.selectedTaskId == targetId else { return }
            renderedTaskId = targetId
        }
    }

    private func scheduleDeferredCapabilities(for targetId: String) {
        deferredCapabilitiesTask?.cancel()
        deferredCapabilitiesTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled, appState.selectedTaskId == targetId else { return }
            appState.loadPiCapabilities(for: targetId)
            appState.refreshPromptInspectState(for: targetId)
        }
    }

    @ViewBuilder
    private var streamContent: some View {
        if let taskId = appState.selectedTaskId, let brief = appState.activeBrief {
            let status = appState.streamStatusByTask[taskId] ?? .stopped
            let timeline = appState.timelineByTask[taskId] ?? []
            let uiRequests = appState.pendingUIRequestsByTask[taskId] ?? []
            let pendingSecrets = appState.pendingSecretSlotsForSelectedTask
            let isLoadingTimeline = appState.timelineByTask.isLoading(taskId)
            let isTimelineLoaded = appState.timelineByTask.isLoaded(taskId)
            let isSwitchingTransition = (renderedTaskId != taskId)
            let showLoadingState = isSwitchingTransition || ((isLoadingTimeline || !isTimelineLoaded) && timeline.isEmpty)
            let derivedAnchors: (anchors: [StreamAnchorItem], lastContextBoundaryIndex: Int?) = showLoadingState
                ? ([], nil)
                : appState.streamAnchorsAndBoundary(for: taskId)
            let anchors = derivedAnchors.anchors
            let hasAnchorRail = anchors.count >= 2
            let lastContextBoundaryIndex = derivedAnchors.lastContextBoundaryIndex

            VStack(spacing: 0) {
                streamControlBar(taskId: taskId, brief: brief, status: status)
                ProjectReferenceBar(appState: appState, taskId: taskId, primary: brief.task.projectId)
                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

                let rows = showLoadingState ? [] : appState.timelineByTask.rows(for: taskId)
                let visibleLimit = visibleRowLimitByTask[taskId] ?? StreamTimelineWindow.defaultInitialCount
                let visibleRange = StreamTimelineWindow.anchoredVisibleRange(
                    totalCount: rows.count,
                    visibleLimit: visibleLimit,
                    anchoredStart: anchoredStartByTask[taskId]
                )
                let visibleRows = showLoadingState ? [] : Array(rows[visibleRange])
                let hiddenRowCount = showLoadingState ? 0 : visibleRange.lowerBound
                let liveTopGap: CGFloat = showLoadingState ? 0 : (rows.last.map { TimelineHistoryRowsView.isCompactActivityRow($0, in: timeline) ? 6 : 14 } ?? 0)

                ScrollViewReader { proxy in
                    ZStack(alignment: .bottom) {
                        if showLoadingState {
                            VStack(spacing: 10) {
                                ProgressView()
                                    .controlSize(.regular)
                                Text(L10n.t("正在加载对话记录…", "Loading conversation…"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.bottom, max(180, floatingComposerTotalHeight + 60))
                            .onAppear {
                                appState.recordStreamDiag("loading_placeholder_appear", taskId: taskId, fields: [
                                    "is_loading": .bool(isLoadingTimeline),
                                    "is_loaded": .bool(isTimelineLoaded),
                                    "is_switching": .bool(isSwitchingTransition),
                                    "timeline_count": .number(Double(timeline.count)),
                                ])
                            }
                        } else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 0) {
                                    if timeline.isEmpty && isTimelineLoaded {
                                        StreamEmptyPlaceholderView(
                                            appState: appState,
                                            taskId: taskId,
                                            title: brief.task.title
                                        )
                                        .onAppear {
                                            appState.recordStreamDiag("empty_placeholder_appear", taskId: taskId, fields: [
                                                "is_loaded": .bool(isTimelineLoaded),
                                                "live_text_len": .number(Double(appState.streamingTextByTask[taskId]?.count ?? 0)),
                                                "status": .string(String(describing: status)),
                                            ])
                                        }
                                    }

                                TimelineHistoryRowsView(
                                    taskId: taskId,
                                    taskDir: brief.taskDir,
                                    timeline: timeline,
                                    visibleRows: visibleRows,
                                    hiddenRowCount: hiddenRowCount,
                                    lastContextBoundaryIndex: lastContextBoundaryIndex,
                                    highlightedEntryId: highlightedEntryId,
                                    isStreamRunning: status == .running,
                                    onLoadEarlier: {
                                        let anchorId = visibleRows.first.map { timeline[$0.range.lowerBound].id }
                                        follow.browseHistory()
                                        let nextLimit = StreamTimelineWindow.expandedLimit(
                                            totalCount: rows.count,
                                            currentLimit: max(visibleLimit, visibleRows.count)
                                        )
                                        visibleRowLimitByTask[taskId] = nextLimit
                                        anchoredStartByTask[taskId] = StreamTimelineWindow.visibleRange(
                                            totalCount: rows.count,
                                            visibleLimit: nextLimit
                                        ).lowerBound
                                        if let anchorId {
                                            DispatchQueue.main.async {
                                                guard appState.selectedTaskId == taskId else { return }
                                                var tx = Transaction()
                                                tx.disablesAnimations = true
                                                withTransaction(tx) {
                                                    proxy.scrollTo(anchorId, anchor: .top)
                                                }
                                            }
                                        }
                                    },
                                    onPreviewImage: { item in
                                        previewImageItem = item
                                    },
                                    onOpenLocalPath: { path, line in
                                        openLocalPathInApp(path: path, line: line, taskDir: brief.taskDir)
                                    },
                                    onOpenOutput: { id in
                                        guard let currentTask = appState.selectedTaskId else { return }
                                        appState.outputRequest = .init(task: currentTask, stream: id)
                                    },
                                    onOpenSubscription: { id in
                                        guard let currentTask = appState.selectedTaskId else { return }
                                        appState.subscriptionRequest = .init(task: currentTask, subscriptionId: id)
                                    },
                                    onOpenMarkdownReader: { entryId, text, timestamp in
                                        let docId = appState.registerMarkdownReaderDocument(
                                            id: "\(taskId)::\(entryId)",
                                            taskId: taskId,
                                            markdown: text,
                                            baseDirectory: brief.taskDir,
                                            timestamp: timestamp,
                                            isLiveStreaming: false
                                        )
                                        openWindow(id: "markdown-reader", value: docId)
                                    },
                                    appState: appState,
                                    failureHint: failureHint
                                )
                                .equatable()
                                .onAppear {
                                    appState.recordStreamDiag("history_rows_appear", taskId: taskId, fields: [
                                        "timeline_count": .number(Double(timeline.count)),
                                        "visible_rows": .number(Double(visibleRows.count)),
                                        "last_entry_id": .string(timeline.last?.id ?? ""),
                                    ])
                                }
                                .onDisappear {
                                    appState.recordStreamDiag("history_rows_disappear", taskId: taskId, fields: [
                                        "timeline_count": .number(Double(timeline.count)),
                                        "visible_rows": .number(Double(visibleRows.count)),
                                        "is_selected": .bool(appState.selectedTaskId == taskId),
                                    ])
                                }

                                let liveRunningActivity: LiveRunningActivity? = {
                                    guard status == .running, let lastRow = visibleRows.last, lastRow.runningCount > 0 else {
                                        return nil
                                    }
                                    let bucket = lastRow.runningTool ?? "step"
                                    let rawTitle = lastRow.runningToolName ?? bucket
                                    return LiveRunningActivity(
                                        bucket: bucket,
                                        title: StreamTimelineRow.singleLineActivityTitle(rawTitle),
                                        count: lastRow.runningCount
                                    )
                                }()

                                // Live streaming assistant turn (isolated so 30fps deltas do not re-evaluate history)
                                LiveAssistantStreamView(
                                    appState: appState,
                                    taskId: taskId,
                                    taskDir: brief.taskDir,
                                    status: status,
                                    hasTimelineEntries: !timeline.isEmpty,
                                    liveTopGap: liveTopGap,
                                    liveRunningActivity: liveRunningActivity,
                                    onPreviewImage: { title, img, path in
                                        previewImageItem = MediaPreviewItem(title: title, image: img, filePath: path)
                                    },
                                    onOpenLocalPath: { path, line in
                                        openLocalPathInApp(path: path, line: line, taskDir: brief.taskDir)
                                    },
                                    onOpenMarkdownReader: { liveText in
                                        let docId = appState.registerMarkdownReaderDocument(
                                            id: "\(taskId)::live",
                                            taskId: taskId,
                                            markdown: liveText,
                                            baseDirectory: brief.taskDir,
                                            timestamp: "",
                                            isLiveStreaming: true
                                        )
                                        openWindow(id: "markdown-reader", value: docId)
                                    }
                                )

                                // Inline blocking extension_ui cards (e.g., subtask confirm)
                                ForEach(uiRequests) { req in
                                    InlineExtensionUICard(request: req) { response in
                                        appState.respondToUIRequest(taskId: taskId, response: response)
                                    }
                                    .padding(.top, 12)
                                }

                                // Inline zero-leak ephemeral secret cards (direct 0600 save; never touches RPC)
                                ForEach(pendingSecrets) { slot in
                                    InlineSecretRequestCard(
                                        slot: slot,
                                        onSave: { values, fileContent, ttl in
                                            appState.saveSecretSlot(id: slot.id, values: values, fileContent: fileContent, ttlSeconds: ttl)
                                        },
                                        onCancel: {
                                            appState.dismissedSecretSlotIds.insert(slot.id)
                                        }
                                    )
                                    .padding(.top, 12)
                                }

                                // Reserve generous safe breathing room beneath the true-floating composer
                                Color.clear
                                    .frame(height: max(180, floatingComposerTotalHeight + 96))
                                    .id("stream-bottom-\(taskId)")
                            }
                            .frame(maxWidth: readingColumnMaxWidth, alignment: .leading)
                            .padding(.leading, hasAnchorRail ? 48 : 28)
                            .padding(.trailing, 28)
                            .padding(.top, 20)
                            .frame(maxWidth: .infinity, alignment: .center)
                        }
                        .defaultScrollAnchor(.bottom, for: .initialOffset)
                        .defaultScrollAnchor(.bottom, for: .alignment)
                        .onScrollPhaseChange { _, phase in
                            guard appState.selectedTaskId == taskId else { return }
                            let interacting = phase == .tracking || phase == .interacting || phase == .decelerating
                            follow.setInteracting(interacting)
                            if phase == .idle && follow.following { scheduleBottom(proxy, taskId, reason: "phase_idle") }
                        }
                        .onScrollGeometryChange(for: ScrollBottomState.self) { geo in
                            ScrollBottomState(
                                offset: geo.contentOffset.y + geo.contentInsets.top,
                                bottom: geo.contentSize.height + geo.contentInsets.top + geo.contentInsets.bottom - geo.containerSize.height,
                                contentHeight: geo.contentSize.height,
                                containerHeight: geo.containerSize.height,
                                visibleMinY: geo.visibleRect.minY,
                                visibleMaxY: geo.visibleRect.maxY
                            )
                        } action: { old, next in
                            guard appState.selectedTaskId == taskId else { return }
                            latestScrollState = next
                            var anomalies: [String] = []
                            if !timeline.isEmpty && next.contentHeight < 40 {
                                anomalies.append("empty_content_with_entries")
                            }
                            if next.offset > max(0, next.bottom) + 80 || next.offset < -80 {
                                anomalies.append("offset_out_of_bounds")
                            }
                            if old.contentHeight > 0 && (abs(next.offset - old.offset) > 800 || abs(next.contentHeight - old.contentHeight) > 800) {
                                anomalies.append("huge_jump")
                            }
                            if !timeline.isEmpty && next.contentHeight > 40 && (next.visibleMaxY <= 0 || next.visibleMinY >= next.contentHeight) {
                                anomalies.append("visible_out_of_content")
                            }
                            if !anomalies.isEmpty {
                                appState.recordStreamDiag("scroll_anomaly", taskId: taskId, fields: [
                                    "reasons": .string(anomalies.joined(separator: ",")),
                                    "old_offset": .number(Self.round1(old.offset)),
                                    "new_offset": .number(Self.round1(next.offset)),
                                    "old_content_h": .number(Self.round1(old.contentHeight)),
                                    "new_content_h": .number(Self.round1(next.contentHeight)),
                                    "container_h": .number(Self.round1(next.containerHeight)),
                                    "bottom": .number(Self.round1(next.bottom)),
                                    "remaining": .number(Self.round1(next.remaining)),
                                    "visible_min_y": .number(Self.round1(next.visibleMinY)),
                                    "visible_max_y": .number(Self.round1(next.visibleMaxY)),
                                    "following": .bool(follow.following),
                                    "interacting": .bool(follow.interacting),
                                    "composer_h": .number(Self.round1(floatingComposerTotalHeight)),
                                    "timeline_count": .number(Double(timeline.count)),
                                    "rows_count": .number(Double(rows.count)),
                                    "visible_rows": .number(Double(visibleRows.count)),
                                    "live_text_len": .number(Double(appState.streamingTextByTask[taskId]?.count ?? 0)),
                                    "status": .string(String(describing: status)),
                                ])
                            }
                            follow.moved(by: next.offset - old.offset, remaining: next.remaining, hasOverflow: next.hasOverflow)
                            if hasScrollableOverflow != next.hasOverflow { hasScrollableOverflow = next.hasOverflow }
                            if next.remaining > 1 && old.bottom != next.bottom {
                                let growthReason = abs(next.bottom - old.bottom) > 200 ? "geometry_growth_large" : nil
                                scheduleBottom(proxy, taskId, reason: growthReason)
                            }
                        }
                        .onAppear {
                            guard appState.selectedTaskId == taskId else { return }
                            if !rows.isEmpty, anchoredStartByTask[taskId] == nil {
                                anchoredStartByTask[taskId] = visibleRange.lowerBound
                            }
                            pendingScroll = nil
                            highlightedEntryId = nil
                            appState.recordStreamDiag("scroll_view_appear", taskId: taskId, fields: [
                                "timeline_count": .number(Double(timeline.count)),
                                "rows_count": .number(Double(rows.count)),
                                "is_loaded": .bool(isTimelineLoaded),
                                "is_loading": .bool(isLoadingTimeline),
                            ])
                            resumeFollow(proxy, taskId)
                        }
                        .onDisappear {
                            if appState.followingTaskId == taskId { appState.followingTaskId = nil }
                            appState.recordStreamDiag("scroll_view_disappear", taskId: taskId, fields: [
                                "timeline_count": .number(Double(timeline.count)),
                                "rows_count": .number(Double(rows.count)),
                                "is_selected": .bool(appState.selectedTaskId == taskId),
                            ])
                        }
                        .onChange(of: windowActivity) { _, _ in syncAttention(taskId) }
                        .onChange(of: follow.following) { _, _ in syncAttention(taskId) }
                        .onChange(of: sendRevision) { _, _ in resumeFollow(proxy, taskId) }
                        .onChange(of: rows.count) { _, newCount in
                            guard appState.selectedTaskId == taskId, newCount > 0 else { return }
                            if anchoredStartByTask[taskId] == nil {
                                anchoredStartByTask[taskId] = visibleRange.lowerBound
                            }
                        }
                        .onChange(of: timeline.count) { _, _ in scheduleBottom(proxy, taskId, reason: "timeline_count_change") }
                        .overlay(alignment: .leading) {
                            if hasAnchorRail {
                                StreamAnchorRailView(anchors: anchors) { targetId in
                                    follow.browseHistory()
                                    if let rowIdx = rows.firstIndex(where: { timeline[$0.range.lowerBound].id == targetId }),
                                       rowIdx < hiddenRowCount
                                    {
                                        let nextLimit = StreamTimelineWindow.limitToInclude(
                                            rowIndex: rowIdx,
                                            totalCount: rows.count,
                                            currentLimit: max(visibleLimit, visibleRows.count)
                                        )
                                        visibleRowLimitByTask[taskId] = nextLimit
                                        anchoredStartByTask[taskId] = StreamTimelineWindow.visibleRange(
                                            totalCount: rows.count,
                                            visibleLimit: nextLimit
                                        ).lowerBound
                                        DispatchQueue.main.async {
                                            withAnimation(.easeInOut(duration: 0.25)) {
                                                proxy.scrollTo(targetId, anchor: .top)
                                            }
                                        }
                                    } else {
                                        withAnimation(.easeInOut(duration: 0.25)) {
                                            proxy.scrollTo(targetId, anchor: .top)
                                        }
                                    }
                                    highlightedEntryId = targetId
                                    Task {
                                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                                        if highlightedEntryId == targetId {
                                            highlightedEntryId = nil
                                        }
                                    }
                                }
                                .padding(.vertical, 12)
                            }
                        }
                        }

                        VStack(spacing: suggestions.visible ? 0 : 8) {
                            if !suggestions.visible && !follow.following && hasScrollableOverflow {
                                Button {
                                    resumeFollow(proxy, taskId)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "arrow.down")
                                            .font(.system(size: 11.5, weight: .semibold))
                                        Text(L10n.t("回到底部", "Jump to bottom"))
                                            .font(.system(size: 11.5, weight: .medium))
                                    }
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(.regularMaterial)
                                    .clipShape(Capsule())
                                    .overlay(Capsule().stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
                                    .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                                }
                                .buttonStyle(.plain)
                                .transition(.opacity.combined(with: .move(edge: .bottom)))
                                .help(L10n.t("一键滚动到最新对话底部", "Scroll to the bottom of the conversation"))
                            }

                            // Both views belong to the bottom stack, not the scroll content.
                            // Give the menu its own hit-testable bounds above the editor.
                            if suggestions.visible {
                                ComposerSuggestionList(suggestions: suggestions)
                                    .frame(maxWidth: 360)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .shadow(color: .black.opacity(0.12), radius: 7, y: 2)
                                    .frame(maxWidth: readingColumnMaxWidth, alignment: .leading)
                                    .padding(.leading, hasAnchorRail ? 44 : 24)
                                    .padding(.trailing, 24)
                                    .frame(maxWidth: .infinity)
                            }
                            floatingComposer(taskId: taskId, status: status, hasAnchorRail: hasAnchorRail)
                        }
                        .animation(.easeOut(duration: 0.16), value: follow.following)
                    }
                }
                // The proxy and scroll layout belong to the same conversation. Keep drafts outside.
                .id(taskId)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { streamPaneWidth = $0 }
            .onAppear {
                scheduleTimelineReveal(for: taskId)
                scheduleDeferredCapabilities(for: taskId)
            }
            .onChange(of: taskId) { _, newTaskId in
                scheduleDeferredCapabilities(for: newTaskId)
            }
            .sheet(isPresented: $showPromptInspectorSheet) {
                PromptInspectorSheetView(
                    appState: appState,
                    taskId: taskId,
                    isPresented: $showPromptInspectorSheet
                )
            }
        } else {
            PiTaskEmptyState(
                icon: "sidebar.left",
                title: L10n.t("选择或新建任务", "Select or Create a Task"),
                subtitle: L10n.t("每个任务拥有唯一一条连续对话流与结构化任务记忆。", "Each task maintains a single continuous Pi stream with structured memory."),
                accent: PiTaskModuleAccent.task.color
            )
        }
    }

    // MARK: - Minimal Stream Top Bar

    @ViewBuilder
    private func streamControlBar(taskId: String, brief: TaskBrief, status: TaskStreamStatus) -> some View {
        HStack(spacing: 10) {
            StreamStatusDot(status: status)

            VStack(alignment: .leading, spacing: 2) {
                Text(brief.task.title.isEmpty ? L10n.catalog("Temporary Session") : brief.task.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(appState.isTemporarySession(taskId) ? L10n.catalog("Temporary Session") : brief.task.id)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    if let project = brief.project {
                        PiTaskStatusBadge(project.name, tone: .tinted(PiTaskModuleAccent.project.color))
                    }
                    let segCompactions = appState.sessionStatsByTask[taskId]?.compactionCountSinceRelay ?? 0
                    let visibilityLabel = segCompactions > 0
                        ? L10n.t("可见：第 \(brief.activeSegmentIndex) 段 · 压缩 \(segCompactions) 次", "Visible: Seg #\(brief.activeSegmentIndex) · \(segCompactions) compactions")
                        : L10n.t("可见：第 \(brief.activeSegmentIndex) 段", "Visible: Seg #\(brief.activeSegmentIndex)")
                    PiTaskStatusBadge(visibilityLabel, tone: .neutral)
                        .help(L10n.t(
                            "模型当前仅直接可见本分段最新压缩点之后的内容；此前历史已封存或折叠为摘要。",
                            "The model directly sees content after the latest relay/compaction boundary in this segment."
                        ))

                    let inspectArmed = appState.promptInspectArmedByTask[taskId] ?? false
                    let inspectReady = appState.promptInspectHasSnapshotByTask[taskId] ?? false
                    if inspectArmed || inspectReady {
                        Button {
                            showPromptInspectorSheet = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "ladybug.fill")
                                    .font(.system(size: 9.5))
                                Text(inspectArmed
                                     ? L10n.t("等待捕获提示词…", "Inspect Armed…")
                                     : L10n.t("查看已捕获提示词", "Inspect Prompt"))
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .foregroundStyle(inspectArmed ? PiTaskTheme.warnColor : PiTaskTheme.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background((inspectArmed ? PiTaskTheme.warnColor : PiTaskTheme.accent).opacity(0.12))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer()

            let stats = appState.sessionStatsByTask[taskId]
            let ctxTokens = stats?.contextTokens ?? (appState.usageByTask[taskId]?.totalTokens ?? 0)
            let ctxWindow = stats?.contextWindow ?? appState.currentContextWindow
            let userTurns = stats?.userMessages ?? 0
            if ctxTokens > 0 || (stats?.totalTokens ?? 0) > 0 || userTurns > 0 {
                let pct: Double = {
                    if let stats, stats.contextPercent > 0 { return stats.contextPercent }
                    guard ctxWindow > 0 else { return 0 }
                    return Double(ctxTokens) / Double(ctxWindow) * 100.0
                }()
                let hasTokenPill = ctxTokens > 0 || ctxWindow > 0 || (stats?.totalTokens ?? 0) > 0
                let ctxColor: Color = pct >= 85 ? PiTaskTheme.errorColor : ((pct >= 60 || (stats?.recommendsStructuredRelay ?? false)) ? PiTaskTheme.warnColor : PiTaskTheme.accent)
                let isWide = streamPaneWidth >= 780
                let isMedium = streamPaneWidth >= 600
                Button {
                    showUsagePopover.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(ctxColor)
                            .frame(width: 6, height: 6)
                        if hasTokenPill {
                            if ctxWindow > 0 {
                                if isWide {
                                    Text("\(PiSessionStatsPopover.formatCompact(ctxTokens)) / \(PiSessionStatsPopover.formatCompact(ctxWindow))")
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                } else if isMedium {
                                    Text(PiSessionStatsPopover.formatCompact(ctxTokens))
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                }
                                Text(String(format: "%.1f%%", min(100, pct)))
                                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(ctxColor)
                            } else {
                                Text("\(PiSessionStatsPopover.formatCompact(ctxTokens)) tok")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                            }
                        }
                        if (isMedium || !hasTokenPill), userTurns > 0 {
                            Text(hasTokenPill ? L10n.t("· \(userTurns)轮", "· \(userTurns)t") : L10n.t("\(userTurns)轮", "\(userTurns)t"))
                                .font(.system(size: 10.5, weight: hasTokenPill ? .regular : .medium, design: .monospaced))
                                .foregroundStyle(hasTokenPill ? .secondary : .primary)
                        }
                        if isMedium, !hasTokenPill, let tools = stats?.toolCalls, tools > 0 {
                            Text(L10n.t("· \(tools)工具", "· \(tools) tools"))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        if isMedium, let stats, stats.compactionCountSinceRelay > 0 {
                            Text(L10n.t("· 压缩\(stats.compactionCountSinceRelay)", "· C\(stats.compactionCountSinceRelay)"))
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(stats.compactionCountSinceRelay >= 5 ? PiTaskTheme.warnColor : .secondary)
                        }
                        if isWide, let cost = stats?.cost, cost >= 0.001 {
                            Text(String(format: "· $%.2f", cost))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(showUsagePopover ? PiTaskTheme.surfaceElevated : PiTaskTheme.inputBackground, in: Capsule())
                    .overlay(Capsule().stroke(showUsagePopover ? ctxColor.opacity(0.55) : PiTaskTheme.subtleBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(L10n.t("点击查看上下文占用、缓存命中率与费用明细", "Click for context window, cache hit rate & cost breakdown"))
                .popover(isPresented: $showUsagePopover, arrowEdge: .bottom) {
                    PiSessionStatsPopover(
                        appState: appState,
                        taskId: taskId,
                        segmentIndex: brief.activeSegmentIndex,
                        status: status,
                        isPresented: $showUsagePopover
                    )
                }
            }

            if appState.isCompactingByTask[taskId] ?? false {
                PiTaskStatusBadge(L10n.t("压缩中…", "Compacting…"), tone: .warn, showDot: true)
            }

            if appState.needsReview(for: taskId) {
                Button {
                    appState.markReviewed(taskId)
                } label: {
                    Label(L10n.t("已处理", "Mark Reviewed"), systemImage: "checkmark")
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskTheme.warnColor))
                .help(L10n.t("清除「待你处理」提醒（发送新回复也会自动清除）", "Clear \"Needs Review\" status (sending a reply also clears it)"))
            }

            let currentRuntime = appState.runtimeKind(for: taskId)
            let isExternalRuntime = currentRuntime != .pi
            let otherRuntimes = AgentRuntimeKind.allCases.filter { $0 != currentRuntime }
            let compactHeaderActions = streamPaneWidth < 660
            let isUnstartedEmpty = appState.timelineByTask.isLoaded(taskId)
                && (appState.timelineByTask[taskId]?.isEmpty ?? true)
                && (appState.streamingTextByTask[taskId]?.isEmpty ?? true)
                && (appState.streamingThinkingByTask[taskId]?.isEmpty ?? true)
                && brief.activeSegmentIndex <= 1
            let canSwitchInPlace = isUnstartedEmpty && !status.isBusy && !appState.switchingModelTasks.contains(taskId)
            let runtimeBadgeLabel = HStack(spacing: 4) {
                Image(systemName: currentRuntime.iconName)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(currentRuntime.badgeTitle(compact: compactHeaderActions))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                if canSwitchInPlace {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .opacity(0.75)
                }
            }
            .foregroundStyle(isExternalRuntime ? PiTaskTheme.accent : Color.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                (isExternalRuntime ? PiTaskTheme.accent.opacity(0.12) : PiTaskTheme.surfaceElevated),
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(isExternalRuntime ? PiTaskTheme.accent.opacity(0.32) : PiTaskTheme.subtleBorder, lineWidth: 1)
            )

            if canSwitchInPlace {
                Menu {
                    ForEach(AgentRuntimeKind.allCases, id: \.rawValue) { kind in
                        Button {
                            appState.switchEmptyConversationRuntime(taskId: taskId, to: kind)
                        } label: {
                            Label(kind.cliCommandLabel, systemImage: currentRuntime == kind ? "checkmark" : kind.iconName)
                        }
                    }
                } label: {
                    runtimeBadgeLabel
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(L10n.t("当前运行引擎：\(currentRuntime.displayName)（首条消息前可直接点击切换）", "Active engine: \(currentRuntime.displayName) (click to switch before first message)"))
            } else {
                runtimeBadgeLabel
                    .help(L10n.t("当前分段运行引擎：\(currentRuntime.displayName)", "Active segment engine: \(currentRuntime.displayName)"))
            }
            if currentRuntime.supportsCompactionControls {
                Button {
                    appState.compactSession(for: taskId)
                } label: {
                    Label(compactHeaderActions ? L10n.t("压缩", "Compact") : L10n.t("压缩上下文", "Compact"), systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .disabled((appState.isCompactingByTask[taskId] ?? false) || status == .running || status == .relaying)
                .help(L10n.t("调用 \(currentRuntime.shortName) compact 压缩当前上下文窗口", "Run \(currentRuntime.shortName) context compaction"))
            }

            if !appState.isTemporarySession(taskId) {
                let relayBusy = appState.switchingModelTasks.contains(taskId) || status.isBusy
                Menu {
                    Button {
                        appState.triggerStructuredRelay(taskId: taskId)
                    } label: {
                        Label(
                            L10n.t("同引擎接力（\(currentRuntime.shortName) · 新开分段）", "Same-Engine Relay (\(currentRuntime.shortName) · New Segment)"),
                            systemImage: "bolt.horizontal.circle"
                        )
                    }
                    .disabled(relayBusy)

                    ForEach(otherRuntimes, id: \.rawValue) { targetRuntime in
                        Button {
                            appState.triggerStructuredRelay(taskId: taskId, targetRuntime: targetRuntime, skipFlushPrompt: false)
                        } label: {
                            Label(
                                L10n.t("接力并切换至 \(targetRuntime.displayName)", "Relay & Switch to \(targetRuntime.displayName)"),
                                systemImage: "arrow.triangle.swap"
                            )
                        }
                        .disabled(relayBusy)
                    }

                    Divider()

                    ForEach(otherRuntimes, id: \.rawValue) { targetRuntime in
                        Button {
                            appState.triggerStructuredRelay(taskId: taskId, targetRuntime: targetRuntime, skipFlushPrompt: true)
                        } label: {
                            Label(
                                L10n.t("限流/报错兜底直切 → \(targetRuntime.shortName)（跳过总结）", "Direct Fallback Switch → \(targetRuntime.shortName) (Skip Flush)"),
                                systemImage: "bolt.slash"
                            )
                        }
                        .disabled(relayBusy)
                    }

                    Button {
                        appState.triggerStructuredRelay(taskId: taskId, targetRuntime: currentRuntime, skipFlushPrompt: true)
                    } label: {
                        Label(
                            L10n.t("限流/报错兜底接力（\(currentRuntime.shortName) · 跳过总结）", "Direct Fallback Relay (\(currentRuntime.shortName) · Skip Flush)"),
                            systemImage: "arrow.clockwise.circle"
                        )
                    }
                    .disabled(relayBusy)

                    Divider()

                    Button {
                        appState.triggerExternalAgentRelay(taskId: taskId)
                    } label: {
                        Label(
                            L10n.t("总结并复制给外部 Agent", "Summarize & Copy for External Agent"),
                            systemImage: "doc.on.clipboard"
                        )
                    }
                    .disabled(relayBusy)

                    Button {
                        appState.copyExternalHandoffPrompt(taskId: taskId)
                    } label: {
                        Label(
                            L10n.t("仅复制当前状态提示词", "Copy Current State Prompt Only"),
                            systemImage: "doc.on.doc"
                        )
                    }

                    Divider()

                    Button {
                        appState.triggerRepoDistillation(taskId: taskId)
                    } label: {
                        Label(
                            L10n.t("沉淀阶段成果到代码库（审核确认）", "Distill Knowledge to Repo (Review)"),
                            systemImage: "book.pages"
                        )
                    }
                    .disabled(relayBusy)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.horizontal.circle")
                            .font(.system(size: 11.5))
                        Text(compactHeaderActions ? L10n.t("接力", "Relay") : L10n.t("结构化接力", "Structured Relay"))
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(L10n.t(
                    "同引擎原地接力、跨引擎切换运行时（Pi / Antigravity / Codex），或限流兜底直切新段",
                    "Same-engine relay, cross-engine switch (Pi / Antigravity / Codex), or direct fallback relay"
                ))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(PiTaskTheme.headerBackground)
    }

    // MARK: - Big Three Floating Pill Composer

    @ViewBuilder
    private func floatingComposer(taskId: String, status: TaskStreamStatus, hasAnchorRail: Bool) -> some View {
        let compacting = appState.isCompactingByTask[taskId] == true
        let activeSubs = appState.activeSubscriptions(for: taskId)
        let isEmpty = compacting || (composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachedPaths.isEmpty)

        VStack(spacing: 0) {
            if !compacting, let firstSub = activeSubs.first {
                Button {
                    appState.subscriptionRequest = .init(task: taskId, subscriptionId: firstSub.id)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(PiTaskTheme.accent)
                        if activeSubs.count == 1 {
                            Text(L10n.t("等待订阅 · \(firstSub.title)", "Waiting · \(firstSub.title)"))
                                .fontWeight(.medium)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        } else {
                            Text(L10n.t("等待 \(activeSubs.count) 个订阅通道 · \(firstSub.title)", "Waiting on \(activeSubs.count) subscriptions"))
                                .fontWeight(.medium)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        Text("(\(firstSub.mode == .oneshot ? L10n.t("一次性", "1x") : L10n.t("持续", "∞")))")
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11.5))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().stroke(PiTaskTheme.accent.opacity(0.32), lineWidth: 1))
                    .shadow(color: .black.opacity(0.06), radius: 5, y: 2)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 7)
            }
            if compacting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(L10n.t("正在压缩上下文…", "Compacting context…"))
                        .fontWeight(.medium)
                        .foregroundStyle(.primary)
                    Text(L10n.t("草稿已保留，压缩完成后可发送", "Draft retained until finished"))
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 11.5))
                .padding(.horizontal, 12)
                .padding(.vertical, 5.5)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().stroke(PiTaskTheme.accent.opacity(0.32), lineWidth: 1))
                .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                .padding(.bottom, 8)
            }
            let queuedItems = appState.queuedFollowUpsByTask[taskId] ?? []
            VStack(alignment: .leading, spacing: 0) {
                if !queuedItems.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(queuedItems.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 {
                                Rectangle()
                                    .fill(PiTaskTheme.subtleBorder.opacity(0.7))
                                    .frame(height: 0.5)
                                    .padding(.leading, 30)
                            }
                            HStack(alignment: .center, spacing: 8) {
                                Image(systemName: "arrow.turn.down.right")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.tertiary)

                                Text(item.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                     ? L10n.t("（附件消息）", "(Attachment)")
                                     : item.message.replacingOccurrences(of: "\n", with: " "))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.primary.opacity(0.88))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                if !item.images.isEmpty {
                                    HStack(spacing: 3) {
                                        Image(systemName: "photo")
                                            .font(.system(size: 9.5))
                                        Text("\(item.images.count)")
                                            .font(.system(size: 10, design: .monospaced))
                                    }
                                    .foregroundStyle(.secondary)
                                }

                                Text(L10n.t("待发送", "Queued"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)

                                HStack(spacing: 2) {
                                    Button {
                                        appState.cancelQueuedFollowUp(taskId: taskId, id: item.id) { withdrawn in
                                            let existing = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
                                            let recalled = withdrawn.message
                                            if !recalled.isEmpty {
                                                if existing.isEmpty {
                                                    composerText = recalled
                                                } else {
                                                    composerText = "\(recalled)\n\(composerText)"
                                                }
                                            }
                                            for img in withdrawn.images {
                                                if let path = img.filePath, !path.isEmpty, !attachedPaths.contains(path) {
                                                    attachedPaths.append(path)
                                                }
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "arrow.uturn.backward")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 22, height: 22)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(L10n.t("撤回并放回输入框编辑", "Recall to composer"))

                                    Button {
                                        appState.cancelQueuedFollowUp(taskId: taskId, id: item.id)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(.tertiary)
                                            .frame(width: 22, height: 22)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(L10n.t("移除", "Remove"))
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                        }
                    }
                    .background(PiTaskTheme.surfaceElevated.opacity(0.5))
                    Rectangle()
                        .fill(PiTaskTheme.subtleBorder)
                        .frame(height: 1)
                }

                VStack(alignment: .leading, spacing: 6) {
                    if !attachedPaths.isEmpty {
                    ComposerAttachmentStrip(
                        paths: attachedPaths,
                        onPreviewImage: { item in
                            previewImageItem = item
                        },
                        onRemove: { path in
                            attachedPaths.removeAll { $0 == path }
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                }

                ZStack(alignment: .topLeading) {
                    if composerText.isEmpty && !isComposerIMEComposing {
                        let supportsSteer = appState.runtimeKind(for: taskId).supportsMidTurnSteer
                        Text(status == .running
                             ? (supportsSteer
                                ? L10n.t("输入插话纠偏指令（Enter 实时纠偏，Shift+Enter 换行，支持粘贴/拖入图片与文件）…", "Type to steer mid-turn or queue follow-up…")
                                : L10n.t("输入下一轮待发送消息（Enter 排入待发队列，本轮结束后发送，等待期间可随时撤回）…", "Queue follow-up message (Enter to queue after current turn, recall anytime)…"))
                             : L10n.t("输入 @ 引用项目或任务，Enter 发送，Shift+Enter 换行…", "Type @ to mention a project or task. Enter sends, Shift+Enter adds a line…"))
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary.opacity(0.7))
                            .padding(.horizontal, 14)
                            .padding(.top, 12)
                            .allowsHitTesting(false)
                    }

                    BigThreeComposerTextView(
                        text: $composerText,
                        measuredHeight: $composerHeight,
                        isComposing: $isComposerIMEComposing,
                        autofocus: appState.isTemporarySession(taskId),
                        placeholder: "",
                        minHeight: 36,
                        maxHeight: 180,
                        onPasteImage: { image in
                            attachPastedImage(image, taskId: taskId)
                        },
                        onPasteFileURLs: { urls in
                            attachFileURLs(urls, taskId: taskId)
                        },
                        onCursor: { view in suggestions.update(view, id: taskId, state: appState) },
                        onSuggestionKey: { suggestions.handle($0) }
                    ) {
                        submitComposer(taskId: taskId, status: status)
                    }
                    .id("composer-editor-\(taskId)")
                    .frame(height: composerHeight)
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                }

                // Integrated bottom bar inside the pill (Attach · Model · Thinking  |  Send / Steer / Abort)
                HStack(spacing: 8) {
                    Button {
                        pickAttachment(taskId: taskId)
                    } label: {
                        Image(systemName: "paperclip")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(PiTaskTheme.surfaceElevated.opacity(0.5))
                            .clipShape(Circle())
                            .overlay(Circle().stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("添加附件到任务 artifacts/ 目录", "Attach file to task artifacts/"))

                    // Interactive Model Switcher Pill (Custom Dark Popover)
                    Button {
                        showModelPopover.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "cpu")
                                .font(.system(size: 10.5))
                                .foregroundStyle(PiTaskTheme.accent)
                            Text(appState.switchingModelTasks.contains(taskId) ? L10n.t("切换中…", "Switching…") : appState.currentModelLabel)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(showModelPopover ? PiTaskTheme.surfaceElevated : PiTaskTheme.surfaceElevated.opacity(0.65))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule().stroke(showModelPopover ? PiTaskTheme.accent.opacity(0.5) : PiTaskTheme.subtleBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(status == .relaying || appState.switchingModelTasks.contains(taskId))
                    .help(L10n.t("切换当前任务模型，或点 ☆ 设置 Pi 新会话默认模型。", "Switch this task’s model or star a default for new Pi sessions."))
                    .popover(isPresented: $showModelPopover, arrowEdge: .top) {
                        PiModelPickerPopover(appState: appState, taskId: taskId, isPresented: $showModelPopover)
                    }

                    // Interactive Thinking Level Pill (Custom Dark Popover)
                    Button {
                        showThinkingPopover.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "brain")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Text(L10n.t("思考：\(appState.selectedThinkingLevel.rawValue)", "Think: \(appState.selectedThinkingLevel.rawValue)"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.primary)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(showThinkingPopover ? PiTaskTheme.surfaceElevated : PiTaskTheme.surfaceElevated.opacity(0.65))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule().stroke(showThinkingPopover ? PiTaskTheme.accent.opacity(0.5) : PiTaskTheme.subtleBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("调整思考强度（Thinking Level）", "Set thinking level"))
                    .popover(isPresented: $showThinkingPopover, arrowEdge: .top) {
                        PiThinkingPickerPopover(appState: appState, taskId: taskId, isPresented: $showThinkingPopover)
                    }

                    // Official Permission Mode Pill (Unified Capsule + Custom Popover)
                    let activeRuntime = appState.runtimeKind(for: taskId)
                    if activeRuntime.supportsPermissionModes {
                        let activeMode = appState.effectiveACPPermissionMode(for: taskId)
                        let skipAll = activeRuntime == .codexAppServer
                            ? appState.config.codexAutoApprovePermissions
                            : appState.config.agyAutoApprovePermissions
                        Button {
                            showPermissionModePopover.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: skipAll ? "shield.slash" : "shield.lefthalf.filled")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(skipAll ? PiTaskTheme.warnColor : (activeMode == .auto ? PiTaskTheme.accent : .secondary))
                                Text(skipAll ? L10n.t("全跳过", "Skip All") : L10n.t(activeMode.shortTitleZh, activeMode.shortTitleEn))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(showPermissionModePopover ? PiTaskTheme.surfaceElevated : PiTaskTheme.surfaceElevated.opacity(0.65))
                            .clipShape(Capsule())
                            .overlay(
                                Capsule().stroke(showPermissionModePopover ? PiTaskTheme.accent.opacity(0.5) : PiTaskTheme.subtleBorder, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("切换 \(activeRuntime.displayName) 审批模式", "Switch \(activeRuntime.displayName) permission mode"))
                        .popover(isPresented: $showPermissionModePopover, arrowEdge: .top) {
                            ACPPermissionModePickerPopover(appState: appState, taskId: taskId, isPresented: $showPermissionModePopover)
                        }
                    }

                    // Slash Commands & Skills Picker Pill (only for runtimes supporting slash commands)
                    if appState.runtimeKind(for: taskId).supportsSlashCommands {
                        Button {
                            showCommandsPopover.toggle()
                        } label: {
                            HStack(spacing: 3) {
                                Text("/")
                                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(PiTaskTheme.accent)
                                Text(L10n.t("命令", "Commands"))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(showCommandsPopover ? PiTaskTheme.surfaceElevated : PiTaskTheme.surfaceElevated.opacity(0.5))
                            .clipShape(Capsule())
                            .overlay(
                                Capsule().stroke(showCommandsPopover ? PiTaskTheme.accent.opacity(0.5) : PiTaskTheme.subtleBorder, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("插入 Pi 斜杠命令或技能", "Insert Pi slash command or skill"))
                        .popover(isPresented: $showCommandsPopover, arrowEdge: .top) {
                            PiCommandsPickerPopover(appState: appState, taskId: taskId, isPresented: $showCommandsPopover) { cmd in
                                if composerText.isEmpty {
                                    composerText = cmd
                                } else {
                                    composerText += (composerText.hasSuffix(" ") || composerText.hasSuffix("\n") ? "" : " ") + cmd
                                }
                            }
                        }
                    }

                    // Pi Session Actions (Compact / Auto-Compact / Relay / Restart)
                    Button {
                        showSessionActionsPopover.toggle()
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(showSessionActionsPopover ? PiTaskTheme.surfaceElevated : PiTaskTheme.surfaceElevated.opacity(0.5))
                            .clipShape(Circle())
                            .overlay(
                                Circle().stroke(showSessionActionsPopover ? PiTaskTheme.accent.opacity(0.5) : PiTaskTheme.subtleBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(
                        appState.runtimeKind(for: taskId) == .pi
                            ? L10n.t("Pi 会话控制（压缩 / 自动压缩 / 接力 / 重启）", "Pi session controls")
                            : L10n.t("\(appState.runtimeKind(for: taskId).displayName) 会话控制（接力 / 刷新模型 / 重启）", "\(appState.runtimeKind(for: taskId).displayName) session controls")
                    )
                    .popover(isPresented: $showSessionActionsPopover, arrowEdge: .top) {
                        PiSessionActionsPopover(
                            appState: appState,
                            taskId: taskId,
                            status: status,
                            isPresented: $showSessionActionsPopover,
                            onOpenPromptInspector: {
                                showPromptInspectorSheet = true
                            },
                            onMarkBlankSnapshot: {
                                captureBlankSnapshot(taskId: taskId)
                            }
                        )
                    }

                    Spacer()

                    if status == .running {
                        let supportsSteer = appState.runtimeKind(for: taskId).supportsMidTurnSteer
                        Button {
                            let composed = buildComposedMessage()
                            guard !composed.text.isEmpty || !composed.images.isEmpty else { return }
                            clearComposer()
                            appState.sendFollowUp(taskId: taskId, message: composed.text, images: composed.images)
                        } label: {
                            Image(systemName: "text.append")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(isEmpty ? Color.secondary.opacity(0.55) : (supportsSteer ? Color.primary : Color.white))
                                .frame(width: 28, height: 28)
                                .background(supportsSteer ? PiTaskTheme.surfaceElevated.opacity(isEmpty ? 0.45 : 0.85) : (isEmpty ? PiTaskTheme.surfaceElevated : PiTaskTheme.accent))
                                .clipShape(Circle())
                                .overlay(
                                    Circle().stroke(PiTaskTheme.subtleBorder, lineWidth: supportsSteer ? 1 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(isEmpty)
                        .help(supportsSteer
                              ? L10n.t("排入下一轮（等当前轮结束后发送）", "Queue Follow-up (send after current turn)")
                              : L10n.t("排入下一轮（Enter · 当前引擎不支持轮中插话，本轮结束后自动续跑）", "Queue Follow-up (Enter · sent automatically after current turn)"))

                        if supportsSteer {
                            Button {
                                let composed = buildComposedMessage()
                                guard !composed.text.isEmpty || !composed.images.isEmpty else { return }
                                clearComposer()
                                appState.sendSteer(taskId: taskId, message: composed.text, images: composed.images)
                            } label: {
                                Image(systemName: "arrow.turn.down.right")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundStyle(isEmpty ? Color.secondary : Color.white)
                                    .frame(width: 28, height: 28)
                                    .background(isEmpty ? PiTaskTheme.surfaceElevated : PiTaskTheme.accent)
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isEmpty)
                            .help(L10n.t("实时纠偏（Enter · 立即插话引导当前轮）", "Steer Now (Enter · guide current turn immediately)"))
                        }

                        Button {
                            appState.abortStream(taskId: taskId)
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(PiTaskTheme.errorColor)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("中止当前生成", "Abort generation"))
                    } else {
                        Button {
                            submitComposer(taskId: taskId, status: status)
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(isEmpty ? Color.secondary : Color.white)
                                .frame(width: 30, height: 30)
                                .background(isEmpty ? PiTaskTheme.surfaceElevated : PiTaskTheme.accent)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isEmpty || status == .relaying)
                        .help(L10n.t("发送（Enter）", "Send (Enter)"))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(PiTaskTheme.cardBackground)
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(isComposerDropTargeted ? PiTaskTheme.accent : PiTaskTheme.strongBorder, lineWidth: isComposerDropTargeted ? 2 : 1)
            )
            .overlay {
                if isComposerDropTargeted {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(PiTaskTheme.accent.opacity(0.08))
                        .overlay {
                            Label(L10n.t("松开以添加图片或文件", "Drop images or files to attach"), systemImage: "plus.circle.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(PiTaskTheme.accent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(PiTaskTheme.cardBackground, in: Capsule())
                                .shadow(color: Color.black.opacity(0.12), radius: 6, y: 2)
                        }
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: Color.black.opacity(0.16), radius: 12, x: 0, y: 4)
            .onDrop(of: [.fileURL, .image], isTargeted: $isComposerDropTargeted) { providers in
                handleComposerDrop(providers: providers, taskId: taskId)
            }
            .frame(maxWidth: readingColumnMaxWidth)
            .padding(.leading, hasAnchorRail ? 44 : 24)
            .padding(.trailing, 24)
            .padding(.top, 6)
            .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
            if abs(floatingComposerTotalHeight - h) > 1 {
                floatingComposerTotalHeight = h
            }
        }
        .sheet(item: $previewImageItem) { item in
            ImageLightboxSheet(item: item)
        }
        .sheet(item: $previewFileItem) { item in
            LocalFilePreviewSheet(item: item)
        }
        .background {
            Button("") {
                captureBlankSnapshot(taskId: taskId)
            }
            .keyboardShortcut("d", modifiers: [.option, .shift, .command])
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func openLocalPathInApp(path: String, line: Int?, taskDir: String) {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        let modifiers = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Shift+Click: copy real path (with :line if present), even if the file was deleted/moved
        if modifiers.contains(.shift) {
            let formatted = line.map { "\(standardized):\($0)" } ?? standardized
            appState.copyLinkTarget(formatted)
            return
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized, isDirectory: &isDir) else {
            let name = URL(fileURLWithPath: standardized).lastPathComponent
            appState.showInfoNotice(
                L10n.t("文件或目录不存在：\(name)（按住 Shift 点击可复制路径）", "Path not found: \(name) (Shift+Click to copy path)"),
                durationSeconds: 4.5
            )
            return
        }

        // Option+Click: reveal in Finder
        if modifiers.contains(.option) {
            appState.revealLocalPathInFinder(standardized, openDirectoryDirectly: false)
            return
        }

        // Command+Click: open with global default Opener
        if modifiers.contains(.command) {
            appState.openLocalPathWithOpener(standardized)
            return
        }

        // 0. Directory -> open directly in Finder
        if isDir.boolValue {
            appState.revealLocalPathInFinder(standardized, openDirectoryDirectly: true)
            return
        }

        // 1. Image -> open immediately in in-window Lightbox
        if PiTaskAppState.isImageFile(path: standardized), let img = NSImage(contentsOfFile: standardized) {
            previewImageItem = MediaPreviewItem(
                title: URL(fileURLWithPath: standardized).lastPathComponent,
                image: img,
                filePath: standardized
            )
            return
        }

        // 2. File inside a bound repository -> open directly in standalone Code Window (Monaco) at file & line
        if let repoLoc = appState.boundRepositoryLocation(for: standardized) {
            appState.requestedCodeRepositoryID = repoLoc.repo.id
            appState.requestedCodeFileJump = (repoID: repoLoc.repo.id, relativePath: repoLoc.relativePath, line: line)
            openWindow(id: "code-workspace")
            return
        }

        // 3. File inside current task directory -> open in Task Inspector -> Files tab (auto-expands panel)
        let taskRoot = URL(fileURLWithPath: taskDir).standardizedFileURL.path
        let taskPrefix = taskRoot.hasSuffix("/") ? taskRoot : taskRoot + "/"
        if standardized.hasPrefix(taskPrefix) {
            appState.requestedInspectorFileURL = URL(fileURLWithPath: standardized)
            return
        }

        // 4. PDF -> open in Preview.app
        let ext = URL(fileURLWithPath: standardized).pathExtension.lowercased()
        if ext == "pdf" {
            appState.openLocalPathInPreviewApp(standardized)
            return
        }

        // 5. External Markdown -> open in standalone Markdown Reader window
        if ["md", "markdown", "mdx"].contains(ext),
           let content = try? String(contentsOfFile: standardized, encoding: .utf8)
        {
            let docId = appState.registerMarkdownReaderDocument(
                id: "file::\(standardized)",
                taskId: appState.selectedTaskId ?? "",
                markdown: content,
                baseDirectory: URL(fileURLWithPath: standardized).deletingLastPathComponent().path,
                timestamp: "",
                isLiveStreaming: false
            )
            openWindow(id: "markdown-reader", value: docId)
            return
        }

        // 6. Any other local file -> open in-window syntax-highlighted preview sheet
        previewFileItem = LocalFilePreviewItem(path: standardized, line: line)
    }

    private func buildComposedMessage() -> (text: String, images: [PiImageContent]) {
        let trimmed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !attachedPaths.isEmpty else { return (trimmed, []) }
        var images: [PiImageContent] = []
        var nonImagePaths: [String] = []
        for path in attachedPaths {
            if let img = PiTaskAppState.buildImageContent(fromFileAt: path) {
                images.append(img)
            } else {
                nonImagePaths.append(path)
            }
        }
        guard !nonImagePaths.isEmpty else {
            return (trimmed, images)
        }
        let refs = nonImagePaths.map { "[Attachment: \($0)]" }.joined(separator: "\n")
        let combined = trimmed.isEmpty ? refs : "\(trimmed)\n\n\(refs)"
        return (combined, images)
    }

    private func syncAttention(_ taskId: String) {
        guard appState.selectedTaskId == taskId else { return }
        let viewing = follow.following && windowActivity == .key
        appState.followingTaskId = viewing ? taskId : nil
    }

    private func resumeFollow(_ proxy: ScrollViewProxy, _ taskId: String) {
        follow.jumpToLatest()
        syncAttention(taskId)
        scheduleBottom(proxy, taskId, reason: "resume_follow")
    }

    private func scheduleBottom(_ proxy: ScrollViewProxy, _ taskId: String, reason: String? = nil) {
        guard appState.selectedTaskId == taskId, follow.following, !follow.interacting, pendingScroll == nil else { return }
        // A → B → A can queue two different readers for the same task ID.
        let ticket = UUID()
        pendingScroll = ticket
        DispatchQueue.main.async {
            guard pendingScroll == ticket else { return }
            pendingScroll = nil
            guard follow.following, !follow.interacting, appState.selectedTaskId == taskId else { return }
            if let reason {
                appState.recordStreamDiag("scroll_to_bottom", taskId: taskId, fields: [
                    "reason": .string(reason),
                    "offset": .number(latestScrollState.map { Self.round1($0.offset) } ?? -1),
                    "bottom": .number(latestScrollState.map { Self.round1($0.bottom) } ?? -1),
                    "content_h": .number(latestScrollState.map { Self.round1($0.contentHeight) } ?? -1),
                    "container_h": .number(latestScrollState.map { Self.round1($0.containerHeight) } ?? -1),
                ])
            }
            proxy.scrollTo("stream-bottom-\(taskId)", anchor: .bottom)
        }
    }

    private static func round1(_ value: CGFloat) -> Double {
        (Double(value) * 10.0).rounded() / 10.0
    }

    private func captureBlankSnapshot(taskId: String) {
        let timeline = appState.timelineByTask[taskId] ?? []
        let rows = appState.timelineByTask.rows(for: taskId)
        let visibleLimit = visibleRowLimitByTask[taskId] ?? StreamTimelineWindow.defaultInitialCount
        let visibleRange = StreamTimelineWindow.anchoredVisibleRange(
            totalCount: rows.count,
            visibleLimit: visibleLimit,
            anchoredStart: anchoredStartByTask[taskId]
        )
        let visibleCount = visibleRange.count
        let hiddenCount = visibleRange.lowerBound
        let status = appState.streamStatusByTask[taskId] ?? .stopped
        var fields: [String: JSONValue] = [
            "timeline_count": .number(Double(timeline.count)),
            "rows_count": .number(Double(rows.count)),
            "visible_rows": .number(Double(visibleCount)),
            "hidden_rows": .number(Double(hiddenCount)),
            "live_text_len": .number(Double(appState.streamingTextByTask[taskId]?.count ?? 0)),
            "live_thinking_len": .number(Double(appState.streamingThinkingByTask[taskId]?.count ?? 0)),
            "status": .string(String(describing: status)),
            "is_loaded": .bool(appState.timelineByTask.isLoaded(taskId)),
            "is_loading": .bool(appState.timelineByTask.isLoading(taskId)),
            "has_brief": .bool(appState.activeBrief != nil),
            "following": .bool(follow.following),
            "interacting": .bool(follow.interacting),
            "has_overflow": .bool(hasScrollableOverflow),
            "composer_h": .number(Self.round1(floatingComposerTotalHeight)),
            "stream_pane_w": .number(Self.round1(streamPaneWidth)),
            "last_entry_id": .string(timeline.last?.id ?? ""),
        ]
        if let s = latestScrollState {
            fields["offset"] = .number(Self.round1(s.offset))
            fields["bottom"] = .number(Self.round1(s.bottom))
            fields["remaining"] = .number(Self.round1(s.remaining))
            fields["content_h"] = .number(Self.round1(s.contentHeight))
            fields["container_h"] = .number(Self.round1(s.containerHeight))
            fields["visible_min_y"] = .number(Self.round1(s.visibleMinY))
            fields["visible_max_y"] = .number(Self.round1(s.visibleMaxY))
        }
        appState.recordStreamDiag("user_marked_blank", taskId: taskId, fields: fields)
        appState.showInfoNotice(L10n.t("已记录此刻对话诊断快照到 stream-diag.jsonl", "Saved stream diagnostic snapshot to stream-diag.jsonl"))
    }

    private func clearComposer() {
        suggestions.dismiss()
        sendRevision &+= 1
        composerText = ""
        attachedPaths = []
        composerHeight = 36
        if let tid = appState.selectedTaskId {
            draftTextByTask.removeValue(forKey: tid)
            draftAttachmentsByTask.removeValue(forKey: tid)
        }
    }

    private func submitComposer(taskId: String, status: TaskStreamStatus) {
        guard status != .relaying, status != .waitingInput, appState.isCompactingByTask[taskId] != true else { return }
        let composed = buildComposedMessage()
        guard !composed.text.isEmpty || !composed.images.isEmpty else { return }
        clearComposer()
        if status == .running {
            if appState.runtimeKind(for: taskId).supportsMidTurnSteer {
                appState.sendSteer(taskId: taskId, message: composed.text, images: composed.images)
            } else {
                appState.sendFollowUp(taskId: taskId, message: composed.text, images: composed.images)
            }
        } else {
            appState.sendPrompt(taskId: taskId, message: composed.text, images: composed.images)
        }
    }

    private func attachPastedImage(_ image: NSImage, taskId: String) {
        if let saved = appState.savePastedImageToTaskArtifacts(taskId: taskId, image: image) {
            if !attachedPaths.contains(saved) {
                attachedPaths.append(saved)
            }
        }
    }

    private func attachFileURLs(_ urls: [URL], taskId: String) {
        for url in urls {
            guard !url.hasDirectoryPath else { continue }
            if let copied = appState.copyAttachmentToTaskArtifacts(taskId: taskId, sourceURL: url) {
                if !attachedPaths.contains(copied) {
                    attachedPaths.append(copied)
                }
            }
        }
    }

    private func handleComposerDrop(providers: [NSItemProvider], taskId: String) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let resolvedURL: URL? = {
                        if let data = item as? Data {
                            return URL(dataRepresentation: data, relativeTo: nil)
                        }
                        return item as? URL
                    }()
                    guard let url = resolvedURL else { return }
                    DispatchQueue.main.async {
                        self.attachFileURLs([url], taskId: taskId)
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data, let image = NSImage(data: data) else { return }
                    DispatchQueue.main.async {
                        self.attachPastedImage(image, taskId: taskId)
                    }
                }
            }
        }
        return accepted
    }

    private func pickAttachment(taskId: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            attachFileURLs(panel.urls, taskId: taskId)
        }
    }
}

// MARK: - Right-Aligned User Bubble (Big Three Style)

private struct UserMessageBubble: View {
    let text: String
    let images: [PiImageContent]
    let timestamp: String
    let onPreviewImage: (MediaPreviewItem) -> Void
    @State private var isHovered = false
    @State private var copied = false
    @State private var showEnvelopeHeader = false

    var body: some View {
        let timeLabel = PiTaskTimeFormat.shortTimestamp(timestamp)
        let envelope = ParsedSystemPromptEnvelope.parse(text)
        HStack {
            Spacer(minLength: 90)
            VStack(alignment: .trailing, spacing: 6) {
                if !images.isEmpty {
                    MessageImagesGridView(images: images, onPreviewImage: onPreviewImage)
                }

                if let envelope {
                    envelopeBubbleContent(envelope)
                } else if !text.isEmpty {
                    Text(text)
                        .font(.system(size: 14))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(PiTaskTheme.surfaceElevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
                        )
                }

                HStack(spacing: 8) {
                    if !text.isEmpty {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                        } label: {
                            Label(copied ? L10n.t("已复制", "Copied") : L10n.t("复制", "Copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .opacity(isHovered || copied ? 1 : 0)
                        .animation(.easeInOut(duration: 0.12), value: isHovered)
                    }
                    if !timeLabel.isEmpty {
                        Text(timeLabel)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(maxWidth: 580, alignment: .trailing)
        }
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    private func envelopeBubbleContent(_ envelope: ParsedSystemPromptEnvelope) -> some View {
        let meta = systemPromptEnvelopeVisualMeta(for: envelope.kind)
        let isRelayOnly = envelope.kind == .structuredRelay
        let visibleBody = isRelayOnly ? "" : envelope.payloadBody
        let expandableText = isRelayOnly
            ? (envelope.payloadBody.isEmpty ? envelope.headerLine : "\(envelope.headerLine)\n\(envelope.payloadBody)")
            : envelope.headerLine

        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.14)) {
                    showEnvelopeHeader.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: meta.icon)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(meta.tint)
                    Text(meta.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(meta.tint)
                    Spacer(minLength: 8)
                    Text(showEnvelopeHeader ? L10n.t("收起指令", "Hide Prompt") : L10n.t("调度指令", "Prompt"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Image(systemName: showEnvelopeHeader ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showEnvelopeHeader {
                Text(verbatim: expandableText)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.035))
                    )
            }

            if !visibleBody.isEmpty {
                Text(visibleBody)
                    .font(.system(size: 13.5))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(PiTaskTheme.surfaceElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(meta.tint.opacity(0.25), lineWidth: 1)
        )
    }

}

func systemPromptEnvelopeVisualMeta(for kind: SystemPromptEnvelopeKind) -> (title: String, icon: String, tint: Color) {
    switch kind {
    case .taskDispatch:
        return (L10n.t("内部任务协作唤醒", "Internal Task Dispatch"), "arrow.triangle.branch", PiTaskTheme.accent)
    case .inboxAutoWake:
        return (L10n.t("收件箱自动唤醒", "Inbox Auto-Wake"), "bolt.badge.clock", PiTaskTheme.warnColor)
    case .subscriptionDelivery:
        return (L10n.t("订阅事件到达", "Subscription Delivery"), "antenna.radiowaves.left.and.right", PiTaskTheme.infoColor)
    case .subscriptionExpired:
        return (L10n.t("订阅等待超时", "Subscription Expired"), "clock.badge.exclamationmark", PiTaskTheme.warnColor)
    case .manualInboxFeed:
        return (L10n.t("处理未读收件箱", "Process Unread Inbox"), "tray.full", PiTaskModuleAccent.task.color)
    case .structuredRelay:
        return (L10n.t("结构化接力落盘检查", "Structured Relay Flush"), "bolt.horizontal.circle", PiTaskTheme.accent)
    }
}

// MARK: - Frameless Editorial Assistant Turn (Big Three Style)

private struct AssistantMessageView: View {
    let entryId: String
    let text: String
    let thinking: String
    let images: [PiImageContent]
    let timestamp: String
    let baseDirectory: String
    let onPreviewImage: (MediaPreviewItem) -> Void
    let onOpenLocalPath: (String, Int?) -> Void
    let onOpenMarkdownReader: (String, String, String) -> Void
    let appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow
    @State private var isHovered = false
    @State private var copied = false

    var body: some View {
        let timeLabel = PiTaskTimeFormat.shortTimestamp(timestamp)
        let shouldCollapse = !text.isEmpty && LongMarkdownDocumentPolicy.shouldCollapse(text)
        VStack(alignment: .leading, spacing: 5) {
            if !thinking.isEmpty {
                ThinkingBlockView(thinking: thinking)
            }
            if !images.isEmpty {
                MessageImagesGridView(images: images, onPreviewImage: onPreviewImage)
            }
            if shouldCollapse {
                LongMarkdownEntryCard(
                    text: text,
                    isStreaming: false,
                    onOpenReader: { onOpenMarkdownReader(entryId, text, timestamp) },
                    onCopyMarkdown: {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                )
            } else if !text.isEmpty {
                StreamingMarkdownView(
                    text,
                    baseDirectory: baseDirectory,
                    onPreviewImage: { title, img, path in
                        onPreviewImage(MediaPreviewItem(title: title, image: img, filePath: path))
                    },
                    onOpenLocalPath: onOpenLocalPath
                )
            }

            HStack(spacing: 10) {
                if !timeLabel.isEmpty {
                    Text(timeLabel)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                } label: {
                    Label(copied ? L10n.t("已复制", "Copied") : L10n.t("复制", "Copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .opacity(isHovered || copied ? 1 : 0)
                .animation(.easeInOut(duration: 0.12), value: isHovered)
                Spacer()
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { isHovered = $0 }
        .contextMenu {
            assistantContextMenuContent
        }
    }

    @ViewBuilder
    private var assistantContextMenuContent: some View {
        let links = StreamingMarkdownView.extractLinks(from: text, baseDirectory: baseDirectory)
        if links.count == 1, let only = links.first {
            Section(only.displayTitle) {
                linkContextMenuItems(for: only)
            }
            Divider()
        } else if links.count > 1 {
            Menu(L10n.t("链接操作（\(links.count)）", "Link Actions (\(links.count))")) {
                ForEach(links) { item in
                    Menu(item.displayTitle) {
                        linkContextMenuItems(for: item)
                    }
                }
            }
            Divider()
        }
        Button {
            appState.copyLinkTarget(text, label: L10n.t("消息内容", "Message"))
        } label: {
            Label(L10n.t("复制整条消息", "Copy Full Message"), systemImage: "doc.on.doc")
        }
    }

    @ViewBuilder
    private func linkContextMenuItems(for link: StreamingMarkdownView.MarkdownExtractedLink) -> some View {
        switch link.kind {
        case let .localFile(path, line):
            let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
            let fileName = URL(fileURLWithPath: path).lastPathComponent
            let taskRoot = URL(fileURLWithPath: baseDirectory).standardizedFileURL.path
            let taskPrefix = taskRoot.hasSuffix("/") ? taskRoot : taskRoot + "/"
            let isInTaskDir = path.hasPrefix(taskPrefix)
            let repoLoc = appState.boundRepositoryLocation(for: path)

            if link.exists {
                if let repoLoc {
                    Button {
                        appState.requestedCodeRepositoryID = repoLoc.repo.id
                        appState.requestedCodeFileJump = (repoID: repoLoc.repo.id, relativePath: repoLoc.relativePath, line: line)
                        openWindow(id: "code-workspace")
                    } label: {
                        Label(L10n.t("在独立代码窗打开", "Open in Code Window"), systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                }
                if isInTaskDir {
                    Button {
                        appState.requestedInspectorFileURL = URL(fileURLWithPath: path)
                    } label: {
                        Label(L10n.t("在任务面板打开", "Open in Task Panel"), systemImage: "sidebar.right")
                    }
                }
                if ["md", "markdown", "mdx"].contains(ext) {
                    Button {
                        if let content = try? String(contentsOfFile: path, encoding: .utf8) {
                            let docId = appState.registerMarkdownReaderDocument(
                                id: "file::\(path)",
                                taskId: appState.selectedTaskId ?? "",
                                markdown: content,
                                baseDirectory: URL(fileURLWithPath: path).deletingLastPathComponent().path,
                                timestamp: "",
                                isLiveStreaming: false
                            )
                            openWindow(id: "markdown-reader", value: docId)
                        }
                    } label: {
                        Label(L10n.t("在独立阅读窗打开", "Open in Reader Window"), systemImage: "macwindow")
                    }
                }
                Button {
                    appState.openLocalPathInPreviewApp(path)
                } label: {
                    Label(L10n.t("用 Preview.app 打开", "Open in Preview.app"), systemImage: "eye")
                }
                let defaultOpener = appState.config.openers.first(where: { $0.id == appState.config.defaultOpenerId })
                Button {
                    appState.openLocalPathWithOpener(path)
                } label: {
                    Label(
                        L10n.t("用 \(defaultOpener?.name ?? "默认编辑器") 打开", "Open with \(defaultOpener?.name ?? "Default Opener")"),
                        systemImage: "arrow.up.forward.app"
                    )
                }
                let installedOpeners = appState.config.openers.filter { $0.isAvailableOnCurrentMac() }
                if !installedOpeners.isEmpty {
                    Menu(L10n.t("打开方式", "Open With")) {
                        ForEach(installedOpeners) { opener in
                            Button(opener.name) {
                                appState.openLocalPathWithOpener(path, openerId: opener.id)
                            }
                        }
                        Divider()
                        Button(L10n.t("系统默认应用", "System Default App")) {
                            NSWorkspace.shared.open(URL(fileURLWithPath: path))
                        }
                    }
                }
                Button {
                    appState.revealLocalPathInFinder(path)
                } label: {
                    Label(L10n.t("在 Finder 中显示", "Reveal in Finder"), systemImage: "folder")
                }
                Divider()
            } else {
                Text(L10n.t("文件不存在", "File not found"))
            }

            Button {
                appState.copyLinkTarget(path, label: fileName)
            } label: {
                Label(L10n.t("复制完整路径", "Copy Full Path"), systemImage: "doc.on.doc")
            }
            if let line {
                Button {
                    appState.copyLinkTarget("\(path):\(line)", label: "\(fileName):\(line)")
                } label: {
                    Label(L10n.t("复制路径及行号 (:\(line))", "Copy Path with Line (:\(line))"), systemImage: "number")
                }
            }
            Button {
                appState.copyLinkTarget(fileName, label: fileName)
            } label: {
                Label(L10n.t("复制文件名", "Copy File Name"), systemImage: "textformat")
            }

        case let .localDirectory(path):
            let dirName = URL(fileURLWithPath: path).lastPathComponent
            if link.exists {
                Button {
                    appState.revealLocalPathInFinder(path, openDirectoryDirectly: true)
                } label: {
                    Label(L10n.t("在 Finder 中打开", "Open in Finder"), systemImage: "folder")
                }
                let defaultOpener = appState.config.openers.first(where: { $0.id == appState.config.defaultOpenerId })
                Button {
                    appState.openLocalPathWithOpener(path)
                } label: {
                    Label(
                        L10n.t("用 \(defaultOpener?.name ?? "默认编辑器") 打开", "Open with \(defaultOpener?.name ?? "Default Opener")"),
                        systemImage: "arrow.up.forward.app"
                    )
                }
                Button {
                    appState.openLocalPathWithOpener(path, openerId: appState.config.defaultTerminalOpenerId)
                } label: {
                    Label(L10n.t("在默认终端中打开", "Open in Terminal"), systemImage: "terminal")
                }
                Divider()
            }
            Button {
                appState.copyLinkTarget(path, label: dirName.isEmpty ? path : dirName)
            } label: {
                Label(L10n.t("复制目录路径", "Copy Directory Path"), systemImage: "doc.on.doc")
            }

        case let .webURL(url):
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                Label(L10n.t("在默认浏览器中打开", "Open in Browser"), systemImage: "safari")
            }
            Button {
                appState.copyLinkTarget(url.absoluteString, label: url.host ?? url.absoluteString)
            } label: {
                Label(L10n.t("复制链接地址", "Copy URL"), systemImage: "link")
            }
        }
    }
}

// MARK: - Isolated Empty Placeholder & Live Streaming Views

private struct StreamEmptyPlaceholderView: View {
    @Bindable var appState: PiTaskAppState
    let taskId: String
    let title: String

    var body: some View {
        let liveText = appState.streamingTextByTask[taskId] ?? ""
        let liveThinking = appState.streamingThinkingByTask[taskId] ?? ""
        let activeRuntime = appState.runtimeKind(for: taskId)
        let isBusy = (appState.streamStatusByTask[taskId]?.isBusy ?? false) || appState.switchingModelTasks.contains(taskId)
        if liveText.isEmpty && liveThinking.isEmpty {
            VStack(spacing: 14) {
                PiTaskEmptyState(
                    icon: activeRuntime == .pi ? "bubble.left.and.text.bubble.right" : activeRuntime.iconName,
                    title: appState.isTemporarySession(taskId)
                        ? L10n.catalog("Temporary Session")
                        : L10n.t("开始推进「\(title)」", "Start \"\(title)\""),
                    subtitle: appState.isTemporarySession(taskId)
                        ? L10n.catalog("Ask a question or mention a project by name. Enter sends, Shift+Enter adds a line.")
                        : L10n.t("单任务单连续流 · 过程文件隔离在任务目录内，Enter 发送，Shift+Enter 换行。", "One Task, One Stream · Press Enter to send, Shift+Enter for newline."),
                    accent: PiTaskModuleAccent.task.color
                )

                VStack(spacing: 6) {
                    HStack(spacing: 4) {
                        ForEach(AgentRuntimeKind.allCases, id: \.rawValue) { kind in
                            let selected = (activeRuntime == kind)
                            Button {
                                appState.switchEmptyConversationRuntime(taskId: taskId, to: kind)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: kind.iconName)
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text(kind.shortName)
                                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                }
                                .foregroundStyle(selected ? .white : .secondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    selected ? PiTaskTheme.accent : Color.clear,
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isBusy)
                        }
                    }
                    .padding(3)
                    .background(PiTaskTheme.surfaceElevated, in: Capsule())
                    .overlay(Capsule().stroke(PiTaskTheme.subtleBorder, lineWidth: 1))

                    Text(L10n.t("发送首条消息前可点击直接切换引擎", "Click to switch runtime before sending the first message"))
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.top, 44)
        }
    }
}

private struct LiveRunningActivity: Equatable {
    let bucket: String
    let title: String
    let count: Int
}

private struct LiveAssistantStreamView: View {
    private static let tickerRowHeight: CGFloat = 26

    @Bindable var appState: PiTaskAppState
    let taskId: String
    let taskDir: String
    let status: TaskStreamStatus
    let hasTimelineEntries: Bool
    let liveTopGap: CGFloat
    let liveRunningActivity: LiveRunningActivity?
    let onPreviewImage: (_ title: String, _ image: NSImage, _ filePath: String?) -> Void
    let onOpenLocalPath: (_ path: String, _ line: Int?) -> Void
    let onOpenMarkdownReader: (_ liveText: String) -> Void

    @State private var showLiveThinkingDetail = false

    private static func latestThinkingLine(from raw: String) -> String {
        let lines = raw.components(separatedBy: .newlines)
        for line in lines.reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            var stripped = trimmed
            while let first = stripped.first, first == "#" || first == "*" || first == "-" || first == ">" {
                stripped.removeFirst()
                stripped = stripped.trimmingCharacters(in: .whitespaces)
            }
            let single = StreamTimelineRow.singleLineActivityTitle(stripped.isEmpty ? trimmed : stripped, maxLength: 180)
            if !single.isEmpty { return single }
        }
        return L10n.t("正在思考…", "Thinking…")
    }

    var body: some View {
        let liveText = appState.streamingTextByTask[taskId] ?? ""
        let liveThinking = appState.streamingThinkingByTask[taskId] ?? ""
        if hasTimelineEntries || status == .running || !liveText.isEmpty || !liveThinking.isEmpty || liveRunningActivity != nil {
            let shouldCollapse = !liveText.isEmpty && LongMarkdownDocumentPolicy.shouldCollapse(liveText)
            VStack(alignment: .leading, spacing: 6) {
                if !liveText.isEmpty {
                    if !liveThinking.isEmpty {
                        ThinkingBlockView(thinking: liveThinking)
                    }
                    if shouldCollapse {
                        LongMarkdownEntryCard(
                            text: liveText,
                            isStreaming: status == .running,
                            onOpenReader: { onOpenMarkdownReader(liveText) },
                            onCopyMarkdown: {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(liveText, forType: .string)
                            }
                        )
                    } else {
                        StreamingMarkdownView(
                            liveText,
                            baseDirectory: taskDir,
                            isStreaming: status == .running,
                            onPreviewImage: onPreviewImage,
                            onOpenLocalPath: onOpenLocalPath
                        )
                    }
                    Group {
                        if status == .running {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(L10n.t("正在生成…", "Generating…"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Color.clear
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: Self.tickerRowHeight, maxHeight: Self.tickerRowHeight, alignment: .leading)
                } else if let active = liveRunningActivity {
                    HStack(spacing: 7) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(active.bucket == "step" ? L10n.t("步骤", "step") : active.bucket)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(PiTaskTheme.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(PiTaskTheme.accent.opacity(0.12), in: Capsule())
                        Text(verbatim: active.title)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        if active.count > 1 {
                            Text("+\(active.count - 1)")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: Self.tickerRowHeight, maxHeight: Self.tickerRowHeight, alignment: .leading)
                } else if !liveThinking.isEmpty {
                    let headline = Self.latestThinkingLine(from: liveThinking)
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            showLiveThinkingDetail.toggle()
                        }
                    } label: {
                        HStack(spacing: 7) {
                            if status == .running {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            Text(L10n.t("思考", "Thinking"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(PiTaskTheme.surfaceElevated, in: Capsule())
                            Text(verbatim: headline)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(showLiveThinkingDetail ? 90 : 0))
                        }
                        .frame(maxWidth: .infinity, minHeight: Self.tickerRowHeight, maxHeight: Self.tickerRowHeight, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showLiveThinkingDetail {
                        ThinkingBlockView(thinking: liveThinking)
                    }
                } else if status == .running {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(appState.retryProgressByTask[taskId].map { L10n.t("Pi 正在自动重试 \($0)…", "Pi retrying \($0)…") } ?? L10n.t("正在思考…", "Thinking…"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: Self.tickerRowHeight, maxHeight: Self.tickerRowHeight, alignment: .leading)
                } else {
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: Self.tickerRowHeight, maxHeight: Self.tickerRowHeight, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, liveText.isEmpty ? 8 : liveTopGap)
        }
    }
}

// MARK: - Isolated Equatable History Rows (Windowed + Zero-Redraw During Streaming/Typing)

private struct TimelineHistoryRowsView: View, Equatable {
    let taskId: String
    let taskDir: String
    let timeline: [StreamTimelineEntry]
    let visibleRows: [StreamTimelineRow]
    let hiddenRowCount: Int
    let lastContextBoundaryIndex: Int?
    let highlightedEntryId: String?
    let isStreamRunning: Bool
    let onLoadEarlier: () -> Void
    let onPreviewImage: (MediaPreviewItem) -> Void
    let onOpenLocalPath: (String, Int?) -> Void
    let onOpenOutput: (String?) -> Void
    let onOpenSubscription: (String?) -> Void
    let onOpenMarkdownReader: (String, String, String) -> Void
    let appState: PiTaskAppState
    let failureHint: (String) -> String

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.taskId == rhs.taskId
            && lhs.taskDir == rhs.taskDir
            && lhs.hiddenRowCount == rhs.hiddenRowCount
            && lhs.lastContextBoundaryIndex == rhs.lastContextBoundaryIndex
            && lhs.highlightedEntryId == rhs.highlightedEntryId
            && lhs.isStreamRunning == rhs.isStreamRunning
            && lhs.visibleRows == rhs.visibleRows
            && lhs.timeline == rhs.timeline
    }

    var body: some View {
        if hiddenRowCount > 0 {
            let nextBatch = min(hiddenRowCount, StreamTimelineWindow.loadMoreStep)
            HStack {
                Spacer(minLength: 0)
                Button(action: onLoadEarlier) {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 11, weight: .medium))
                        Text(L10n.t(
                            "加载更早的 \(nextBatch) 条记录（共折叠 \(hiddenRowCount) 条）",
                            "Load \(nextBatch) earlier items (\(hiddenRowCount) hidden)"
                        ))
                        .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(PiTaskTheme.surfaceElevated.opacity(0.6), in: Capsule())
                    .overlay(Capsule().stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
            }
            .padding(.bottom, 12)
        }

        ForEach(Array(visibleRows.enumerated()), id: \.element.id) { idx, row in
            let entry = timeline[row.range.lowerBound]
            let previousRow = idx > 0 ? visibleRows[idx - 1] : nil
            let topGap = Self.timelineRowTopSpacing(row: row, entry: entry, previousRow: previousRow, timeline: timeline)
            let isBeforeContextBoundary = lastContextBoundaryIndex.map { row.range.lowerBound < $0 } ?? false
            let entriesSlice = Array(timeline[row.range])
            TimelineHistoryRowItemView(
                row: row,
                entries: entriesSlice,
                taskDir: taskDir,
                topGap: topGap,
                isBeforeContextBoundary: isBeforeContextBoundary,
                isHighlighted: highlightedEntryId == entry.id,
                isLiveTail: isStreamRunning && idx == visibleRows.count - 1,
                onPreviewImage: onPreviewImage,
                onOpenLocalPath: onOpenLocalPath,
                onOpenOutput: onOpenOutput,
                onOpenSubscription: onOpenSubscription,
                onOpenMarkdownReader: onOpenMarkdownReader,
                appState: appState,
                failureHint: failureHint
            )
            .equatable()
            .id(entry.id)
        }
    }

    static func isCompactActivityRow(_ row: StreamTimelineRow, in timeline: [StreamTimelineEntry]) -> Bool {
        if row.isGroup { return true }
        switch timeline[row.range.lowerBound] {
        case .toolActivity:
            return true
        case let .message(_, _, role, text, thinking, images, _):
            return role == "assistant" && text.isEmpty && images.isEmpty && !thinking.isEmpty
        default:
            return false
        }
    }

    private static func timelineRowTopSpacing(
        row: StreamTimelineRow,
        entry: StreamTimelineEntry,
        previousRow: StreamTimelineRow?,
        timeline: [StreamTimelineEntry]
    ) -> CGFloat {
        guard let previousRow else { return 0 }
        let currentCompact = isCompactActivityRow(row, in: timeline)
        let previousCompact = isCompactActivityRow(previousRow, in: timeline)
        if currentCompact && previousCompact { return 3 }
        if currentCompact || previousCompact {
            if case let .message(_, _, role, _, _, _, _) = entry, role == "user" {
                return 16
            }
            if case let .message(_, _, role, _, _, _, _) = timeline[previousRow.range.lowerBound], role == "user" {
                return 12
            }
            return 8
        }
        return 16
    }
}

private struct TimelineHistoryRowItemView: View, Equatable {
    let row: StreamTimelineRow
    let entries: [StreamTimelineEntry]
    let taskDir: String
    let topGap: CGFloat
    let isBeforeContextBoundary: Bool
    let isHighlighted: Bool
    let isLiveTail: Bool
    let onPreviewImage: (MediaPreviewItem) -> Void
    let onOpenLocalPath: (String, Int?) -> Void
    let onOpenOutput: (String?) -> Void
    let onOpenSubscription: (String?) -> Void
    let onOpenMarkdownReader: (String, String, String) -> Void
    let appState: PiTaskAppState
    let failureHint: (String) -> String

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row
            && lhs.entries == rhs.entries
            && lhs.taskDir == rhs.taskDir
            && lhs.topGap == rhs.topGap
            && lhs.isBeforeContextBoundary == rhs.isBeforeContextBoundary
            && lhs.isHighlighted == rhs.isHighlighted
            && lhs.isLiveTail == rhs.isLiveTail
    }

    var body: some View {
        let hidePureRunningTail = isLiveTail && row.runningCount > 0 && row.completedStepCount == 0
        if !hidePureRunningTail {
            Group {
                if row.isGroup || (isLiveTail && row.completedStepCount > 0 && row.runningCount > 0) {
                    ExecutionSummaryRow(row: row, hideLiveIndicator: isLiveTail) {
                        ForEach(entries) { step in
                            timelineEntryView(step)
                        }
                    }
                } else if let first = entries.first {
                    timelineEntryView(first)
                }
            }
            .padding(.top, topGap)
            .padding(.leading, isBeforeContextBoundary ? 10 : 0)
            .overlay(alignment: .leading) {
                if isBeforeContextBoundary {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.secondary.opacity(0.22))
                        .frame(width: 2)
                }
            }
            .opacity(isBeforeContextBoundary && !isHighlighted ? 0.72 : 1.0)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isHighlighted ? PiTaskTheme.accent.opacity(0.65) : Color.clear, lineWidth: 2)
                    .padding(-4)
            )
            .animation(.easeOut(duration: 0.25), value: isHighlighted)
        }
    }

    @ViewBuilder
    private func timelineEntryView(_ entry: StreamTimelineEntry) -> some View {
        switch entry {
        case let .message(_, _, role, text, thinking, images, timestamp):
            if role == "user" {
                UserMessageBubble(text: text, images: images, timestamp: timestamp) { item in
                    onPreviewImage(item)
                }
            } else if role == "notice" {
                let isErr = thinking == "error"
                let isWarn = thinking == "warning"
                let tint: Color = isErr ? PiTaskTheme.errorColor : (isWarn ? PiTaskTheme.warnColor : PiTaskTheme.accent)
                let icon = isErr ? "xmark.circle.fill" : (isWarn ? "exclamationmark.triangle.fill" : "info.circle.fill")
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tint)
                        .padding(.top, 2)
                    Text(verbatim: text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(isErr ? PiTaskTheme.errorColor : .primary)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 10)
                .padding(.vertical, 4)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(tint.opacity(0.45))
                        .frame(width: 2)
                }
            } else if role == "error" {
                VStack(alignment: .leading, spacing: 6) {
                    Label(L10n.t("模型调用失败", "Agent request failed"), systemImage: "exclamationmark.triangle.fill")
                        .font(.headline).foregroundStyle(PiTaskTheme.errorColor)
                    Text(verbatim: text).font(.body.monospaced()).textSelection(.enabled)
                    Text(failureHint(text)).font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(PiTaskTheme.errorColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            } else {
                AssistantMessageView(
                    entryId: entry.id,
                    text: text,
                    thinking: thinking,
                    images: images,
                    timestamp: timestamp,
                    baseDirectory: taskDir,
                    onPreviewImage: onPreviewImage,
                    onOpenLocalPath: onOpenLocalPath,
                    onOpenMarkdownReader: onOpenMarkdownReader,
                    appState: appState
                )
            }

        case let .toolActivity(_, _, toolName, summary, isPiTaskTool, isError, images, _):
            VStack(alignment: .leading, spacing: 8) {
                if isPiTaskTool {
                    PiTaskToolCapsuleView(
                        toolName: toolName,
                        summary: summary,
                        isError: isError,
                        openOutput: onOpenOutput,
                        openSubscription: onOpenSubscription
                    )
                } else {
                    StandardToolActivityRow(toolName: toolName, summary: summary, isError: isError)
                }
                if !images.isEmpty {
                    MessageImagesGridView(images: images) { item in
                        onPreviewImage(item)
                    }
                    .padding(.leading, 4)
                }
            }

        case let .relayDivider(_, segIdx, relayReason, handoffNote, handoff, handoffSource, injectedPreview, _):
            RelayDividerView(
                segmentIndex: segIdx,
                relayReason: relayReason,
                handoffNote: handoffNote,
                handoff: handoff,
                handoffSource: handoffSource,
                injectedContextPreview: injectedPreview
            )

        case let .compactionDivider(_, _, summary, _):
            CompactionDividerView(summary: summary)
        }
    }
}

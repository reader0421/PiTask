import AppKit
import PiTaskCore
import PiTaskDesignSystem

extension PiTaskAppState {
    func setSessionHotKey(_ enabled: Bool) {
        if !enabled { sessionHotKey.disable() }
        sessionHotKeyEnabled = enabled && sessionHotKey.enable()
        if enabled && !sessionHotKeyEnabled {
            errorBanner = L10n.t("全局快捷键无法注册，请检查快捷键冲突。", "Global shortcut unavailable. Check for conflicts.")
        }
        UserDefaults.standard.set(sessionHotKeyEnabled, forKey: "PiTask.globalSessionShortcut")
    }

    func rememberProjects(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        recentProjectIds = Array((ids + recentProjectIds.filter { !ids.contains($0) }).prefix(6))
        UserDefaults.standard.set(recentProjectIds, forKey: "PiTask.recentProjects")
    }

    func isTemporarySession(_ id: String) -> Bool {
        temporarySessions.contains { $0.id == id }
    }

    func isSessionProtected(_ id: String) -> Bool {
        changingSessions.contains(id) || pendingTemporaryPrompts.contains(id) || switchingModelTasks.contains(id)
            || streamStatusByTask[id]?.isBusy == true || isCompactingByTask[id] == true
            || pendingUIRequestsByTask[id]?.isEmpty == false
            || allSecretSlots.contains { $0.taskId == id && $0.status == .pending }
    }

    func runtimeKind(for taskId: String) -> AgentRuntimeKind {
        if let cached = runtimeKindByTask[taskId] {
            return cached
        }
        return runtime.segmentStore.runtimeKind(for: taskId)
    }

    func createTemporarySession(runtime runtimeKind: AgentRuntimeKind? = nil) {
        let effectiveRuntime = runtimeKind ?? preferredTemporaryRuntime
        if let explicitRuntime = runtimeKind {
            preferredTemporaryRuntime = explicitRuntime
            UserDefaults.standard.set(explicitRuntime.rawValue, forKey: "PiTask.preferredTemporaryRuntime")
        }
        do {
            let session = try env.sessions.create()
            try runtime.segmentStore.ensureActiveSegment(taskId: session.id, runtime: effectiveRuntime)
            runtimeKindByTask[session.id] = effectiveRuntime
            temporarySessions = try env.sessions.list()
            selectedTaskId = session.id
            loadPiCapabilities(for: session.id, force: true)
        } catch { errorBanner = error.localizedDescription }
    }

    func touchTemporarySession(_ id: String, message: String?) {
        guard !changingSessions.contains(id) else { return }
        do {
            try env.sessions.touch(id, firstMessage: message)
            temporarySessions = try env.sessions.list()
            if activeBrief?.task.id == id, let session = temporarySessions.first(where: { $0.id == id }) {
                activeBrief?.task.title = session.title
            }
        } catch { errorBanner = error.localizedDescription }
    }

    func toggleSessionPin(_ id: String) {
        do {
            let current = try env.sessions.require(id)
            try env.sessions.setPinned(id, pinned: !current.pinned)
            temporarySessions = try env.sessions.list()
        } catch { errorBanner = error.localizedDescription }
    }

    func setReferencedProjects(_ id: String, projectIds: [String]) {
        guard !changingSessions.contains(id) else { return }
        do {
            try env.sessions.setProjects(id, projectIds: projectIds)
            rememberProjects(projectIds.filter { !referencedProjectIds.contains($0) })
            temporarySessions = try env.sessions.list()
            if selectedTaskId == id { reloadSelectedTaskContext() }
            if runtimeKind(for: id).usesExternalMCPServer {
                Task {
                    if await runtime.status(for: id) == .idle {
                        await runtime.stopSession(taskId: id)
                    }
                }
            }
        } catch { errorBanner = error.localizedDescription }
    }

    // A CLI or tool may ask for a sheet, never authorize promotion. Don't steal
    // focus from another conversation, or promote before the requesting run ends.
    func presentPendingPromotion() {
        guard let id = selectedTaskId, pendingSessionPromotions.contains(id),
              isTemporarySession(id), !isSessionProtected(id), promotionRequestId == nil else { return }
        pendingSessionPromotions.remove(id)
        promotionRequestId = id
    }

    func promoteTemporarySession(_ id: String, title: String, projectId: String, projectIds: [String]) {
        closeTemporary(id, action: .promote(title: title, projectId: projectId, projectIds: projectIds))
    }

    func discardTemporarySession(_ id: String) {
        closeTemporary(id, action: .discard)
    }

    func cleanExpiredSessions() {
        guard sessionRetentionDays > 0 else { return }
        do {
            for item in try env.sessions.expirationCandidates(days: sessionRetentionDays) {
                guard item.id != selectedTaskId, !isSessionProtected(item.id),
                      !pendingSessionPromotions.contains(item.id), promotionRequestId != item.id else { continue }
                closeTemporary(item.id, action: .expire(days: sessionRetentionDays))
            }
        } catch { errorBanner = error.localizedDescription }
    }

    private func closeTemporary(_ id: String, action: TemporarySessionAction) {
        guard isTemporarySession(id), !isSessionProtected(id) else {
            errorBanner = L10n.t("请等待会话结束并处理待确认请求。", "Wait for the session to finish and resolve pending requests.")
            return
        }
        changingSessions.insert(id)
        Task {
            defer { changingSessions.remove(id) }
            do {
                if case .expire(let days) = action, selectedTaskId == id || sessionRetentionDays != days { return }
                let current = await runtime.existingSession(for: id)
                let provider = await current?.lastProvider ?? ""
                let model = await current?.lastModelId ?? ""
                let promoted = try await runtime.closeTemporarySession(id, action: action)
                guard try !env.sessions.contains(id) else { reloadAll(); return }
                evictTemporarySession(id)
                if let promoted {
                    if selectedTaskId == id {
                        projectFilter = .all
                        statusFilter = .activeAndTodo
                        selectedTaskId = promoted.id
                    }
                    reloadAll()
                    if !provider.isEmpty && !model.isEmpty {
                        let session = try await runtime.session(for: promoted.id)
                        let actual = try await session.getStateSnapshot()
                        if actual.provider != provider || actual.modelId != model {
                            try await session.setModel(provider: provider, modelId: model)
                        }
                        await refreshLiveModelLabel(for: promoted.id)
                    }
                } else {
                    if selectedTaskId == id { selectedTaskId = nil }
                    reloadAll()
                }
            } catch {
                reloadAll()
                errorBanner = error.localizedDescription
            }
        }
    }

    private func evictTemporarySession(_ id: String) {
        evictTimeline(id)
        temporarySessions.removeAll { $0.id == id }
        pendingSessionPromotions.remove(id)
        if promotionRequestId == id { promotionRequestId = nil }
        streamStatusByTask[id] = nil
        taskAttentionByTask[id] = nil
        streamingTextByTask[id] = nil
        streamingThinkingByTask[id] = nil
        sessionStatsByTask[id] = nil
        usageByTask[id] = nil
        pendingUIRequestsByTask[id] = nil
        retryProgressByTask[id] = nil
        isCompactingByTask[id] = nil
        autoCompactionEnabledByTask[id] = nil
        promptInspectArmedByTask[id] = nil
        promptInspectHasSnapshotByTask[id] = nil
        for ext in ["arm", "json"] {
            try? FileManager.default.removeItem(at: env.paths.tmpDir.appendingPathComponent("prompt-inspect-\(id).\(ext)"))
        }
    }

    func dispatchWorkspaceHook(event: String, projectId: String = "", taskId: String, payload: [String: JSONValue] = [:]) {
        guard !isTemporarySession(taskId), !changingSessions.contains(taskId),
              (try? env.tasks.getTask(taskId)) != nil else { return }
        hooks.dispatch(event: event, projectId: projectId, taskId: taskId, payload: payload)
    }
}

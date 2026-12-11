import Foundation

/// Coalesced streaming delta payload pushed to subscribers at up to ~30fps (`33ms` window),
/// preventing high-frequency `message_update` / `tool_execution_update` bursts from overwhelming `@MainActor`.
public struct CoalescedDeltaBatch: Sendable, Equatable {
    public var textDelta: String
    public var thinkingDelta: String
    public var toolPartialUpdates: [String: String] // toolCallId -> appended output chunk

    public var isEmpty: Bool {
        textDelta.isEmpty && thinkingDelta.isEmpty && toolPartialUpdates.isEmpty
    }

    public init(textDelta: String = "", thinkingDelta: String = "", toolPartialUpdates: [String: String] = [:]) {
        self.textDelta = textDelta
        self.thinkingDelta = thinkingDelta
        self.toolPartialUpdates = toolPartialUpdates
    }
}

/// Actor-isolated 30fps (`33ms`) delta coalescer with immediate boundary flushing.
public actor DeltaCoalescer {
    public let intervalNanoseconds: UInt64
    private let onFlush: @Sendable (CoalescedDeltaBatch) async -> Void

    private var pendingText = ""
    private var pendingThinking = ""
    private var pendingToolUpdates: [String: String] = [:]
    private var flushTask: Task<Void, Never>?

    public init(
        intervalMilliseconds: UInt64 = 33,
        onFlush: @escaping @Sendable (CoalescedDeltaBatch) async -> Void
    ) {
        self.intervalNanoseconds = intervalMilliseconds * 1_000_000
        self.onFlush = onFlush
    }

    public func appendText(_ delta: String) {
        guard !delta.isEmpty else { return }
        pendingText += delta
        scheduleFlushIfNeeded()
    }

    public func appendThinking(_ delta: String) {
        guard !delta.isEmpty else { return }
        pendingThinking += delta
        scheduleFlushIfNeeded()
    }

    public func appendToolUpdate(toolCallId: String, partial: String) {
        guard !partial.isEmpty else { return }
        pendingToolUpdates[toolCallId, default: ""] += partial
        scheduleFlushIfNeeded()
    }

    /// Immediately flushes all buffered deltas (must be called before boundary events
    /// such as `message_end`, `tool_execution_start`, `tool_execution_end`, `extension_ui_request`, `turn_end`).
    public func flushNow() async {
        flushTask?.cancel()
        flushTask = nil
        let batch = drainBatch()
        if !batch.isEmpty {
            await onFlush(batch)
        }
    }

    public func cancel() {
        flushTask?.cancel()
        flushTask = nil
        _ = drainBatch()
    }

    private func scheduleFlushIfNeeded() {
        guard flushTask == nil else { return }
        let delay = intervalNanoseconds
        flushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            await self?.timerFired()
        }
    }

    private func timerFired() async {
        flushTask = nil
        let batch = drainBatch()
        if !batch.isEmpty {
            await onFlush(batch)
        }
    }

    private func drainBatch() -> CoalescedDeltaBatch {
        let batch = CoalescedDeltaBatch(
            textDelta: pendingText,
            thinkingDelta: pendingThinking,
            toolPartialUpdates: pendingToolUpdates
        )
        pendingText.removeAll(keepingCapacity: true)
        pendingThinking.removeAll(keepingCapacity: true)
        pendingToolUpdates.removeAll(keepingCapacity: true)
        return batch
    }
}

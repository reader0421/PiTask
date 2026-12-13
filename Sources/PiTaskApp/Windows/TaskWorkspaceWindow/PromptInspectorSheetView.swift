import AppKit
import Foundation
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct PromptInspectMessageItem: Codable, Identifiable, Equatable {
    var index: Int
    var role: String
    var preview: String
    var content: String
    var charCount: Int

    var id: Int { index }

    enum CodingKeys: String, CodingKey {
        case index
        case role
        case preview
        case content
        case charCount = "char_count"
    }
}

struct PromptInspectSnapshot: Codable, Equatable {
    var capturedAt: String
    var taskId: String
    var model: String
    var providerFormat: String
    var systemPrompt: String
    var systemPromptChars: Int
    var messageCount: Int
    var messages: [PromptInspectMessageItem]
    var rawPayloadJSON: String
    var rawPayloadBytes: Int

    enum CodingKeys: String, CodingKey {
        case capturedAt = "captured_at"
        case taskId = "task_id"
        case model
        case providerFormat = "provider_format"
        case systemPrompt = "system_prompt"
        case systemPromptChars = "system_prompt_chars"
        case messageCount = "message_count"
        case messages
        case rawPayloadJSON = "raw_payload_json"
        case rawPayloadBytes = "raw_payload_bytes"
    }
}

enum PromptInspectCaptureMode: String {
    case off
    case once
    case continuous
}

struct PromptInspectorSheetView: View {
    @Bindable var appState: PiTaskAppState
    let taskId: String
    @Binding var isPresented: Bool

    private enum InspectorTab: String, CaseIterable, Identifiable {
        case systemPrompt
        case messages
        case rawJSON
        var id: String { rawValue }
    }

    @State private var selectedTab: InspectorTab = .systemPrompt
    @State private var snapshot: PromptInspectSnapshot?
    @State private var captureMode: PromptInspectCaptureMode = .off
    @State private var expandedMessageIndices: Set<Int> = []
    @State private var copiedFeedback = false
    @State private var pollTimer: Timer?

    private var armURL: URL {
        appState.env.paths.tmpDir.appendingPathComponent("prompt-inspect-\(taskId).arm", isDirectory: false)
    }

    private var snapshotURL: URL {
        appState.env.paths.tmpDir.appendingPathComponent("prompt-inspect-\(taskId).json", isDirectory: false)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if let snapshot {
                metaStrip(snapshot)
                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
                tabBar(snapshot)
                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
                contentBody(snapshot)
            } else {
                emptyState
            }
        }
        .frame(width: 880, height: 640)
        .background(PiTaskTheme.canvasBackground)
        .onAppear {
            reloadState()
            startPolling()
        }
        .onDisappear {
            pollTimer?.invalidate()
            pollTimer = nil
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "ladybug.fill")
                .font(.system(size: 14))
                .foregroundStyle(PiTaskTheme.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("调试：完整提示词与请求检视器", "Debug: Full Prompt & Provider Request Inspector"))
                    .font(.system(size: 14, weight: .semibold))
                Text(L10n.t(
                    "基于 Pi before_provider_request 钩子按需捕获（自动脱敏与裁剪图片 Base64，仅存临时目录、退出即清）。",
                    "Captures exact final provider payload via Pi before_provider_request (redacted, ephemeral temp file only)."
                ))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            Spacer()

            // Arm next request (one-shot)
            Button {
                if captureMode == .once {
                    setCaptureMode(.off)
                } else {
                    setCaptureMode(.once)
                }
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(captureMode == .once ? PiTaskTheme.warnColor : PiTaskTheme.accent)
                        .frame(width: 7, height: 7)
                    Text(captureMode == .once
                         ? L10n.t("等待下次请求…（点击取消）", "Armed: Next Request…")
                         : L10n.t("捕获下次请求", "Capture Next"))
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(captureMode == .once ? PiTaskTheme.warnColor.opacity(0.16) : PiTaskTheme.accent.opacity(0.14))
                .foregroundStyle(captureMode == .once ? PiTaskTheme.warnColor : PiTaskTheme.accent)
                .clipShape(Capsule())
                .overlay(Capsule().stroke((captureMode == .once ? PiTaskTheme.warnColor : PiTaskTheme.accent).opacity(0.45), lineWidth: 1))
            }
            .buttonStyle(.plain)

            // Continuous capture toggle
            Button {
                setCaptureMode(captureMode == .continuous ? .off : .continuous)
            } label: {
                Text(captureMode == .continuous
                     ? L10n.t("持续捕获中", "Continuous: ON")
                     : L10n.t("持续捕获", "Continuous"))
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(captureMode == .continuous ? PiTaskTheme.okColor.opacity(0.15) : PiTaskTheme.surfaceElevated)
                    .foregroundStyle(captureMode == .continuous ? PiTaskTheme.okColor : .secondary)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)

            Button {
                isPresented = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(PiTaskTheme.surfaceElevated)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(PiTaskTheme.cardBackground)
    }

    private func metaStrip(_ snap: PromptInspectSnapshot) -> some View {
        HStack(spacing: 12) {
            Label(snap.model.isEmpty ? "unknown" : snap.model, systemImage: "cpu")
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            Text("·").foregroundStyle(.tertiary)
            Text(L10n.t("协议：\(snap.providerFormat)", "Format: \(snap.providerFormat)"))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
            Text("·").foregroundStyle(.tertiary)
            Text(L10n.t("系统提示词 \(snap.systemPromptChars) 字", "System \(snap.systemPromptChars) chars"))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
            Text("·").foregroundStyle(.tertiary)
            Text(L10n.t("\(snap.messageCount) 条消息", "\(snap.messageCount) msgs"))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
            Text("·").foregroundStyle(.tertiary)
            Text(formatBytes(snap.rawPayloadBytes))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)

            Spacer()

            Text(snap.capturedAt)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(PiTaskTheme.surfaceElevated.opacity(0.45))
    }

    private func tabBar(_ snap: PromptInspectSnapshot) -> some View {
        HStack(spacing: 8) {
            tabButton(.systemPrompt, title: L10n.t("系统提示词（System Prompt）", "System Prompt"))
            tabButton(.messages, title: L10n.t("消息序列（\(snap.messageCount)）", "Messages (\(snap.messageCount))"))
            tabButton(.rawJSON, title: L10n.t("完整 Payload（Raw JSON）", "Raw Payload JSON"))

            Spacer()

            Button {
                copyCurrentTab(snap)
            } label: {
                Label(
                    copiedFeedback ? L10n.t("已复制", "Copied") : L10n.t("复制当前页", "Copy"),
                    systemImage: copiedFeedback ? "checkmark" : "doc.on.doc"
                )
                .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(PiTaskGhostButtonStyle())

            Button {
                clearSnapshot()
            } label: {
                Label(L10n.t("清空", "Clear"), systemImage: "trash")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(PiTaskTheme.errorColor)
            }
            .buttonStyle(PiTaskGhostButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(PiTaskTheme.cardBackground)
    }

    private func tabButton(_ tab: InspectorTab, title: String) -> some View {
        let active = selectedTab == tab
        return Button {
            selectedTab = tab
        } label: {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? PiTaskTheme.accent : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(active ? PiTaskTheme.accent.opacity(0.12) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func contentBody(_ snap: PromptInspectSnapshot) -> some View {
        switch selectedTab {
        case .systemPrompt:
            ScrollView {
                Text(snap.systemPrompt.isEmpty ? L10n.t("（本次请求未携带独立系统提示词字段，请查看「消息序列」或「完整 Payload」）", "(No standalone system prompt captured; check Messages or Raw JSON)") : snap.systemPrompt)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }

        case .messages:
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(snap.messages) { msg in
                        let expanded = expandedMessageIndices.contains(msg.index)
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                if expanded {
                                    expandedMessageIndices.remove(msg.index)
                                } else {
                                    expandedMessageIndices.insert(msg.index)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 12)
                                    Text("#\(msg.index + 1)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                    PiTaskStatusBadge(msg.role, tone: roleTone(msg.role))
                                    Text(msg.preview)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(msg.charCount) chars")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if expanded {
                                Text(msg.content)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(PiTaskTheme.surfaceElevated.opacity(0.65))
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                        .padding(10)
                        .background(PiTaskTheme.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
                        )
                    }
                }
                .padding(16)
            }

        case .rawJSON:
            ScrollView {
                Text(snap.rawPayloadJSON)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: captureMode == .off ? "doc.text.magnifyingglass" : "antenna.radiowaves.left.and.right")
                .font(.system(size: 32))
                .foregroundStyle(captureMode == .off ? Color.secondary : PiTaskTheme.warnColor)
            Text(captureMode == .off
                 ? L10n.t("尚未捕获任何请求载荷", "No Provider Request Captured Yet")
                 : L10n.t("已就绪，正在等待下一次模型请求…", "Armed — Waiting for Next Model Request…"))
                .font(.system(size: 15, weight: .semibold))
            Text(L10n.t(
                "点击右上角「捕获下次请求」后，回到对话流发送任意一条消息，Pi 发出请求前会自动把最终完整的系统提示词、消息序列与原始 Payload 捕获到这里。",
                "Click \"Capture Next\" above, then send any message in the task stream. PiTask will automatically display the final system prompt, messages, and sanitized payload."
            ))
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 460)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func roleTone(_ role: String) -> PiTaskBadgeTone {
        switch role.lowercased() {
        case "system", "developer": return .tinted(PiTaskTheme.accent)
        case "user": return .ok
        case "assistant", "model": return .neutral
        case "tool", "tool_result": return .warn
        default: return .neutral
        }
    }

    private func formatBytes(_ bytes: Int) -> String {
        if bytes >= 1024 * 1024 {
            return String(format: "%.2f MB", Double(bytes) / 1_048_576.0)
        }
        if bytes >= 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024.0)
        }
        return "\(bytes) B"
    }

    private func setCaptureMode(_ mode: PromptInspectCaptureMode) {
        let fm = FileManager.default
        try? fm.createDirectory(at: appState.env.paths.tmpDir, withIntermediateDirectories: true)
        switch mode {
        case .off:
            try? fm.removeItem(at: armURL)
        case .once:
            try? "once".write(to: armURL, atomically: true, encoding: .utf8)
        case .continuous:
            try? "continuous".write(to: armURL, atomically: true, encoding: .utf8)
        }
        captureMode = mode
        appState.refreshPromptInspectState(for: taskId)
    }

    private func reloadState() {
        let fm = FileManager.default
        if let rawMode = try? String(contentsOf: armURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = PromptInspectCaptureMode(rawValue: rawMode)
        {
            captureMode = parsed
        } else if fm.fileExists(atPath: armURL.path) {
            captureMode = .once
        } else {
            captureMode = .off
        }

        if let data = try? Data(contentsOf: snapshotURL),
           let decoded = try? JSONDecoder().decode(PromptInspectSnapshot.self, from: data)
        {
            if snapshot?.capturedAt != decoded.capturedAt {
                snapshot = decoded
                // Auto-expand the first system/developer message and last user message for immediate readability
                var defaults: Set<Int> = []
                if let first = decoded.messages.first { defaults.insert(first.index) }
                if let last = decoded.messages.last { defaults.insert(last.index) }
                expandedMessageIndices = defaults
            }
        } else {
            snapshot = nil
        }
        appState.refreshPromptInspectState(for: taskId)
    }

    private func clearSnapshot() {
        try? FileManager.default.removeItem(at: snapshotURL)
        snapshot = nil
        appState.refreshPromptInspectState(for: taskId)
    }

    private func copyCurrentTab(_ snap: PromptInspectSnapshot) {
        let content: String
        switch selectedTab {
        case .systemPrompt:
            content = snap.systemPrompt
        case .messages:
            content = snap.messages.map { "[\($0.index + 1) · \($0.role)]\n\($0.content)" }.joined(separator: "\n\n---\n\n")
        case .rawJSON:
            content = snap.rawPayloadJSON
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        copiedFeedback = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedFeedback = false
        }
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { _ in
            Task { @MainActor in
                reloadState()
            }
        }
    }
}

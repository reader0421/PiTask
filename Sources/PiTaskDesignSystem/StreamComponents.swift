import AppKit
import PiTaskCore
import SwiftUI

// MARK: - Stream Status Breathing Indicator

public struct StreamStatusDot: View {
    public let status: TaskStreamStatus

    public init(status: TaskStreamStatus) {
        self.status = status
    }

    public var body: some View {
        Circle()
            .fill(dotColor)
            .frame(width: 8, height: 8)
            .overlay(
                Circle()
                    .stroke(dotColor.opacity(0.35), lineWidth: isAnimated ? 3 : 0)
            )
    }

    private var dotColor: Color {
        switch status {
        case .running: return .green
        case .waitingInput: return .red
        case .relaying: return .blue
        case .error: return .orange
        case .idle, .stopped: return .secondary.opacity(0.45)
        }
    }

    private var isAnimated: Bool {
        switch status {
        case .running, .waitingInput, .relaying: return true
        default: return false
        }
    }
}

// MARK: - Collapsible Thinking Block

public struct ThinkingBlockView: View {
    public let thinking: String
    @State private var expanded = false

    public init(thinking: String) {
        self.thinking = thinking
    }

    public var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text(thinking)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        } label: {
            Label("Thinking Process", systemImage: "brain")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - PiTask Structured State Capsule (`pitask_*` tools)

public struct PiTaskToolCapsuleView: View {
    public let toolName: String
    public let summary: String
    public let isError: Bool

    public init(toolName: String, summary: String, isError: Bool = false) {
        self.toolName = toolName
        self.summary = summary
        self.isError = isError
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isError ? .red : .accentColor)
            Text(displayTitle)
                .font(.caption.weight(.semibold))
            if !summary.isEmpty {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background((isError ? Color.red : Color.accentColor).opacity(0.09))
        .clipShape(Capsule())
    }

    private var iconName: String {
        switch toolName {
        case "pitask_milestone": return "flag.checkered"
        case "pitask_checkpoint": return "checkmark.seal"
        case "pitask_inbox_send", "pitask_inbox_ack": return "tray.full"
        case "pitask_subtask_spawn": return "arrow.triangle.branch"
        case "pitask_list": return "tablecells"
        case "pitask_secret_request", "pitask_secret_exec": return "key.fill"
        default: return "sparkles"
        }
    }

    private var displayTitle: String {
        toolName.replacingOccurrences(of: "pitask_", with: "").replacingOccurrences(of: "_", with: " ").capitalized
    }
}

// MARK: - Minimal Single-Line Standard Tool Activity Row (ZERO inline code Diff)

public struct StandardToolActivityRow: View {
    public let toolName: String
    public let summary: String
    public let isError: Bool
    @State private var expanded = false

    public init(toolName: String, summary: String, isError: Bool = false) {
        self.toolName = toolName
        self.summary = summary
        self.isError = isError
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                if !summary.isEmpty {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        expanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isError ? "exclamationmark.triangle.fill" : "bolt.fill")
                        .font(.caption2)
                        .foregroundStyle(isError ? .red : .secondary)
                    Text(toolName)
                        .font(.caption.monospaced().weight(.medium))
                    if !summary.isEmpty {
                        Text(summary.replacingOccurrences(of: "\n", with: " "))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if !summary.isEmpty {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded && !summary.isEmpty {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(summary)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(8)
                }
                .frame(maxHeight: 160)
                .background(Color.primary.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Segmented Stream Relay Divider

public struct RelayDividerView: View {
    public let segmentIndex: Int
    public let handoffNote: String
    @State private var showNote = false

    public init(segmentIndex: Int, handoffNote: String) {
        self.segmentIndex = segmentIndex
        self.handoffNote = handoffNote
    }

    public var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Rectangle().fill(Color.accentColor.opacity(0.25)).frame(height: 1)
                Button {
                    if !handoffNote.isEmpty { showNote.toggle() }
                } label: {
                    Label("Structured Relay #\(segmentIndex)", systemImage: "bolt.horizontal.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                Rectangle().fill(Color.accentColor.opacity(0.25)).frame(height: 1)
            }
            if showNote && !handoffNote.isEmpty {
                Text(handoffNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.vertical, 8)
    }
}

// MARK: - Inline Extension UI Interactive Card

public struct InlineExtensionUICard: View {
    public let request: ExtensionUIRequest
    public let onRespond: (ExtensionUIResponse) -> Void

    @State private var textInput: String = ""
    @State private var selectedOption: String = ""

    public init(request: ExtensionUIRequest, onRespond: @escaping (ExtensionUIResponse) -> Void) {
        self.request = request
        self.onRespond = onRespond
        self._textInput = State(initialValue: request.prefill ?? "")
        self._selectedOption = State(initialValue: request.options?.first ?? "")
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(.orange)
                Text(request.title ?? "Action Required (\(request.method))")
                    .font(.headline)
                Spacer()
            }

            if let message = request.message, !message.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            switch request.method {
            case "confirm":
                HStack {
                    Button("Reject", role: .cancel) {
                        onRespond(ExtensionUIResponse(id: request.id, confirmed: false))
                    }
                    Spacer()
                    Button("Approve & Continue") {
                        onRespond(ExtensionUIResponse(id: request.id, confirmed: true))
                    }
                    .buttonStyle(.borderedProminent)
                }

            case "select":
                if let options = request.options, !options.isEmpty {
                    Picker("Choice", selection: $selectedOption) {
                        ForEach(options, id: \.self) { opt in
                            Text(opt).tag(opt)
                        }
                    }
                    .pickerStyle(.radioGroup)
                }
                HStack {
                    Button("Cancel", role: .cancel) {
                        onRespond(ExtensionUIResponse(id: request.id, cancelled: true))
                    }
                    Spacer()
                    Button("Submit") {
                        onRespond(ExtensionUIResponse(id: request.id, value: selectedOption))
                    }
                    .buttonStyle(.borderedProminent)
                }

            default: // input / editor
                TextEditor(text: $textInput)
                    .font(.body.monospaced())
                    .frame(minHeight: 64, maxHeight: 140)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
                HStack {
                    Button("Cancel", role: .cancel) {
                        onRespond(ExtensionUIResponse(id: request.id, cancelled: true))
                    }
                    Spacer()
                    Button("Submit") {
                        onRespond(ExtensionUIResponse(id: request.id, value: textInput))
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }
}

// MARK: - Inline Zero-Leak Ephemeral Secret Request Card

public struct InlineSecretRequestCard: View {
    public let slot: EphemeralConfigSlot
    public let onSave: (_ values: [String: String], _ fileContent: String, _ ttlSeconds: Int) -> Void
    public let onCancel: () -> Void

    @State private var fieldValues: [String: String]
    @State private var fileText: String
    @State private var ttlHours: Int

    public init(
        slot: EphemeralConfigSlot,
        onSave: @escaping (_ values: [String: String], _ fileContent: String, _ ttlSeconds: Int) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.slot = slot
        self.onSave = onSave
        self.onCancel = onCancel
        var initial = slot.resolvedEnvMap
        for f in slot.fields where initial[f.key] == nil {
            initial[f.key] = f.defaultValue
        }
        self._fieldValues = State(initialValue: initial)
        self._fileText = State(initialValue: slot.fileContent)
        self._ttlHours = State(initialValue: max(1, slot.ttlSeconds / 3600))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(slot.title)
                        .font(.headline)
                    Text("Zero-Leak Local Slot (`\(slot.id)`) — Saved directly to 0600 file; never sent to LLM")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if slot.kind == .env {
                    Button {
                        if let clip = NSPasteboard.general.string(forType: .string) {
                            let parsed = EphemeralConfigStore.parseDotEnv(clip)
                            for (k, v) in parsed {
                                fieldValues[k] = v
                            }
                        }
                    } label: {
                        Label("Paste .env", systemImage: "doc.on.clipboard")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }
            }

            if slot.kind == .env {
                ForEach(slot.fields) { field in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Text(field.key)
                                .font(.caption.monospaced().weight(.semibold))
                            if !field.label.isEmpty {
                                Text("· \(field.label)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if field.required {
                                Text("*").foregroundStyle(.red)
                            }
                        }
                        let binding = Binding<String>(
                            get: { fieldValues[field.key] ?? "" },
                            set: { fieldValues[field.key] = $0 }
                        )
                        if field.sensitive {
                            SecureField("Enter secret value…", text: binding)
                                .textFieldStyle(.roundedBorder)
                        } else {
                            TextField("Enter value…", text: binding)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }
            } else {
                TextEditor(text: $fileText)
                    .font(.caption.monospaced())
                    .frame(minHeight: 80, maxHeight: 160)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
            }

            HStack {
                Picker("TTL", selection: $ttlHours) {
                    Text("1h").tag(1)
                    Text("4h").tag(4)
                    Text("24h").tag(24)
                    Text("7d").tag(168)
                }
                .frame(width: 120)

                Spacer()

                Button("Dismiss", role: .cancel, action: onCancel)
                Button("Save & Resume") {
                    onSave(fieldValues, fileText, ttlHours * 3600)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .background(Color.blue.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.blue.opacity(0.35), lineWidth: 1)
        )
    }
}

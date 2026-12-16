import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

/// Multi-line growing input box for todos that focuses reliably even when empty.
struct TodoMultilineInput: View {
    let placeholder: String
    @Binding var text: String
    var minLines: Int = 2
    var maxLines: Int = 6
    var autoFocus: Bool = false
    var onSubmit: (() -> Void)? = nil

    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(placeholder, text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .focused($isFocused)
            .lineLimit(minLines...maxLines)
            .font(.system(size: 12.5))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(PiTaskTheme.inputBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isFocused ? PiTaskTheme.accent.opacity(0.65) : PiTaskTheme.strongBorder, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
            .onAppear {
                if autoFocus {
                    DispatchQueue.main.async { isFocused = true }
                }
            }
            .onKeyPress(.return) {
                if NSEvent.modifierFlags.contains(.command), let onSubmit {
                    onSubmit()
                    return .handled
                }
                return .ignored
            }
    }
}

/// Shared inline editor for modifying a todo's title, note, and optional due date.
struct TodoInlineEditor: View {
    let todo: TodoRecord
    let onSave: (_ title: String, _ note: String, _ dueAt: String) -> Void
    let onCancel: () -> Void

    @State private var draftTitle: String
    @State private var draftNote: String
    @State private var draftDue: String

    init(
        todo: TodoRecord,
        onSave: @escaping (_ title: String, _ note: String, _ dueAt: String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.todo = todo
        self.onSave = onSave
        self.onCancel = onCancel
        _draftTitle = State(initialValue: todo.title)
        _draftNote = State(initialValue: todo.note)
        _draftDue = State(initialValue: todo.dueAt)
    }

    private var canSave: Bool {
        !draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TodoMultilineInput(
                placeholder: L10n.t("待办内容…", "Todo title…"),
                text: $draftTitle,
                minLines: 2,
                maxLines: 6,
                autoFocus: true,
                onSubmit: saveIfValid
            )

            HStack(spacing: 6) {
                PiTaskTextField(L10n.t("备注（可选）", "Note (optional)"), text: $draftNote)
                PiTaskTextField(L10n.t("截止 YYYY-MM-DD", "Due YYYY-MM-DD"), text: $draftDue, monospaced: true)
                    .frame(width: 145)
            }

            HStack(spacing: 8) {
                Text(L10n.t("⌘↩ 保存 · Esc 取消", "⌘↩ Save · Esc Cancel"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(L10n.t("取消", "Cancel")) {
                    onCancel()
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .keyboardShortcut(.cancelAction)

                Button(L10n.t("保存", "Save")) {
                    saveIfValid()
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                .disabled(!canSave)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(PiTaskTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(PiTaskTheme.accent.opacity(0.45), lineWidth: 1)
        )
    }

    private func saveIfValid() {
        let cleanTitle = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }
        onSave(
            cleanTitle,
            draftNote.trimmingCharacters(in: .whitespacesAndNewlines),
            draftDue.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

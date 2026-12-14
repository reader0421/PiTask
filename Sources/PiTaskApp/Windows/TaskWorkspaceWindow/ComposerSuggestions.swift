import AppKit
import SwiftUI
import PiTaskCore
import PiTaskDesignSystem

@MainActor @Observable
final class ComposerSuggestions {
    private weak var editor: NSTextView?
    private var owner = ""
    private var query = ""
    private var files: [String] = []
    private var scan: Task<Void, Never>?
    private(set) var results: [ComposerReference] = []
    private(set) var index = 0
    private(set) var visible = false

    func dismiss() {
        scan?.cancel(); scan = nil
        visible = false; results = []; files = []; index = 0; editor = nil
    }

    func update(_ view: NSTextView, id: String, state: PiTaskAppState) {
        guard id == state.selectedTaskId, let brief = state.activeBrief, brief.task.id == id else { return }
        guard !view.hasMarkedText(), let (_, next) = ComposerReference.query(in: view.string, selection: view.selectedRange()) else {
            if visible { dismiss() }
            return
        }
        if owner != id { dismiss() }
        if visible, query == next, editor === view { return }
        owner = id; editor = view; query = next; visible = true; index = 0
        refresh(state)
        guard scan == nil else { return }
        let root = URL(fileURLWithPath: brief.taskDir, isDirectory: true)
        scan = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { ComposerReference.files(in: root) }
            let paths = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, self.owner == id else { return }
            self.files = paths
            self.refresh(state)
        }
    }

    private func refresh(_ state: PiTaskAppState) {
        let active = results.indices.contains(index) ? results[index].id : nil
        results = ComposerReference.suggestions(query: query, projects: state.projects, recent: state.recentProjectIds,
                                                tasks: state.taskDirectory, files: files)
        index = results.firstIndex { $0.id == active } ?? 0
    }

    func choose(_ item: ComposerReference) {
        guard let editor, !editor.hasMarkedText(),
              let (range, current) = ComposerReference.query(in: editor.string, selection: editor.selectedRange()),
              current == query else {
            dismiss()
            return
        }
        let expectedText = editor.string
        let token = item.token
        dismiss()
        // Defer focus & text mutation to the next RunLoop tick so SwiftUI finishes
        // dismissing the suggestion list before AppKit/IMK processes insertText.
        DispatchQueue.main.async { [weak editor] in
            guard let editor, !editor.hasMarkedText(), editor.string == expectedText else { return }
            let length = (editor.string as NSString).length
            guard range.location >= 0, NSMaxRange(range) <= length else { return }
            editor.window?.makeFirstResponder(editor)
            editor.insertText(token, replacementRange: range)
        }
    }

    func handle(_ key: UInt16) -> Bool {
        guard visible else { return false }
        if key == 53 { dismiss(); return true }
        guard !results.isEmpty else { return false }
        switch key {
        case 125: index = (index + 1) % results.count
        case 126: index = (index + results.count - 1) % results.count
        case 36, 76, 48: choose(results[index])
        default: return false
        }
        return true
    }
}

struct ComposerSuggestionList: View {
    let suggestions: ComposerSuggestions
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(L10n.t("@项目　@任务　@文件", "@project:   @task:   @file:"))
                Spacer()
                Text("↑↓  ↩  Esc")
                Button { suggestions.dismiss() } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
            }.font(.caption).foregroundStyle(.secondary)
            if suggestions.results.isEmpty {
                Text(L10n.t("暂无匹配项", "No matches")).foregroundStyle(.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(Array(suggestions.results.enumerated()), id: \.element.id) { i, item in
                                Button { suggestions.choose(item) } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: item.kind == .task ? "checklist" : item.kind == .file ? "doc" : "folder").frame(width: 18)
                                        Text(item.title).font(.callout).lineLimit(1).layoutPriority(1)
                                        Spacer(minLength: 4)
                                        Text(item.detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(maxWidth: 112, alignment: .trailing)
                                    }.padding(.horizontal, 6).frame(height: 25).contentShape(Rectangle())
                                    .background(i == suggestions.index ? PiTaskTheme.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
                                }.buttonStyle(.plain).id(i)
                            }
                        }
                    }.frame(height: CGFloat(min(4, suggestions.results.count)) * 26)
                    .onChange(of: suggestions.index) { _, i in proxy.scrollTo(i) }
                    .onChange(of: suggestions.results.first?.id) { _, _ in proxy.scrollTo(suggestions.index) }
                }
            }
        }.pitaskCard(padding: 6).padding(.bottom, 5)
    }
}

import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

/// In-memory document descriptor for the standalone Markdown reader window.
public struct MarkdownReaderDocument: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let taskId: String
    public let taskTitle: String
    public let markdown: String
    public let baseDirectory: String?
    public let timestamp: String
    public let isLiveStreaming: Bool

    public init(
        id: String,
        title: String,
        taskId: String,
        taskTitle: String,
        markdown: String,
        baseDirectory: String?,
        timestamp: String,
        isLiveStreaming: Bool
    ) {
        self.id = id
        self.title = title
        self.taskId = taskId
        self.taskTitle = taskTitle
        self.markdown = markdown
        self.baseDirectory = baseDirectory
        self.timestamp = timestamp
        self.isLiveStreaming = isLiveStreaming
    }
}

/// Compact document entry rendered inside the task stream when an assistant Markdown
/// response exceeds `LongMarkdownDocumentPolicy` thresholds.
struct LongMarkdownEntryCard: View {
    let text: String
    let isStreaming: Bool
    let onOpenReader: () -> Void
    let onCopyMarkdown: () -> Void

    @State private var copied = false

    var body: some View {
        let summary = LongMarkdownDocumentPolicy.summarize(
            text,
            fallbackTitle: L10n.t("长文本 Markdown 报告", "Long Markdown Report")
        )
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PiTaskTheme.accent)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(PiTaskTheme.accent.opacity(0.12))
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    HStack(spacing: 6) {
                        if isStreaming {
                            ProgressView()
                                .controlSize(.mini)
                            Text(L10n.t(
                                "生成中 · 已输出 \(summary.characterCount) 字 · \(summary.lineCount) 行",
                                "Generating · \(summary.characterCount) chars · \(summary.lineCount) lines"
                            ))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(PiTaskTheme.accent)
                        } else {
                            Text(L10n.t(
                                "Markdown 文档 · \(summary.characterCount) 字 · \(summary.lineCount) 行",
                                "Markdown · \(summary.characterCount) chars · \(summary.lineCount) lines"
                            ))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Button {
                        onCopyMarkdown()
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("复制完整 Markdown", "Copy Full Markdown"))

                    Button {
                        onOpenReader()
                    } label: {
                        Label(
                            L10n.t("打开阅读", "Open Reader"),
                            systemImage: "arrow.up.forward.square"
                        )
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskTheme.accent))
                }
            }

            if !summary.preview.isEmpty {
                Text(summary.preview)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(PiTaskTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isStreaming ? PiTaskTheme.accent.opacity(0.45) : PiTaskTheme.subtleBorder, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            onOpenReader()
        }
    }
}

/// Dedicated standalone macOS window for rendering long Markdown documents comfortably
/// without blocking the main conversation timeline.
struct MarkdownReaderWindowView: View {
    @Bindable var appState: PiTaskAppState
    let documentId: String

    @State private var showRawSource = false
    @State private var copied = false

    private var document: MarkdownReaderDocument? {
        appState.markdownReaderDocuments[documentId]
    }

    private var resolvedMarkdown: String {
        guard let doc = document else { return "" }
        if doc.isLiveStreaming {
            let live = appState.streamingTextByTask[doc.taskId] ?? ""
            if !live.isEmpty { return live }
            // Once streaming finishes, check if the latest timeline assistant entry has the finalized text
            let entries = appState.timelineByTask[doc.taskId] ?? []
            for entry in entries.reversed() {
                if case let .message(_, _, role, text, _, _, _) = entry,
                   role == "assistant",
                   !text.isEmpty
                {
                    return text
                }
            }
        }
        return doc.markdown
    }

    private var isCurrentlyStreaming: Bool {
        guard let doc = document, doc.isLiveStreaming else { return false }
        return (appState.streamStatusByTask[doc.taskId] ?? .stopped) == .running
    }

    var body: some View {
        VStack(spacing: 0) {
            if let doc = document {
                let text = resolvedMarkdown
                let summary = LongMarkdownDocumentPolicy.summarize(
                    text,
                    fallbackTitle: doc.title
                )

                PiTaskWindowHeader(
                    title: summary.title,
                    subtitle: L10n.t(
                        "\(doc.taskTitle) · \(summary.characterCount) 字 · \(summary.lineCount) 行",
                        "\(doc.taskTitle) · \(summary.characterCount) chars · \(summary.lineCount) lines"
                    ),
                    module: .task
                ) {
                    if isCurrentlyStreaming {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text(L10n.t("实时同步中", "Live"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(PiTaskTheme.accent)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(PiTaskTheme.accent.opacity(0.12)))
                    }

                    Button {
                        showRawSource.toggle()
                    } label: {
                        Label(
                            showRawSource ? L10n.t("渲染视图", "Rendered") : L10n.t("源码", "Raw"),
                            systemImage: showRawSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right"
                        )
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    } label: {
                        Label(
                            copied ? L10n.t("已复制", "Copied") : L10n.t("复制 Markdown", "Copy Markdown"),
                            systemImage: copied ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if showRawSource {
                            Text(text)
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(PiTaskTheme.inputBackground)
                                )
                        } else {
                            StreamingMarkdownView(
                                text,
                                baseDirectory: doc.baseDirectory,
                                isStreaming: isCurrentlyStreaming,
                                onOpenLocalPath: { path, _ in
                                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                                }
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: 860, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                    .frame(maxWidth: .infinity)
                }
                .background(PiTaskTheme.canvasBackground)
            } else {
                PiTaskEmptyState(
                    icon: "doc.richtext",
                    title: L10n.t("未找到文档内容", "Document Not Found"),
                    subtitle: L10n.t("请从任务对话流中重新点击 Markdown 文档入口打开。", "Open a Markdown document entry from the task stream."),
                    accent: PiTaskTheme.accent
                )
            }
        }
    }
}

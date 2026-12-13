import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct ExecutionSummaryRow<Steps: View>: View {
    let row: StreamTimelineRow
    @ViewBuilder let steps: () -> Steps
    @State private var expanded = false

    private var detail: String {
        var parts: [String] = []
        if row.thoughts > 0 { parts.append(L10n.t("思考 ×\(row.thoughts)", "Thinking ×\(row.thoughts)")) }
        for name in ["read", "write", "edit", "bash"] {
            if let count = row.tools[name] { parts.append("\(name) ×\(count)") }
        }
        return parts.joined(separator: "  ·  ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text(L10n.t("执行过程 · \(row.range.count) 步", "Activity · \(row.range.count) steps"))
                        .fontWeight(.medium).fixedSize()
                    Text(detail).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    if let tool = row.runningTool {
                        Text(L10n.t("执行中 · \(tool)", "Running · \(tool)"))
                            .foregroundStyle(PiTaskTheme.accent).fixedSize()
                    }
                }
                .font(.caption).monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? L10n.t("收起执行过程", "Collapse activity") : L10n.t("展开执行过程", "Expand activity"))
            if expanded {
                VStack(alignment: .leading, spacing: 7) { steps() }
                    .padding(.leading, 14)
                    .overlay(alignment: .leading) { Rectangle().fill(PiTaskTheme.subtleBorder).frame(width: 1) }
            }
        }
    }
}

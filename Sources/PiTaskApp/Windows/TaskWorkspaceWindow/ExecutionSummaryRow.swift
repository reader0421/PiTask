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
        for name in ["read", "write", "edit", "bash", "mcp", "step"] {
            if let count = row.tools[name] {
                let label = name == "step" ? L10n.t("步骤", "step") : name
                parts.append("\(label) ×\(count)")
            }
        }
        return parts.joined(separator: "  ·  ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 14, alignment: .center)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text(L10n.t("执行过程 · \(row.range.count) 步", "Activity · \(row.range.count) steps"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    if let tool = row.runningTool {
                        Text(L10n.t("执行中 · \(tool)", "Running · \(tool)"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(PiTaskTheme.accent)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 220, alignment: .trailing)
                    }
                }
                .monospacedDigit()
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? L10n.t("收起执行过程", "Collapse activity") : L10n.t("展开执行过程", "Expand activity"))
            if expanded {
                VStack(alignment: .leading, spacing: 3) { steps() }
                    .padding(.leading, 14)
                    .padding(.vertical, 2)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(PiTaskTheme.subtleBorder)
                            .frame(width: 1.5)
                            .padding(.leading, 6)
                    }
            }
        }
    }
}

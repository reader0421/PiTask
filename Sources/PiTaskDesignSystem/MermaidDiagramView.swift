import AppKit
import SwiftUI

// MARK: - Mermaid AST Models

public enum MermaidDiagram: Equatable, Sendable {
    case flowchart(MermaidFlowchart)
    case sequence(MermaidSequence)
    case unsupported(kind: String)
}

public enum MermaidDirection: String, Equatable, Sendable {
    case lr = "LR"
    case rl = "RL"
    case td = "TD"
    case bt = "BT"

    public var isHorizontal: Bool {
        self == .lr || self == .rl
    }
}

public enum MermaidNodeShape: Equatable, Sendable {
    case rectangle
    case rounded
    case stadium
    case diamond
    case cylinder
    case circle
    case terminal // [*] in stateDiagram
}

public struct MermaidNode: Equatable, Sendable, Identifiable {
    public let id: String
    public var label: String
    public var shape: MermaidNodeShape
    public var subgraphId: String?

    public init(id: String, label: String, shape: MermaidNodeShape = .rectangle, subgraphId: String? = nil) {
        self.id = id
        self.label = label
        self.shape = shape
        self.subgraphId = subgraphId
    }
}

public enum MermaidEdgeStyle: Equatable, Sendable {
    case solid
    case dashed
    case thick
    case line
}

public struct MermaidEdge: Equatable, Sendable, Identifiable {
    public let id: String
    public let from: String
    public let to: String
    public let label: String
    public let style: MermaidEdgeStyle

    public init(id: String, from: String, to: String, label: String = "", style: MermaidEdgeStyle = .solid) {
        self.id = id
        self.from = from
        self.to = to
        self.label = label
        self.style = style
    }
}

public struct MermaidSubgraph: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public var nodeIds: [String]

    public init(id: String, title: String, nodeIds: [String] = []) {
        self.id = id
        self.title = title
        self.nodeIds = nodeIds
    }
}

public struct MermaidFlowchart: Equatable, Sendable {
    public let isStateDiagram: Bool
    public let direction: MermaidDirection
    public let nodes: [MermaidNode]
    public let edges: [MermaidEdge]
    public let subgraphs: [MermaidSubgraph]
}

public struct MermaidParticipant: Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let isActor: Bool
}

public struct MermaidSequenceMessage: Equatable, Sendable, Identifiable {
    public let id: String
    public let from: String
    public let to: String
    public let label: String
    public let isDashed: Bool
}

public struct MermaidSequence: Equatable, Sendable {
    public let participants: [MermaidParticipant]
    public let messages: [MermaidSequenceMessage]
}

// MARK: - Parser

public enum MermaidParser {
    public static func parse(_ source: String) -> MermaidDiagram {
        let rawLines = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { stripLineComment($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard let header = rawLines.first else {
            return .unsupported(kind: "")
        }

        let lower = header.lowercased()
        if lower.hasPrefix("flowchart") || lower.hasPrefix("graph") {
            return parseFlowchart(header: header, lines: Array(rawLines.dropFirst()))
        }
        if lower.hasPrefix("sequencediagram") {
            return parseSequence(lines: Array(rawLines.dropFirst()))
        }
        if lower.hasPrefix("statediagram") {
            return parseStateDiagram(lines: Array(rawLines.dropFirst()))
        }

        let kind = header.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "diagram"
        return .unsupported(kind: kind)
    }

    private static func stripLineComment(_ line: String) -> String {
        var inDoubleQuote = false
        var prevPercent = false
        for idx in line.indices {
            let ch = line[idx]
            if ch == "\"" {
                inDoubleQuote.toggle()
                prevPercent = false
            } else if !inDoubleQuote && ch == "%" {
                if prevPercent {
                    let prevIdx = line.index(before: idx)
                    return String(line[..<prevIdx])
                }
                prevPercent = true
            } else {
                prevPercent = false
            }
        }
        return line
    }

    // MARK: Flowchart / Graph

    private static func parseFlowchart(header: String, lines: [String]) -> MermaidDiagram {
        let tokens = header.split(whereSeparator: \.isWhitespace).map { $0.uppercased() }
        let direction: MermaidDirection = {
            if tokens.count >= 2 {
                switch tokens[1] {
                case "LR": return .lr
                case "RL": return .rl
                case "BT": return .bt
                default: return .td
                }
            }
            return .td
        }()

        var nodeOrder: [String] = []
        var nodeMap: [String: MermaidNode] = [:]
        var edges: [MermaidEdge] = []
        var subgraphs: [MermaidSubgraph] = []
        var subgraphStack: [Int] = []

        func registerNode(_ parsed: MermaidNode) {
            let currentSub = subgraphStack.last.map { subgraphs[$0].id }
            if var existing = nodeMap[parsed.id] {
                if existing.label == existing.id && parsed.label != parsed.id {
                    existing.label = parsed.label
                    existing.shape = parsed.shape
                } else if parsed.shape != .rectangle && existing.shape == .rectangle {
                    existing.shape = parsed.shape
                }
                if existing.subgraphId == nil, let sub = currentSub {
                    existing.subgraphId = sub
                }
                nodeMap[parsed.id] = existing
            } else {
                var node = parsed
                node.subgraphId = currentSub
                nodeOrder.append(node.id)
                nodeMap[node.id] = node
            }
            if let subIdx = subgraphStack.last, !subgraphs[subIdx].nodeIds.contains(parsed.id) {
                subgraphs[subIdx].nodeIds.append(parsed.id)
            }
        }

        // Expand `;` separated statements outside quotes
        let statements = lines.flatMap { splitOutsideQuotes($0, separator: ";") }

        for rawStmt in statements {
            let stmt = rawStmt.trimmingCharacters(in: .whitespaces)
            if stmt.isEmpty { continue }
            let low = stmt.lowercased()

            if low.hasPrefix("classdef ") || low.hasPrefix("class ") || low.hasPrefix("style ")
                || low.hasPrefix("linkstyle ") || low.hasPrefix("click ") || low.hasPrefix("direction ")
            {
                continue
            }

            if low == "end" {
                _ = subgraphStack.popLast()
                continue
            }

            if low.hasPrefix("subgraph ") {
                let rest = String(stmt.dropFirst("subgraph ".count)).trimmingCharacters(in: .whitespaces)
                let (subId, subTitle) = parseSubgraphHeader(rest, index: subgraphs.count + 1)
                subgraphs.append(MermaidSubgraph(id: subId, title: subTitle))
                subgraphStack.append(subgraphs.count - 1)
                continue
            }

            let chain = splitEdgeChain(stmt)
            if chain.count >= 2 {
                var prevNodes: [MermaidNode] = []
                for step in chain {
                    let groupNodes = splitOutsideQuotes(step.nodeSegment, separator: "&")
                        .compactMap { parseNodeToken($0) }
                    for n in groupNodes { registerNode(n) }
                    if let edgeInfo = step.incomingEdge, !prevNodes.isEmpty {
                        for src in prevNodes {
                            for dst in groupNodes {
                                let eid = "e\(edges.count)-\(src.id)-\(dst.id)"
                                edges.append(MermaidEdge(
                                    id: eid,
                                    from: src.id,
                                    to: dst.id,
                                    label: edgeInfo.label,
                                    style: edgeInfo.style
                                ))
                            }
                        }
                    }
                    prevNodes = groupNodes
                }
            } else if let single = parseNodeToken(stmt) {
                registerNode(single)
            }
        }

        let orderedNodes = nodeOrder.compactMap { nodeMap[$0] }
        guard !orderedNodes.isEmpty else {
            return .unsupported(kind: "flowchart")
        }
        return .flowchart(MermaidFlowchart(
            isStateDiagram: false,
            direction: direction,
            nodes: orderedNodes,
            edges: edges,
            subgraphs: subgraphs.filter { !$0.nodeIds.isEmpty }
        ))
    }

    private static func parseSubgraphHeader(_ rest: String, index: Int) -> (String, String) {
        if let bracketOpen = rest.firstIndex(of: "["), rest.hasSuffix("]") {
            let id = String(rest[..<bracketOpen]).trimmingCharacters(in: .whitespaces)
            let inner = String(rest[rest.index(after: bracketOpen)..<rest.index(before: rest.endIndex)])
            let title = cleanLabel(inner)
            return (id.isEmpty ? "sg_\(index)" : id, title.isEmpty ? id : title)
        }
        let cleaned = cleanLabel(rest)
        return ("sg_\(index)", cleaned.isEmpty ? "Group \(index)" : cleaned)
    }

    private struct EdgeLinkInfo {
        let style: MermaidEdgeStyle
        let label: String
    }

    private struct ChainSegment {
        let incomingEdge: EdgeLinkInfo?
        let nodeSegment: String
    }

    /// Splits a flowchart statement like `A["foo -> bar"] -->|ok| B("baz") -.-> C`
    /// while ignoring arrows inside quotes or node label brackets.
    private static func splitEdgeChain(_ stmt: String) -> [ChainSegment] {
        let chars = Array(stmt)
        let n = chars.count
        var segments: [ChainSegment] = []
        var currentStart = 0
        var pendingEdge: EdgeLinkInfo? = nil

        var i = 0
        var inQuote = false
        var bracketDepth = 0
        var parenDepth = 0
        var braceDepth = 0

        func atTopLevel() -> Bool {
            !inQuote && bracketDepth == 0 && parenDepth == 0 && braceDepth == 0
        }

        while i < n {
            let ch = chars[i]
            if ch == "\"" {
                inQuote.toggle()
                i += 1
                continue
            }
            if !inQuote {
                switch ch {
                case "[": bracketDepth += 1; i += 1; continue
                case "]": bracketDepth = max(0, bracketDepth - 1); i += 1; continue
                case "(": parenDepth += 1; i += 1; continue
                case ")": parenDepth = max(0, parenDepth - 1); i += 1; continue
                case "{": braceDepth += 1; i += 1; continue
                case "}": braceDepth = max(0, braceDepth - 1); i += 1; continue
                default: break
                }
            }

            if atTopLevel(), let match = matchArrow(in: chars, at: i) {
                let nodePart = String(chars[currentStart..<i]).trimmingCharacters(in: .whitespaces)
                if !nodePart.isEmpty {
                    segments.append(ChainSegment(incomingEdge: pendingEdge, nodeSegment: nodePart))
                }
                pendingEdge = EdgeLinkInfo(style: match.style, label: cleanLabel(match.label))
                i = match.nextIndex
                currentStart = i
                continue
            }
            i += 1
        }

        let tail = String(chars[currentStart..<n]).trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty {
            segments.append(ChainSegment(incomingEdge: pendingEdge, nodeSegment: tail))
        }
        return segments
    }

    private struct ArrowMatch {
        let style: MermaidEdgeStyle
        let label: String
        let nextIndex: Int
    }

    private static func matchArrow(in chars: [Character], at start: Int) -> ArrowMatch? {
        let n = chars.count
        func slice(_ len: Int) -> String? {
            guard start + len <= n else { return nil }
            return String(chars[start..<(start + len)])
        }

        // Inline labeled arrows: `-- text -->`, `-. text .->`, `== text ==>`
        if slice(2) == "--", start + 2 < n, chars[start + 2] == " " {
            if let endArrow = findSubstring("-->", in: chars, from: start + 3) {
                let label = String(chars[(start + 3)..<endArrow]).trimmingCharacters(in: .whitespaces)
                return ArrowMatch(style: .solid, label: label, nextIndex: endArrow + 3)
            }
        }
        if slice(2) == "-.", start + 2 < n, chars[start + 2] == " " {
            if let endArrow = findSubstring(".->", in: chars, from: start + 3) {
                let label = String(chars[(start + 3)..<endArrow]).trimmingCharacters(in: .whitespaces)
                return ArrowMatch(style: .dashed, label: label, nextIndex: endArrow + 3)
            }
        }

        // Standard arrows (longest first)
        let candidates: [(String, MermaidEdgeStyle)] = [
            ("<-->", .solid),
            ("-.->", .dashed),
            ("-.-", .dashed),
            ("==>", .thick),
            ("-->", .solid),
            ("---", .line),
            ("->", .solid),
        ]

        for (token, style) in candidates {
            if slice(token.count) == token {
                var next = start + token.count
                // Skip whitespace
                while next < n && chars[next] == " " { next += 1 }
                var label = ""
                // Optional `|label|` immediately after arrow
                if next < n && chars[next] == "|" {
                    var endPipe = next + 1
                    while endPipe < n && chars[endPipe] != "|" { endPipe += 1 }
                    if endPipe < n {
                        label = String(chars[(next + 1)..<endPipe])
                        next = endPipe + 1
                    }
                }
                return ArrowMatch(style: style, label: label, nextIndex: next)
            }
        }
        return nil
    }

    private static func findSubstring(_ target: String, in chars: [Character], from start: Int) -> Int? {
        let t = Array(target)
        guard t.count > 0, start + t.count <= chars.count else { return nil }
        for idx in start...(chars.count - t.count) {
            var ok = true
            for j in 0..<t.count where chars[idx + j] != t[j] {
                ok = false
                break
            }
            if ok { return idx }
        }
        return nil
    }

    private static func parseNodeToken(_ raw: String) -> MermaidNode? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        // Strip optional class annotation `:::className`
        if let classIdx = s.range(of: ":::") {
            s = String(s[..<classIdx.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        guard !s.isEmpty else { return nil }

        // Find first shape delimiter
        let delimiters: Set<Character> = ["[", "(", "{"]
        guard let delimIdx = s.firstIndex(where: { delimiters.contains($0) }) else {
            // Bare ID
            let id = s.trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, !id.contains(" ") else { return nil }
            return MermaidNode(id: id, label: id, shape: .rectangle)
        }

        let id = String(s[..<delimIdx]).trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty else { return nil }
        let rest = String(s[delimIdx...]).trimmingCharacters(in: .whitespaces)

        let shapePairs: [(String, String, MermaidNodeShape)] = [
            ("([", "])", .stadium),
            ("[(", ")]", .cylinder),
            ("((", "))", .circle),
            ("[[", "]]", .rectangle),
            ("{{", "}}", .diamond),
            ("[", "]", .rectangle),
            ("(", ")", .rounded),
            ("{", "}", .diamond),
        ]

        for (open, close, shape) in shapePairs {
            if rest.hasPrefix(open) && rest.hasSuffix(close) && rest.count >= open.count + close.count {
                let inner = String(rest.dropFirst(open.count).dropLast(close.count))
                let label = cleanLabel(inner)
                return MermaidNode(id: id, label: label.isEmpty ? id : label, shape: shape)
            }
        }

        return MermaidNode(id: id, label: id, shape: .rectangle)
    }

    // MARK: State Diagram

    private static func parseStateDiagram(lines: [String]) -> MermaidDiagram {
        var direction: MermaidDirection = .td
        var nodeOrder: [String] = []
        var nodeMap: [String: MermaidNode] = [:]
        var edges: [MermaidEdge] = []
        var terminalCounter = 0

        func ensureNode(_ rawId: String, label: String? = nil, isTerminal: Bool = false) -> String {
            let id: String
            if isTerminal {
                terminalCounter += 1
                id = "__terminal_\(terminalCounter)"
            } else {
                id = rawId
            }
            if var existing = nodeMap[id] {
                if let label, !label.isEmpty { existing.label = label }
                nodeMap[id] = existing
            } else {
                nodeOrder.append(id)
                nodeMap[id] = MermaidNode(
                    id: id,
                    label: isTerminal ? "" : (label ?? id),
                    shape: isTerminal ? .terminal : .rounded
                )
            }
            return id
        }

        for line in lines {
            let low = line.lowercased()
            if low.hasPrefix("direction ") {
                let d = line.dropFirst("direction ".count).trimmingCharacters(in: .whitespaces).uppercased()
                if d == "LR" { direction = .lr }
                else if d == "RL" { direction = .rl }
                else if d == "BT" { direction = .bt }
                continue
            }
            if low.hasPrefix("note ") || low.hasPrefix("classdef ") || low == "{" || low == "}" {
                continue
            }
            // `state "Label" as Alias`
            if low.hasPrefix("state "), let asRange = line.range(of: " as ", options: .caseInsensitive) {
                let labelPart = String(line[line.index(line.startIndex, offsetBy: 6)..<asRange.lowerBound])
                let alias = String(line[asRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !alias.isEmpty {
                    _ = ensureNode(alias, label: cleanLabel(labelPart))
                }
                continue
            }

            if let arrowRange = line.range(of: "-->") {
                let leftRaw = String(line[..<arrowRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let rightFull = String(line[arrowRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                let rightRaw: String
                let edgeLabel: String
                if let colon = rightFull.firstIndex(of: ":") {
                    rightRaw = String(rightFull[..<colon]).trimmingCharacters(in: .whitespaces)
                    edgeLabel = cleanLabel(String(rightFull[rightFull.index(after: colon)...]))
                } else {
                    rightRaw = rightFull
                    edgeLabel = ""
                }
                guard !leftRaw.isEmpty, !rightRaw.isEmpty else { continue }
                let fromId = ensureNode(leftRaw, isTerminal: leftRaw == "[*]")
                let toId = ensureNode(rightRaw, isTerminal: rightRaw == "[*]")
                edges.append(MermaidEdge(
                    id: "se\(edges.count)",
                    from: fromId,
                    to: toId,
                    label: edgeLabel,
                    style: .solid
                ))
            }
        }

        let nodes = nodeOrder.compactMap { nodeMap[$0] }
        guard !nodes.isEmpty else { return .unsupported(kind: "stateDiagram") }
        return .flowchart(MermaidFlowchart(
            isStateDiagram: true,
            direction: direction,
            nodes: nodes,
            edges: edges,
            subgraphs: []
        ))
    }

    // MARK: Sequence Diagram

    private static func parseSequence(lines: [String]) -> MermaidDiagram {
        var order: [String] = []
        var map: [String: MermaidParticipant] = [:]
        var messages: [MermaidSequenceMessage] = []

        func ensureParticipant(_ id: String, label: String? = nil, isActor: Bool = false) {
            let trimmed = id.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            if map[trimmed] == nil {
                order.append(trimmed)
                map[trimmed] = MermaidParticipant(id: trimmed, label: label ?? trimmed, isActor: isActor)
            } else if let label, !label.isEmpty {
                map[trimmed] = MermaidParticipant(id: trimmed, label: label, isActor: isActor || (map[trimmed]?.isActor ?? false))
            }
        }

        let seqArrows: [(String, Bool)] = [
            ("-->>", true),
            ("->>", false),
            ("-->", true),
            ("->", false),
            ("--x", true),
            ("-x", false),
        ]

        for line in lines {
            let low = line.lowercased()
            if low.hasPrefix("participant ") || low.hasPrefix("actor ") {
                let isActor = low.hasPrefix("actor ")
                let rest = String(line.dropFirst(isActor ? 6 : 12)).trimmingCharacters(in: .whitespaces)
                if let asRange = rest.range(of: " as ", options: .caseInsensitive) {
                    let id = String(rest[..<asRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let label = cleanLabel(String(rest[asRange.upperBound...]))
                    ensureParticipant(id, label: label, isActor: isActor)
                } else {
                    ensureParticipant(rest, label: cleanLabel(rest), isActor: isActor)
                }
                continue
            }

            if low.hasPrefix("autonumber") || low.hasPrefix("loop ") || low.hasPrefix("alt ")
                || low.hasPrefix("else") || low.hasPrefix("opt ") || low.hasPrefix("end")
                || low.hasPrefix("note ") || low.hasPrefix("activate ") || low.hasPrefix("deactivate ")
            {
                continue
            }

            for (arrow, isDashed) in seqArrows {
                if let range = line.range(of: arrow) {
                    let from = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let rightFull = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    var to = rightFull
                    var msg = ""
                    if let colon = rightFull.firstIndex(of: ":") {
                        to = String(rightFull[..<colon]).trimmingCharacters(in: .whitespaces)
                        msg = cleanLabel(String(rightFull[rightFull.index(after: colon)...]))
                    }
                    // Strip trailing +/- activation markers on target id
                    if to.hasPrefix("+") || to.hasPrefix("-") {
                        to = String(to.dropFirst()).trimmingCharacters(in: .whitespaces)
                    }
                    guard !from.isEmpty, !to.isEmpty else { break }
                    ensureParticipant(from)
                    ensureParticipant(to)
                    messages.append(MermaidSequenceMessage(
                        id: "m\(messages.count)",
                        from: from,
                        to: to,
                        label: msg,
                        isDashed: isDashed
                    ))
                    break
                }
            }
        }

        let participants = order.compactMap { map[$0] }
        guard !participants.isEmpty else { return .unsupported(kind: "sequenceDiagram") }
        return .sequence(MermaidSequence(participants: participants, messages: messages))
    }

    // MARK: Helpers

    private static func splitOutsideQuotes(_ text: String, separator: Character) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuote = false
        var depth = 0
        for ch in text {
            if ch == "\"" { inQuote.toggle() }
            else if !inQuote {
                if ch == "[" || ch == "(" || ch == "{" { depth += 1 }
                else if ch == "]" || ch == ")" || ch == "}" { depth = max(0, depth - 1) }
            }
            if !inQuote && depth == 0 && ch == separator {
                result.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        result.append(current)
        return result
    }

    private static func cleanLabel(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("\"") && s.hasSuffix("\"") && s.count >= 2 {
            s = String(s.dropFirst().dropLast())
        }
        s = s.replacingOccurrences(of: "<br/>", with: "\n")
            .replacingOccurrences(of: "<br />", with: "\n")
            .replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - SwiftUI Block Wrapper

struct MermaidDiagramBlockView: View {
    let code: String
    let isStreamingIncomplete: Bool

    @State private var showSource = false
    @State private var copied = false

    private var parsed: MermaidDiagram {
        if isStreamingIncomplete {
            return .unsupported(kind: "streaming")
        }
        return MermaidParser.parse(code)
    }

    private var canRenderDiagram: Bool {
        switch parsed {
        case .flowchart, .sequence: return true
        case .unsupported: return false
        }
    }

    private var kindBadge: String {
        switch parsed {
        case let .flowchart(fc):
            return fc.isStateDiagram
                ? L10n.t("Mermaid · 状态图", "Mermaid · State")
                : L10n.t("Mermaid · 流程图", "Mermaid · Flowchart")
        case .sequence:
            return L10n.t("Mermaid · 时序图", "Mermaid · Sequence")
        case .unsupported:
            return "mermaid"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: canRenderDiagram ? "point.3.connected.trianglepath.dotted" : "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PiTaskTheme.accent)
                Text(kindBadge)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)

                Spacer()

                if canRenderDiagram {
                    HStack(spacing: 2) {
                        togglePill(title: L10n.t("图表", "Diagram"), active: !showSource) {
                            showSource = false
                        }
                        togglePill(title: L10n.t("源码", "Source"), active: showSource) {
                            showSource = true
                        }
                    }
                    .padding(2)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(PiTaskTheme.subtleBorder.opacity(0.45))
                    )

                    Button {
                        MermaidZoomWindowController.shared.open(code: code, title: kindBadge)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 10))
                            Text(L10n.t("放大", "Expand"))
                                .font(.system(size: 11))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("在独立窗口中放大查看图表", "Open diagram in a separate resizable window"))
                }

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5))
                        Text(copied ? L10n.t("已复制", "Copied") : L10n.t("复制", "Copy"))
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(copied ? PiTaskTheme.okColor : .secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(PiTaskTheme.headerBackground)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if showSource || !canRenderDiagram {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(verbatim: code)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(PiTaskTheme.inputBackground)
            } else {
                switch parsed {
                case let .flowchart(fc):
                    MermaidFlowchartCanvasView(flowchart: fc)
                case let .sequence(seq):
                    MermaidSequenceCanvasView(sequence: seq)
                case .unsupported:
                    EmptyView()
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
        )
    }

    private func togglePill(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? .primary : .secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .fill(active ? PiTaskTheme.cardBackground : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Flowchart / State Native Renderer

@MainActor
private final class MermaidZoomWindowController: NSObject, NSWindowDelegate {
    static let shared = MermaidZoomWindowController()
    private var openWindows: [NSWindow] = []

    func open(code: String, title: String) {
        let content = MermaidZoomWindowView(code: code, title: title)
        let host = NSHostingController(rootView: content)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1140, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = title
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentViewController = host
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        openWindows.append(win)
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        openWindows.removeAll { $0 === win }
    }
}

private struct MermaidZoomWindowView: View {
    let code: String
    let title: String

    @State private var showSource = false
    @State private var zoom: CGFloat = 1.0
    @State private var copied = false

    private var parsed: MermaidDiagram {
        MermaidParser.parse(code)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PiTaskTheme.accent)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                if !showSource {
                    HStack(spacing: 4) {
                        Button("−") { zoom = max(0.4, (zoom - 0.15).roundedToTwoDecimals()) }
                            .buttonStyle(PiTaskGhostButtonStyle())
                        Button("\(Int(round(zoom * 100)))%") { zoom = 1.0 }
                            .buttonStyle(PiTaskGhostButtonStyle())
                            .help(L10n.t("重置为 100%", "Reset zoom to 100%"))
                        Button("+") { zoom = min(2.5, (zoom + 0.15).roundedToTwoDecimals()) }
                            .buttonStyle(PiTaskGhostButtonStyle())
                    }
                }

                PiTaskSegmentedBar(
                    selection: $showSource,
                    items: [
                        PiTaskSegmentedItem(false, title: L10n.t("图表", "Diagram")),
                        PiTaskSegmentedItem(true, title: L10n.t("源码", "Source")),
                    ],
                    compact: true
                )

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    Label(
                        copied ? L10n.t("已复制", "Copied") : L10n.t("复制", "Copy"),
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(PiTaskTheme.headerBackground)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if showSource {
                ScrollView([.horizontal, .vertical], showsIndicators: true) {
                    Text(verbatim: code)
                        .font(.system(size: 13, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(PiTaskTheme.inputBackground)
            } else {
                switch parsed {
                case let .flowchart(fc):
                    MermaidFlowchartCanvasView(flowchart: fc, zoom: zoom, enableVerticalScroll: true)
                case let .sequence(seq):
                    MermaidSequenceCanvasView(sequence: seq, zoom: zoom, enableVerticalScroll: true)
                case .unsupported:
                    ScrollView([.horizontal, .vertical]) {
                        Text(verbatim: code)
                            .font(.system(size: 13, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(18)
                    }
                }
            }
        }
        .background(PiTaskTheme.canvasBackground)
        .frame(minWidth: 760, minHeight: 500)
    }
}

private extension CGFloat {
    func roundedToTwoDecimals() -> CGFloat {
        (self * 100).rounded() / 100
    }
}

private struct MermaidFlowchartCanvasView: View {
    let flowchart: MermaidFlowchart
    var zoom: CGFloat = 1.0
    var enableVerticalScroll: Bool = false

    private struct LayoutResult {
        let frames: [String: CGRect]
        let subgraphFrames: [(MermaidSubgraph, CGRect)]
        let totalSize: CGSize
    }

    private var layout: LayoutResult {
        Self.computeLayout(flowchart)
    }

    var body: some View {
        let lay = layout
        let scaledW = lay.totalSize.width * zoom
        let scaledH = lay.totalSize.height * zoom
        let axes: Axis.Set = enableVerticalScroll ? [.horizontal, .vertical] : [.horizontal]

        ScrollView(axes, showsIndicators: true) {
            ZStack(alignment: .topLeading) {
                // Subgraph boxes + edges drawn on Canvas
                Canvas { ctx, _ in
                    // 1. Subgraph containers
                    for (_, rect) in lay.subgraphFrames {
                        let path = Path(roundedRect: rect, cornerRadius: 10)
                        ctx.fill(path, with: .color(PiTaskTheme.accent.opacity(0.05)))
                        ctx.stroke(
                            path,
                            with: .color(PiTaskTheme.accent.opacity(0.28)),
                            style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                        )
                    }

                    // 2. Edges & Arrowheads
                    for edge in flowchart.edges {
                        guard let fromRect = lay.frames[edge.from],
                              let toRect = lay.frames[edge.to]
                        else { continue }
                        drawEdge(ctx: &ctx, from: fromRect, to: toRect, edge: edge, horizontal: flowchart.direction.isHorizontal)
                    }
                }
                .frame(width: lay.totalSize.width, height: lay.totalSize.height)

                // Subgraph titles
                ForEach(lay.subgraphFrames, id: \.0.id) { sub, rect in
                    Text(verbatim: sub.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(PiTaskTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .position(x: rect.minX + min(rect.width / 2, 80), y: rect.minY + 12)
                }

                // Edge labels
                ForEach(flowchart.edges) { edge in
                    if !edge.label.isEmpty,
                       let fromRect = lay.frames[edge.from],
                       let toRect = lay.frames[edge.to]
                    {
                        let mid = edgeMidpoint(from: fromRect, to: toRect, horizontal: flowchart.direction.isHorizontal)
                        Text(verbatim: edge.label)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(PiTaskTheme.cardBackground)
                                    .overlay(Capsule().stroke(PiTaskTheme.subtleBorder, lineWidth: 0.8))
                            )
                            .position(mid)
                    }
                }

                // Node Views
                ForEach(flowchart.nodes) { node in
                    if let rect = lay.frames[node.id] {
                        nodeView(node, size: rect.size)
                            .position(x: rect.midX, y: rect.midY)
                    }
                }
            }
            .frame(width: lay.totalSize.width, height: lay.totalSize.height)
            .scaleEffect(zoom, anchor: .topLeading)
            .frame(width: scaledW, height: scaledH, alignment: .topLeading)
            .padding(14)
        }
        .background(PiTaskTheme.canvasBackground)
    }

    @ViewBuilder
    private func nodeView(_ node: MermaidNode, size: CGSize) -> some View {
        if node.shape == .terminal {
            Circle()
                .fill(PiTaskTheme.accent)
                .frame(width: 16, height: 16)
                .overlay(Circle().stroke(PiTaskTheme.accent.opacity(0.35), lineWidth: 4))
        } else {
            let cornerRadius: CGFloat = {
                switch node.shape {
                case .stadium, .circle: return size.height / 2
                case .rounded, .cylinder: return 10
                default: return 7
                }
            }()
            let strokeColor: Color = node.shape == .diamond ? PiTaskTheme.warnColor.opacity(0.7) : PiTaskTheme.accent.opacity(0.45)
            let fillColor: Color = node.shape == .diamond ? PiTaskTheme.warnColor.opacity(0.08) : PiTaskTheme.cardBackground

            Text(verbatim: node.label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(width: size.width, height: size.height)
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(fillColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(strokeColor, lineWidth: 1.2)
                )
                .shadow(color: Color.black.opacity(0.04), radius: 3, y: 1)
                .textSelection(.enabled)
        }
    }

    private func edgeEndpoints(from: CGRect, to: CGRect, horizontal: Bool) -> (CGPoint, CGPoint) {
        if horizontal {
            if to.midX >= from.midX {
                return (CGPoint(x: from.maxX, y: from.midY), CGPoint(x: to.minX, y: to.midY))
            } else {
                return (CGPoint(x: from.minX, y: from.midY), CGPoint(x: to.maxX, y: to.midY))
            }
        } else {
            if to.midY >= from.midY {
                return (CGPoint(x: from.midX, y: from.maxY), CGPoint(x: to.midX, y: to.minY))
            } else {
                return (CGPoint(x: from.midX, y: from.minY), CGPoint(x: to.midX, y: to.maxY))
            }
        }
    }

    private func edgeMidpoint(from: CGRect, to: CGRect, horizontal: Bool) -> CGPoint {
        let (p1, p2) = edgeEndpoints(from: from, to: to, horizontal: horizontal)
        return CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2)
    }

    private func drawEdge(ctx: inout GraphicsContext, from: CGRect, to: CGRect, edge: MermaidEdge, horizontal: Bool) {
        let (start, end) = edgeEndpoints(from: from, to: to, horizontal: horizontal)
        var path = Path()
        path.move(to: start)

        let dx = end.x - start.x
        let dy = end.y - start.y
        if horizontal {
            let c1 = CGPoint(x: start.x + dx * 0.5, y: start.y)
            let c2 = CGPoint(x: end.x - dx * 0.5, y: end.y)
            path.addCurve(to: end, control1: c1, control2: c2)
        } else {
            let c1 = CGPoint(x: start.x, y: start.y + dy * 0.5)
            let c2 = CGPoint(x: end.x, y: end.y - dy * 0.5)
            path.addCurve(to: end, control1: c1, control2: c2)
        }

        let lineWidth: CGFloat = edge.style == .thick ? 2.2 : 1.4
        let dash: [CGFloat] = edge.style == .dashed ? [5, 4] : []
        let color = Color.secondary.opacity(0.65)
        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash))

        guard edge.style != .line else { return }

        // Arrowhead tangent at end point
        let tangentAngle: CGFloat
        if horizontal {
            tangentAngle = dx >= 0 ? 0 : .pi
        } else {
            tangentAngle = dy >= 0 ? (.pi / 2) : (-.pi / 2)
        }
        let headLen: CGFloat = 7.5
        let spread: CGFloat = 0.45
        let pA = CGPoint(
            x: end.x - headLen * cos(tangentAngle - spread),
            y: end.y - headLen * sin(tangentAngle - spread)
        )
        let pB = CGPoint(
            x: end.x - headLen * cos(tangentAngle + spread),
            y: end.y - headLen * sin(tangentAngle + spread)
        )
        var head = Path()
        head.move(to: end)
        head.addLine(to: pA)
        head.addLine(to: pB)
        head.closeSubpath()
        ctx.fill(head, with: .color(color))
    }

    private static func measureNode(_ node: MermaidNode) -> CGSize {
        if node.shape == .terminal {
            return CGSize(width: 22, height: 22)
        }
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let maxTextWidth: CGFloat = 210
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let rect = (node.label as NSString).boundingRect(
            with: CGSize(width: maxTextWidth, height: 120),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let w = min(max(ceil(rect.width) + 28, 86), maxTextWidth + 28)
        let h = max(ceil(rect.height) + 18, 38)
        return CGSize(width: w, height: h)
    }

    private static func computeLayout(_ fc: MermaidFlowchart) -> LayoutResult {
        // Topological layering (Kahn + cycle fallback)
        var inDegree: [String: Int] = [:]
        var adj: [String: [String]] = [:]
        for n in fc.nodes {
            inDegree[n.id] = 0
            adj[n.id] = []
        }
        for e in fc.edges where e.from != e.to {
            adj[e.from, default: []].append(e.to)
            inDegree[e.to, default: 0] += 1
        }

        var rank: [String: Int] = [:]
        var queue = fc.nodes.map(\.id).filter { (inDegree[$0] ?? 0) == 0 }
        if queue.isEmpty, let first = fc.nodes.first?.id {
            queue = [first]
        }
        var processed: Set<String> = []
        var head = 0
        while head < queue.count {
            let u = queue[head]
            head += 1
            if processed.contains(u) { continue }
            processed.insert(u)
            let baseRank = rank[u] ?? 0
            for v in adj[u] ?? [] {
                rank[v] = max(rank[v] ?? 0, baseRank + 1)
                inDegree[v] = max(0, (inDegree[v] ?? 1) - 1)
                if inDegree[v] == 0 {
                    queue.append(v)
                }
            }
        }
        for n in fc.nodes where rank[n.id] == nil {
            rank[n.id] = 0
        }

        let maxRank = rank.values.max() ?? 0
        let reverseOrder = (fc.direction == .rl || fc.direction == .bt)
        var layers: [[MermaidNode]] = Array(repeating: [], count: maxRank + 1)
        for n in fc.nodes {
            let r = rank[n.id] ?? 0
            let idx = reverseOrder ? (maxRank - r) : r
            layers[idx].append(n)
        }

        var sizes: [String: CGSize] = [:]
        for n in fc.nodes { sizes[n.id] = measureNode(n) }

        let primaryGap: CGFloat = 56
        let secondaryGap: CGFloat = 22
        let pad: CGFloat = 16
        let horizontal = fc.direction.isHorizontal

        var frames: [String: CGRect] = [:]
        var cursorPrimary = pad
        var maxSecondary: CGFloat = 0

        // First compute layer spans to center shorter layers nicely
        let layerSecondaryTotals: [CGFloat] = layers.map { layer in
            guard !layer.isEmpty else { return 0 }
            let sum = layer.reduce(CGFloat(0)) { acc, n in
                let sz = sizes[n.id] ?? CGSize(width: 100, height: 40)
                return acc + (horizontal ? sz.height : sz.width)
            }
            return sum + CGFloat(max(0, layer.count - 1)) * secondaryGap
        }
        let maxLayerSecondary = layerSecondaryTotals.max() ?? 0

        for (layerIdx, layer) in layers.enumerated() where !layer.isEmpty {
            let layerThickness = layer.map { n -> CGFloat in
                let sz = sizes[n.id] ?? CGSize(width: 100, height: 40)
                return horizontal ? sz.width : sz.height
            }.max() ?? 40

            let totalSec = layerSecondaryTotals[layerIdx]
            var cursorSecondary = pad + max(0, (maxLayerSecondary - totalSec) / 2)

            for node in layer {
                let sz = sizes[node.id] ?? CGSize(width: 100, height: 40)
                let rect: CGRect
                if horizontal {
                    let x = cursorPrimary + (layerThickness - sz.width) / 2
                    rect = CGRect(x: x, y: cursorSecondary, width: sz.width, height: sz.height)
                    cursorSecondary += sz.height + secondaryGap
                } else {
                    let y = cursorPrimary + (layerThickness - sz.height) / 2
                    rect = CGRect(x: cursorSecondary, y: y, width: sz.width, height: sz.height)
                    cursorSecondary += sz.width + secondaryGap
                }
                frames[node.id] = rect
                maxSecondary = max(maxSecondary, horizontal ? rect.maxY : rect.maxX)
            }
            cursorPrimary += layerThickness + primaryGap
        }

        let totalW = horizontal ? max(cursorPrimary - primaryGap + pad, 200) : max(maxSecondary + pad, 200)
        let totalH = horizontal ? max(maxSecondary + pad, 90) : max(cursorPrimary - primaryGap + pad, 90)

        var subFrames: [(MermaidSubgraph, CGRect)] = []
        for sub in fc.subgraphs {
            let rects = sub.nodeIds.compactMap { frames[$0] }
            guard let first = rects.first else { continue }
            var unionRect = first
            for r in rects.dropFirst() { unionRect = unionRect.union(r) }
            let padded = unionRect.insetBy(dx: -12, dy: -16).offsetBy(dx: 0, dy: -4)
            subFrames.append((sub, padded))
        }

        return LayoutResult(
            frames: frames,
            subgraphFrames: subFrames,
            totalSize: CGSize(width: totalW, height: totalH)
        )
    }
}

// MARK: - Sequence Diagram Native Renderer

private struct MermaidSequenceCanvasView: View {
    let sequence: MermaidSequence
    var zoom: CGFloat = 1.0
    var enableVerticalScroll: Bool = false

    private let colWidth: CGFloat = 150
    private let headerHeight: CGFloat = 34
    private let rowHeight: CGFloat = 44
    private let pad: CGFloat = 18

    var body: some View {
        let count = max(sequence.participants.count, 1)
        let totalW = CGFloat(count) * colWidth + pad * 2
        let totalH = headerHeight + CGFloat(max(sequence.messages.count, 1)) * rowHeight + pad * 2 + 16
        let indexById = Dictionary(uniqueKeysWithValues: sequence.participants.enumerated().map { ($0.element.id, $0.offset) })
        let axes: Axis.Set = enableVerticalScroll ? [.horizontal, .vertical] : [.horizontal]

        func xFor(_ id: String) -> CGFloat {
            let idx = indexById[id] ?? 0
            return pad + CGFloat(idx) * colWidth + colWidth / 2
        }

        return ScrollView(axes, showsIndicators: true) {
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    // Lifelines
                    for p in sequence.participants {
                        let x = xFor(p.id)
                        var line = Path()
                        line.move(to: CGPoint(x: x, y: pad + headerHeight))
                        line.addLine(to: CGPoint(x: x, y: totalH - pad))
                        ctx.stroke(
                            line,
                            with: .color(Color.secondary.opacity(0.32)),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                        )
                    }

                    // Messages
                    for (idx, msg) in sequence.messages.enumerated() {
                        let y = pad + headerHeight + 24 + CGFloat(idx) * rowHeight
                        let x1 = xFor(msg.from)
                        let x2 = xFor(msg.to)
                        let color = PiTaskTheme.accent.opacity(0.85)
                        let dash: [CGFloat] = msg.isDashed ? [5, 4] : []

                        if abs(x1 - x2) < 1 {
                            // Self-message loop
                            var loop = Path()
                            loop.move(to: CGPoint(x: x1, y: y - 6))
                            loop.addLine(to: CGPoint(x: x1 + 36, y: y - 6))
                            loop.addLine(to: CGPoint(x: x1 + 36, y: y + 10))
                            loop.addLine(to: CGPoint(x: x1, y: y + 10))
                            ctx.stroke(loop, with: .color(color), style: StrokeStyle(lineWidth: 1.4, dash: dash))
                        } else {
                            var arrow = Path()
                            arrow.move(to: CGPoint(x: x1, y: y))
                            arrow.addLine(to: CGPoint(x: x2, y: y))
                            ctx.stroke(arrow, with: .color(color), style: StrokeStyle(lineWidth: 1.4, dash: dash))

                            let dir: CGFloat = x2 > x1 ? 1 : -1
                            var head = Path()
                            head.move(to: CGPoint(x: x2, y: y))
                            head.addLine(to: CGPoint(x: x2 - dir * 7, y: y - 4))
                            head.addLine(to: CGPoint(x: x2 - dir * 7, y: y + 4))
                            head.closeSubpath()
                            ctx.fill(head, with: .color(color))
                        }
                    }
                }
                .frame(width: totalW, height: totalH)

                // Participant headers
                ForEach(sequence.participants) { p in
                    HStack(spacing: 5) {
                        if p.isActor {
                            Image(systemName: "person.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(PiTaskTheme.accent)
                        }
                        Text(verbatim: p.label)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(PiTaskTheme.cardBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(PiTaskTheme.accent.opacity(0.45), lineWidth: 1.2)
                    )
                    .position(x: xFor(p.id), y: pad + headerHeight / 2)
                }

                // Message labels
                ForEach(Array(sequence.messages.enumerated()), id: \.element.id) { idx, msg in
                    if !msg.label.isEmpty {
                        let y = pad + headerHeight + 11 + CGFloat(idx) * rowHeight
                        let x1 = xFor(msg.from)
                        let x2 = xFor(msg.to)
                        let midX = abs(x1 - x2) < 1 ? (x1 + 48) : ((x1 + x2) / 2)
                        Text(verbatim: msg.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(PiTaskTheme.canvasBackground.opacity(0.92))
                            .position(x: midX, y: y)
                    }
                }
            }
            .frame(width: totalW, height: totalH)
            .scaleEffect(zoom, anchor: .topLeading)
            .frame(width: totalW * zoom, height: totalH * zoom, alignment: .topLeading)
        }
        .background(PiTaskTheme.canvasBackground)
    }
}

import Foundation

public enum MarkdownInlineSanitizer {
    /// Replaces HTML line-break tags (`<br>`, `<br/>`, `<br />`, case-insensitive)
    /// outside CommonMark backtick inline code spans with `"\n"`.
    public static func replaceHTMLBreaksOutsideCodeSpans(_ text: String) -> String {
        guard text.contains("<") else { return text }

        var result = String()
        result.reserveCapacity(text.count)

        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "`" {
                var openEnd = i
                var tickCount = 0
                while openEnd < text.endIndex, text[openEnd] == "`" {
                    tickCount += 1
                    openEnd = text.index(after: openEnd)
                }

                if let closeEnd = findClosingBacktickRun(in: text, from: openEnd, count: tickCount) {
                    result.append(contentsOf: text[i..<closeEnd])
                    i = closeEnd
                } else {
                    result.append(contentsOf: text[i..<openEnd])
                    i = openEnd
                }
            } else if ch == "<", let tagEnd = matchHTMLBreakTag(in: text, from: i) {
                while let last = result.last, last == " " || last == "\t" {
                    result.removeLast()
                }
                var j = tagEnd
                while j < text.endIndex, text[j] == " " || text[j] == "\t" {
                    j = text.index(after: j)
                }
                if j < text.endIndex, text[j] == "\n" || text[j] == "\r\n" {
                    i = j
                } else {
                    result.append("\n")
                    i = j
                }
            } else {
                result.append(ch)
                i = text.index(after: i)
            }
        }
        return result
    }

    private static func findClosingBacktickRun(in text: String, from start: String.Index, count targetCount: Int) -> String.Index? {
        var idx = start
        while idx < text.endIndex {
            if text[idx] == "`" {
                var runEnd = idx
                var runCount = 0
                while runEnd < text.endIndex, text[runEnd] == "`" {
                    runCount += 1
                    runEnd = text.index(after: runEnd)
                }
                if runCount == targetCount {
                    return runEnd
                }
                idx = runEnd
            } else {
                idx = text.index(after: idx)
            }
        }
        return nil
    }

    private static func matchHTMLBreakTag(in text: String, from start: String.Index) -> String.Index? {
        guard start < text.endIndex, text[start] == "<" else { return nil }
        var idx = text.index(after: start)
        guard idx < text.endIndex, text[idx] == "b" || text[idx] == "B" else { return nil }
        idx = text.index(after: idx)
        guard idx < text.endIndex, text[idx] == "r" || text[idx] == "R" else { return nil }
        idx = text.index(after: idx)
        while idx < text.endIndex, text[idx] == " " || text[idx] == "\t" {
            idx = text.index(after: idx)
        }
        if idx < text.endIndex, text[idx] == "/" {
            idx = text.index(after: idx)
        }
        while idx < text.endIndex, text[idx] == " " || text[idx] == "\t" {
            idx = text.index(after: idx)
        }
        guard idx < text.endIndex, text[idx] == ">" else { return nil }
        return text.index(after: idx)
    }
}

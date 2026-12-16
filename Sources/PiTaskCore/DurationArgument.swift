import Foundation

/// Shared CLI duration syntax. Domain stores apply their own TTL ranges.
public enum DurationArgument {
    public static func seconds(_ raw: String) -> Int? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let units: [Character: Int] = ["s": 1, "m": 60, "h": 3600, "d": 86_400]
        guard let last = text.last else { return nil }
        let unit = units[last]
        let digits = text.dropLast(unit == nil ? 0 : 1)
        guard let value = Int(digits), value > 0 else { return nil }
        let result = value.multipliedReportingOverflow(by: unit ?? 1)
        return result.overflow ? Int.max : result.partialValue
    }
}

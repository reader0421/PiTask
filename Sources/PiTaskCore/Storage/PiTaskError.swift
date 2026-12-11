import Foundation

/// Unified domain and storage error type for PiTaskCore.
public enum PiTaskError: Error, LocalizedError, Sendable, Equatable {
    case invalidInput(String)
    case validationError(String)
    case notFound(String)
    case conflict(String)
    case ioError(String)
    case sqliteError(code: Int32, message: String)
    case processError(String)
    case notReady(String)

    public var code: String {
        switch self {
        case .invalidInput: return "invalid_input"
        case .validationError: return "validation_error"
        case .notFound: return "not_found"
        case .conflict: return "conflict"
        case .ioError: return "io_error"
        case .sqliteError: return "sqlite_error"
        case .processError: return "process_error"
        case .notReady: return "not_ready"
        }
    }

    public var errorDescription: String? {
        switch self {
        case let .invalidInput(msg),
             let .validationError(msg),
             let .notFound(msg),
             let .conflict(msg),
             let .ioError(msg),
             let .processError(msg),
             let .notReady(msg):
            return msg
        case let .sqliteError(code, message):
            return "SQLite error (\(code)): \(message)"
        }
    }
}

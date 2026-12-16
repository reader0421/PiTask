import Darwin
import Foundation

/// Keep a small preview for summaries. Spill the rest to an unlinked file
/// so a crash or cancellation cannot leave a second, named copy of the log.
struct ProcessTranscript: Sendable {
    struct Stream: Sendable {
        private(set) var preview = Data()
        private var overflow: FileHandle?
        private var truncated = false
        private var firstOverflowText: String?

        var summaryText: String {
            let text = String(decoding: preview, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? firstOverflowText ?? "" : text
        }

        mutating func append(_ bytes: Data, limit: Int) {
            let count = min(bytes.count, limit - preview.count)
            preview.append(bytes.prefix(count))
            guard count < bytes.count else { return }
            // Preserve onNonEmptyOutput even when the preview is all whitespace.
            if firstOverflowText == nil {
                let tail = String(decoding: bytes.dropFirst(count), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty { firstOverflowText = String(tail.prefix(300)) }
            }
            guard !truncated else { return }
            do {
                if overflow == nil { overflow = try Self.openScratchFile() }
                try overflow?.write(contentsOf: bytes.dropFirst(count))
            } catch {
                // Logging failure must never stop draining the command's pipes.
                truncated = true
            }
        }

        private static func openScratchFile() throws -> FileHandle {
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("pitask-output-\(UUID())")
            let fd = open(path.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw PiTaskError.ioError("Cannot create process log buffer.") }
            guard unlink(path.path) == 0 else {
                close(fd)
                throw PiTaskError.ioError("Cannot unlink process log buffer.")
            }
            return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }

        func write(to file: FileHandle) throws {
            try file.write(contentsOf: preview)
            if let overflow {
                try overflow.seek(toOffset: 0)
                while let data = try overflow.read(upToCount: 65536), !data.isEmpty {
                    try file.write(contentsOf: data)
                }
            }
            if truncated { try file.write(contentsOf: Data("\n[log buffer unavailable, output truncated]".utf8)) }
        }
    }

    var exitCode: Int32
    var stdout: Stream
    var stderr: Stream

    var preview: ProcessOutput {
        ProcessOutput(exitCode: exitCode, stdout: stdout.preview, stderr: stderr.preview)
    }

    func write(to file: FileHandle, header: String, separator: String) throws {
        try file.write(contentsOf: Data(header.utf8))
        try stdout.write(to: file)
        try file.write(contentsOf: Data(separator.utf8))
        try stderr.write(to: file)
        try file.write(contentsOf: Data("\n".utf8))
    }
}

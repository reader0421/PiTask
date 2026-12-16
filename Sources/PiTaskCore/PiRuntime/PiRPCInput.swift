import Darwin
import Foundation
import Synchronization

/// One FIFO per child. A stalled reader must not block the session actor,
/// otherwise even cancellation and stop() would wait behind the full pipe.
final class PiRPCInput: Sendable {
    final class Ticket: Sendable {
        private let cancelled = Mutex(false)
        func cancel() { cancelled.withLock { $0 = true } }
        var isCancelled: Bool { cancelled.withLock { $0 } }
    }

    private let queue = DispatchQueue(label: "pitask.pi.stdin", qos: .userInitiated)
    private let handle: FileHandle
    private let closed = Mutex(false)

    init(_ handle: FileHandle) throws {
        self.handle = handle
        let fd = handle.fileDescriptor
        guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            throw PiTaskError.ioError("Cannot configure RPC stdin.")
        }
    }

    func close() {
        let wasOpen = closed.withLock { state in
            defer { state = true }
            return !state
        }
        if wasOpen { queue.async { [handle] in try? handle.close() } }
    }

    func enqueue(_ frame: Data, ticket: Ticket, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        queue.async {
            if ticket.isCancelled {
                completion(.failure(CancellationError()))
                return
            }
            do {
                try self.send(frame, ticket: ticket)
                completion(.success(()))
            } catch {
                // A partial frame cannot be followed by another JSON object.
                if !(error is CancellationError) { self.close() }
                completion(.failure(error))
            }
        }
    }

    private func send(_ frame: Data, ticket: Ticket) throws {
        guard !closed.withLock({ $0 }) else { throw PiTaskError.processError("Pi RPC stdin is closed.") }
        let fd = handle.fileDescriptor
        var ready = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        var deadline = ContinuousClock.now + .seconds(30)
        try frame.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var sent = 0
            while sent < bytes.count {
                guard !closed.withLock({ $0 }) else { throw PiTaskError.processError("Pi RPC stdin is closed.") }
                // Once a frame has started, preserve framing even if its caller left.
                if sent == 0, ticket.isCancelled { throw CancellationError() }
                guard ContinuousClock.now < deadline else { throw PiTaskError.processError("Pi RPC stdin stalled.") }
                let n = Darwin.write(fd, base.advanced(by: sent), bytes.count - sent)
                if n > 0 {
                    sent += n
                    deadline = .now + .seconds(30)
                } else if n < 0, errno == EINTR {
                    continue
                } else if n < 0, errno == EAGAIN {
                    if poll(&ready, 1, 50) < 0 && errno != EINTR {
                        throw PiTaskError.processError("Failed to poll Pi RPC stdin.")
                    }
                } else {
                    throw PiTaskError.processError("Failed to write Pi RPC frame.")
                }
            }
        }
    }
}

import Foundation
import Testing
@testable import PiTaskCore

@Suite("PiTask Stage M2 IPC Tests")
struct PiTaskM2IPCTests {
    @Test("UnixSocketIPCServer receives CLI notification frames over pitask.sock")
    func unixSocketIPCRoundTrip() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-ipc-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let socketURL = root.appendingPathComponent("pitask.sock")
        let box = FrameBox()
        let server = UnixSocketIPCServer(socketURL: socketURL) { frame in
            Task { await box.append(frame) }
        }
        try server.start()
        defer { server.stop() }

        UnixSocketIPCClient.notify(socketURL: socketURL, event: "secret_requested", taskId: "T-1", slotId: "stripe-key")

        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if await box.count() >= 1 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let frames = await box.all()
        #expect(frames.count == 1)
        #expect(frames.first?.event == "secret_requested")
        #expect(frames.first?.taskId == "T-1")
        #expect(frames.first?.slotId == "stripe-key")
    }
}

private actor FrameBox {
    private var frames: [IPCNotificationFrame] = []
    func append(_ f: IPCNotificationFrame) { frames.append(f) }
    func count() -> Int { frames.count }
    func all() -> [IPCNotificationFrame] { frames }
}

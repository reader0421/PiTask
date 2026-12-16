import Darwin
import Foundation
import Testing
@testable import PiTaskCore

@MainActor
struct RemoteReplyBridgeTests {
    @Test func disabledByDefaultAndMissingConfigurationDoesNotLaunch() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("remote-reply.json")
        let bridge = RemoteReplyBridge(configurationURL: config) { _ in
            Issue.record("A disabled bridge must not dispatch")
            return .forbidden
        }
        #expect(bridge.status == .disabled)
        #expect(!bridge.enabled)
        #expect(!bridge.approvalsEnabled)
        bridge.reconnect()
        #expect(bridge.status == .disabled)
        bridge.setEnabled(true)
        #expect(bridge.status == .unconfigured)
        try Data("{\"executable\":\"relative-path\"}".utf8).write(to: config)
        bridge.reconnect()
        #expect(bridge.status == .invalidConfiguration)
        bridge.setEnabled(false)
        #expect(bridge.status == .disabled)
    }

    @Test func privateIPCRequiresReadinessAndIndependentApprovalOptIn() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = try makeConfiguration(root, script: #"""
        request() {
          printf '%s\n' "$1"
          IFS= read -r reply || exit 2
          case "$reply" in *\"status\":\"$2\"*) ;; *) exit 3 ;; esac
        }
        request '{"event":"remote.task_abort","id":"before","task_id":"T-1"}' unavailable
        printf '%s\n' '{"event":"ready"}'
        request '{"event":"remote.ui_respond","id":"default","task_id":"T-1","request_id":"confirm-1","approved":true}' "$EXPECTED_APPROVAL"
        request '{"event":"remote.ui_respond","id":"missing-bool","task_id":"T-1","request_id":"confirm-1"}' invalid
        request '{"event":"remote.ui_respond","id":"text-value","task_id":"T-1","request_id":"confirm-1","approved":true,"value":"text"}' invalid
        request '{"event":"inbox_received","id":"wrong-channel","task_id":"T-1"}' invalid
        request '{"event":"remote.task_send","id":"send","task_id":"T-1","message":"hello"}' accepted
        IFS= read -r until_shutdown
        """#, approvalExpected: "forbidden")
        var actions: [RemoteReplyAction] = []
        let bridge = RemoteReplyBridge(configurationURL: config) {
            actions.append($0)
            return .accepted
        }
        bridge.setEnabled(true)
        let prompt = RemoteReplyAction.send(taskId: "T-1", message: "hello", mode: .auto)
        #expect(await eventually { actions == [prompt] })
        #expect(bridge.status == .connected)
        bridge.setApprovalsEnabled(true)
        try makeConfiguration(root, script: #"""
        printf '%s\n' '{"event":"ready"}' '{"event":"remote.ui_respond","id":"approval","task_id":"T-1","request_id":"confirm-1","approved":false}'
        IFS= read -r reply || exit 2
        case "$reply" in *\"status\":\"accepted\"*) ;; *) exit 3 ;; esac
        IFS= read -r until_shutdown
        """#)
        bridge.reconnect()
        #expect(await eventually { actions == [prompt, .respond(taskId: "T-1", requestId: "confirm-1", approved: false)] })
        #expect(bridge.status == .connected)
        await bridge.shutdown()
        #expect(bridge.status == .disabled)
        #expect(!bridge.enabled)
    }

    @Test func reportsUnexpectedExitAndCanReconnect() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = try makeConfiguration(root, script: "exit 23")
        let bridge = RemoteReplyBridge(configurationURL: config) { _ in .forbidden }
        bridge.setEnabled(true)
        #expect(await eventually { bridge.status == .exited(23) })
        #expect(bridge.enabled)
        try makeConfiguration(root, script: #"""
        printf '%s\n' '{"event":"ready"}'
        IFS= read -r until_shutdown
        """#)
        bridge.reconnect()
        #expect(await eventually { bridge.status == .connected })
        await bridge.shutdown()
        #expect(bridge.status == .disabled)
    }

    @Test func reconnectResolvesSiblingInterpreterFromMinimalEnvironment() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let interpreter = root.appendingPathComponent("pitask-test-interpreter")
        try FileManager.default.createSymbolicLink(atPath: interpreter.path, withDestinationPath: "/bin/sh")
        let config = root.appendingPathComponent("bridge.json")
        let script = #"/usr/bin/env pitask-test-interpreter -c 'exit 0' || exit 127; echo '{"event":"ready"}'; read -r stop"#
        try JSONSerialization.data(withJSONObject: ["executable": interpreter.path, "args": ["-c", "\(recordShellPID)\n\(script)"]]).write(to: config)
        let bridge = RemoteReplyBridge(configurationURL: config) { _ in .forbidden }
        bridge.setEnabled(true)
        #expect(await eventually { bridge.status == .connected })
        await bridge.shutdown()
    }

    @Test func forceStopsUncooperativeChild() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = try makeConfiguration(root, script: #"""
        echo "$$" > child.pid
        trap '' TERM
        printf '%s\n' '{"event":"ready"}'
        IFS= read -r until_shutdown
        # Replace the shell in-place (preserving SIG_IGN for TERM) with a bounded sleep
        # so an aborted test run can never leave a busy-spinning orphan behind.
        exec /bin/sleep 10
        """#)
        let bridge = RemoteReplyBridge(configurationURL: config) { _ in .forbidden }
        bridge.setEnabled(true)
        #expect(await eventually { bridge.status == .connected })
        await bridge.shutdown()
        #expect(bridge.status == .disabled)
        let text = try String(contentsOf: root.appendingPathComponent("child.pid"), encoding: .utf8)
        let pid = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(await eventually { kill(pid, 0) == -1 && errno == ESRCH })
    }

    @Test func confirmationsRequireExactPendingYesNoRequest() {
        let confirm = ExtensionUIRequest(id: "yes", method: "confirm")
        let text = ExtensionUIRequest(id: "text", method: "input")
        #expect(RemoteReplyAction.permitsConfirmation(approvalsEnabled: true, requestId: "yes", pending: [confirm, text]))
        #expect(!RemoteReplyAction.permitsConfirmation(approvalsEnabled: false, requestId: "yes", pending: [confirm, text]))
        #expect(!RemoteReplyAction.permitsConfirmation(approvalsEnabled: true, requestId: "text", pending: [confirm, text]))
        #expect(!RemoteReplyAction.permitsConfirmation(approvalsEnabled: true, requestId: "missing", pending: [confirm, text]))
        #expect(RemoteReplyAction.isRemoteEvent("remote.task_send"))
        #expect(!RemoteReplyAction.isRemoteEvent("secret_requested"))
    }

    private func makeDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("reply-bridge-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @discardableResult
    private func makeConfiguration(_ root: URL, script: String, approvalExpected: String = "") throws -> URL {
        let config = root.appendingPathComponent("remote-reply.json")
        let args = ["-c", "\(recordShellPID)\nEXPECTED_APPROVAL=\(approvalExpected)\n\(script)"]
        let json = try JSONSerialization.data(withJSONObject: ["executable": "/bin/sh", "args": args])
        try json.write(to: config, options: .atomic)
        return config
    }

    private func eventually(_ check: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while !check() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return check()
    }
}

import Foundation
import Testing
@testable import PiTaskCore

@Suite("Secret output and ownership")
struct SecretIntegrityTests {
    @Test func ttlUnitsCannotOverflowBeforeDomainClamping() throws {
        #expect(DurationArgument.seconds(" 5H ") == 18000)
        #expect(DurationArgument.seconds("1s") == 1)
        #expect(DurationArgument.seconds("-2h") == nil)
        #expect(DurationArgument.seconds("3ms") == nil)
        #expect(DurationArgument.seconds("\(Int.max)d") == Int.max)
        #expect(try EphemeralConfigStore.parseTTL("\(Int.max)d") == 30 * 86400)
    }

    @Test func streamingMatchesAcrossLineAndBufferBoundaries() {
        let marker = "[REDACTED:TOKEN]"
        for needle in ["abcDEF789", "abc\nDEF789", "密钥\r\n测试", "xy"] {
            let rules = [SecretRedactor.Rule(needle: needle, replacement: marker)]
            let prefix = String(repeating: "o", count: 4200)
            let bytes = Data((prefix + needle + "ab").utf8)
            for offset in 0...needle.utf8.count + 2 {
                let cut = prefix.utf8.count + offset
                let stream = StreamingSecretRedactor(rules: rules)
                let first = stream.process(chunk: bytes.prefix(cut))
                let second = stream.process(chunk: bytes.dropFirst(cut))
                let end = stream.finish()
                #expect(first + second + end.text == prefix + marker + "ab")
                #expect(end.redactedCount == 1)
            }
        }
    }

    @Test func shortSecretsAreMaskedWithoutRescanningReplacementText() throws {
        let slot = EphemeralConfigSlot(id: "test", title: "", values: ["A": "RED", "B": "RED123"], expiresAt: "")
        let rules = SecretRedactor.buildRules(from: slot)
        let result = SecretRedactor.redact("RED123 RED", using: rules)
        #expect(result.text == "[REDACTED:B] [REDACTED:A]")
        #expect(result.count == 2)
        #expect(try EphemeralConfigStore.parseTTL("\(Int.max)d") == 30 * 86_400)
    }

    @Test func runtimeChecksSecretOwnersWithoutChangingStandaloneCLI() throws {
        var slot = EphemeralConfigSlot(id: "test", title: "", taskId: "T1", expiresAt: "")
        let task = ["PITASK_TASK_ID": "T1", "PITASK_PROJECT_ID": "P1"]
        let session = ["PITASK_SESSION_ID": "S-1"]
        try SecretExecutor.validateOwner(slot, environment: task)
        try SecretExecutor.validateOwner(slot, environment: [:])
        #expect(throws: PiTaskError.self) { try SecretExecutor.validateOwner(slot, environment: session) }
        slot.taskId = "S-1"
        try SecretExecutor.validateOwner(slot, environment: session)
        #expect(throws: PiTaskError.self) { try SecretExecutor.validateOwner(slot, environment: task) }
        slot.scope = .project
        slot.projectId = "P1"
        try SecretExecutor.validateOwner(slot, environment: task)
        #expect(throws: PiTaskError.self) { try SecretExecutor.validateOwner(slot, environment: session) }
        slot.projectId = "P2"
        #expect(throws: PiTaskError.self) { try SecretExecutor.validateOwner(slot, environment: task) }
        slot.scope = .global
        try SecretExecutor.validateOwner(slot, environment: task)
        #expect(throws: PiTaskError.self) { try SecretExecutor.validateOwner(slot, environment: session) }
    }

    @Test func reusingSlotCannotChangeOwnerOrDropMasking() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EphemeralConfigStore(paths: .init(dataDir: root, appSupportDir: root))
        _ = try store.requestSlot(id: "one", title: "First", taskId: "T1", fields: [.init(key: "TOKEN")])
        let original = try store.saveHumanInput(id: "one", values: ["TOKEN": "synthetic"])
        #expect(throws: PiTaskError.self) { try store.requestSlot(id: "one", title: nil, taskId: "T2") }
        #expect(throws: PiTaskError.self) { try store.requestSlot(id: "one", title: nil, scope: .global) }
        #expect(throws: PiTaskError.self) {
            try store.requestSlot(id: "one", title: nil, taskId: "T1", fields: [.init(key: "TOKEN", sensitive: false)])
        }
        #expect(try store.get(id: "one") == original)
    }
}

import Foundation
import Testing
@testable import PiTaskCore

struct PiDefaultModelStoreTests {
    @Test func setDefaultPreservesPreferencesAndMatchesProvider() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("settings.json")
        let store = PiDefaultModelStore(settingsFile: file)
        #expect(try store.defaultID() == nil)
        try store.setDefault(.init(provider: "first", modelId: "same", name: "Test"))
        #expect(try store.defaultID() == "first/same")
        try Data(#"{"extra":{"keep":true},"defaultProvider":"first","defaultModel":"same"}"#.utf8).write(to: file)
        try store.setDefault(.init(provider: "second", modelId: "same", name: "Test"))
        #expect(try store.defaultID() == "second/same")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        #expect((json?["extra"] as? [String: Bool])?["keep"] == true)
    }

    @Test func neverOverwriteInvalidOrLockedSettings() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("settings.json")
        let store = PiDefaultModelStore(settingsFile: file)
        let model = PiModelInfo(provider: "mock", modelId: "test", name: "Test")
        try Data("{".utf8).write(to: file)
        #expect(throws: (any Error).self) { try store.setDefault(model) }
        #expect(try Data(contentsOf: file) == Data("{".utf8))
        try Data("{}".utf8).write(to: file)
        let lock = file.appendingPathExtension("lock")
        try fm.createDirectory(at: lock, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try store.setDefault(model) }
        #expect(fm.fileExists(atPath: lock.path))
        #expect(try store.defaultID() == nil)
    }
}

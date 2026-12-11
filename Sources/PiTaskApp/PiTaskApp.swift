import SwiftUI
import PiTaskCore
import PiTaskDesignSystem

/// Native macOS multi-window application shell.
/// Full TaskWorkspaceWindow and MenuBarExtra are delivered in M2.
@main
struct PiTaskApp: App {
    var body: some Scene {
        WindowGroup("PiTask") {
            VStack(spacing: 12) {
                Text("PiTask")
                    .font(.largeTitle.bold())
                Text("Stage M0 Foundation — UI arrives in Stage M2")
                    .foregroundStyle(.secondary)
            }
            .padding(32)
            .frame(minWidth: 420, minHeight: 240)
        }
    }
}

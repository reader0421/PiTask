import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct TaskWorkspaceWindowView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow
    @State private var showInspector = true

    var body: some View {
        VStack(spacing: 0) {
            if let err = appState.errorBanner {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.caption)
                    Spacer()
                    Button("Dismiss") { appState.errorBanner = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.12))
            }

            HSplitView {
                TaskTreeSidebarView(appState: appState)
                    .frame(minWidth: 240, idealWidth: 270, maxWidth: 340)

                TaskStreamCenterView(appState: appState)
                    .frame(minWidth: 480, maxWidth: .infinity)

                if showInspector {
                    TaskInspectorPaneView(appState: appState)
                        .frame(minWidth: 300, idealWidth: 350, maxWidth: 460)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    appState.reloadAll()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }

                Button {
                    openWindow(id: "code-workspace")
                } label: {
                    Label("Code", systemImage: "chevron.left.forwardslash.chevron.right")
                }

                Button {
                    openWindow(id: "ephemeral-secrets")
                } label: {
                    Label("Secrets (\(appState.allSecretSlots.count))", systemImage: "lock.shield")
                }

                Button {
                    showInspector.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.right")
                }
            }
        }
    }
}

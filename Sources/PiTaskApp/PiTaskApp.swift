import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

@MainActor
final class PiTaskAppDelegate: NSObject, NSApplicationDelegate {
    private var windowObservers: [NSObjectProtocol] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Force floating overlay scrollbars globally (no legacy gray track gutter)
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
        PiTaskAppearance.apply(PiTaskAppearance.current)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        PiTaskAppearance.apply(PiTaskAppearance.current)
        applyOverlayScrollbarsToAllWindows()
        let center = NotificationCenter.default
        let token = center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                self?.applyOverlayScrollbars(in: window.contentView)
            }
        }
        windowObservers.append(token)
    }

    private func applyOverlayScrollbarsToAllWindows() {
        for window in NSApp.windows {
            applyOverlayScrollbars(in: window.contentView)
        }
    }

    private func applyOverlayScrollbars(in view: NSView?) {
        guard let view else { return }
        if let scrollView = view as? NSScrollView {
            if scrollView.scrollerStyle != .overlay {
                scrollView.scrollerStyle = .overlay
            }
            if scrollView.drawsBackground {
                scrollView.drawsBackground = false
            }
        }
        for subview in view.subviews {
            applyOverlayScrollbars(in: subview)
        }
    }
}

@main
struct PiTaskApp: App {
    @NSApplicationDelegateAdaptor(PiTaskAppDelegate.self) private var appDelegate
    @State private var appState = PiTaskAppState()

    init() {
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
    }

    var body: some Scene {
        WindowGroup("PiTask", id: "task-workspace") {
            TaskWorkspaceWindowView(appState: appState)
                .pitaskWindowChrome()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 860)

        WindowGroup(L10n.t("任务详情", "Task Detail"), id: "task-detail", for: String.self) { $taskId in
            if let taskId {
                TaskDetailWindowView(appState: appState, taskId: taskId)
                    .pitaskWindowChrome()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 820, height: 720)

        Window(L10n.t("收件箱", "Inbox"), id: "global-inbox") {
            GlobalInboxWindowView(appState: appState)
                .pitaskWindowChrome()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1020, height: 700)

        Window(L10n.t("待办池", "Todos"), id: "global-todos") {
            GlobalTodosWindowView(appState: appState)
                .pitaskWindowChrome()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 980, height: 680)

        Window(L10n.t("结构化清单", "Structured Lists"), id: "global-lists") {
            GlobalListsWindowView(appState: appState)
                .pitaskWindowChrome()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 700)

        Window(L10n.t("代码", "Code"), id: "code-workspace") {
            CodeWorkspaceWindowView()
                .environment(appState)
                .pitaskWindowChrome()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)

        WindowGroup(L10n.t("代码", "Code"), id: "code-repo", for: String.self) { $repoID in
            if let repoID {
                CodeRepositoryWindowView(repositoryID: repoID)
                    .environment(appState)
                    .pitaskWindowChrome()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 780)

        Window(L10n.t("临时环境变量", "Ephemeral Secrets"), id: "ephemeral-secrets") {
            EphemeralSecretWindowView(appState: appState)
                .pitaskWindowChrome()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 820, height: 560)

        Window(L10n.t("项目管理", "Projects"), id: "project-manager") {
            ProjectManagerWindowView(appState: appState)
                .pitaskWindowChrome()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 860, height: 600)

        Window(L10n.t("定时", "Scheduled"), id: "scheduler") {
            SchedulerWindowView(appState: appState)
                .pitaskWindowChrome()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 880, height: 580)

        Window(L10n.t("设置", "Settings"), id: "settings") {
            SettingsWindowView(appState: appState)
                .pitaskWindowChrome()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 860, height: 600)
        .commands {
            CommandGroup(replacing: .appSettings) {
                OpenSettingsCommandButton()
            }
        }

        MenuBarExtra {
            MenuBarContentView(appState: appState)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: appState.waitingInputCount > 0 ? "exclamationmark.bubble.fill" : "bolt.circle.fill")
                if appState.runningTaskCount > 0 {
                    Text("\(appState.runningTaskCount)")
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}

private struct OpenSettingsCommandButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(L10n.t("设置…", "Settings…")) {
            openWindow(id: "settings")
            NSApp.activate(ignoringOtherApps: true)
        }
        .keyboardShortcut(",", modifiers: .command)
    }
}

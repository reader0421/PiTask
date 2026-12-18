import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

@MainActor
final class PiTaskAppDelegate: NSObject, NSApplicationDelegate {
    private var windowObservers: [NSObjectProtocol] = []
    private var isTerminating = false
    let appState = PiTaskAppState()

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

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        let active = appState.liveActiveTasks
        if !active.isEmpty, !confirmQuitting(active) {
            return .terminateCancel
        }
        isTerminating = true
        Task {
            await appState.prepareForTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func confirmQuitting(_ active: [(id: String, title: String, status: TaskStreamStatus)]) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.t(
            "当前有 \(active.count) 个任务正在运行，确定退出 PiTask 吗？",
            "\(active.count) Task(s) Running — Quit PiTask?"
        )
        let preview = active.prefix(5).map { "• \($0.title)" }.joined(separator: "\n")
        let extra = active.count > 5 ? L10n.t("\n… 等共 \(active.count) 个任务", "\n… and \(active.count - 5) more") : ""
        alert.informativeText = preview + extra + L10n.t(
            "\n\n退出应用将立即终止所有正在执行的 Agent 会话。",
            "\n\nQuitting will terminate all currently running Agent sessions."
        )
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))
        alert.addButton(withTitle: L10n.t("仍要退出", "Quit Anyway"))

        return alert.runModal() == .alertSecondButtonReturn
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
    private var appState: PiTaskAppState { appDelegate.appState }

    init() {
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
    }

    var body: some Scene {
        Window("PiTask", id: "task-workspace") {
            TaskWorkspaceWindowView(appState: appState)
                .modifier(TemporarySessionHotKeyHost(appState: appState))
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

        WindowGroup(L10n.t("Markdown 阅读器", "Markdown Reader"), id: "markdown-reader", for: String.self) { $docId in
            if let docId {
                MarkdownReaderWindowView(appState: appState, documentId: docId)
                    .pitaskWindowChrome()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 880, height: 760)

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

        Window(L10n.t("实时输出", "Live Output"), id: "global-logs") {
            GlobalLogsWindowView(appState: appState)
                .pitaskWindowChrome()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1060, height: 680)

        Window(L10n.t("订阅通道", "Subscription Channels"), id: "global-subscriptions") {
            GlobalSubscriptionsWindowView(appState: appState)
                .pitaskWindowChrome()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 980, height: 640)

        Window(L10n.t("工作活跃度", "Work Activity"), id: "global-usage") {
            WorkActivityWindowView(appState: appState)
                .pitaskWindowChrome()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1020, height: 680)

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
            CommandGroup(after: .newItem) {
                NewTemporarySessionCommand(appState: appState)
            }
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

private struct NewTemporarySessionCommand: View {
    @Environment(\.openWindow) private var openWindow
    let appState: PiTaskAppState

    var body: some View {
        Button(L10n.catalog("New Temporary Session")) {
            openWindow(id: "task-workspace")
            appState.createTemporarySession()
        }
        .keyboardShortcut("n", modifiers: [.command, .shift])
    }
}

extension L10n {
    // SwiftPM copies Resources verbatim instead of compiling the string catalog.
    private static let translations: [String: String] = {
        struct Catalog: Decodable {
            struct Entry: Decodable {
                struct Localization: Decodable {
                    struct Unit: Decodable { let value: String }
                    let stringUnit: Unit?
                }
                let localizations: [String: Localization]?
            }
            let strings: [String: Entry]
        }
        guard let url = Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings", subdirectory: "Resources"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else { return [:] }
        return catalog.strings.compactMapValues { $0.localizations?["zh-Hans"]?.stringUnit?.value }
    }()

    static func catalog(_ key: String) -> String {
        isChinese ? translations[key] ?? key : key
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

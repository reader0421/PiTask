import AppKit
import SwiftUI
import WebKit

// MARK: - Local Offline Scheme Handler (`pitask-monaco://`)

private final class PiTaskMonacoSchemeHandler: NSObject, WKURLSchemeHandler {
    private let rootDirectory: URL

    init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, url.host == "host" else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }

        var relativePath = url.path
        if relativePath.hasPrefix("/") {
            relativePath.removeFirst()
        }
        if relativePath.isEmpty {
            relativePath = "index.html"
        }

        let fileURL = rootDirectory.appendingPathComponent(relativePath).standardizedFileURL.resolvingSymlinksInPath()
        guard fileURL.pathComponents.starts(with: rootDirectory.pathComponents),
              let data = try? Data(contentsOf: fileURL)
        else {
            let response = HTTPURLResponse(
                url: url,
                statusCode: 404,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/plain"]
            )!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(Data("Not Found".utf8))
            urlSchemeTask.didFinish()
            return
        }

        let mime = Self.mimeType(for: fileURL.pathExtension.lowercased())
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": mime,
                "Content-Length": "\(data.count)",
                "Access-Control-Allow-Origin": "*",
            ]
        )!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    private static func mimeType(for ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "ttf": return "font/ttf"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "svg": return "image/svg+xml"
        case "json": return "application/json; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}

private enum PiTaskMonacoResources {
    static var rootDirectory: URL? {
        if let url = Bundle.module.url(forResource: "Monaco", withExtension: nil) {
            return url
        }
        if let mainRes = Bundle.main.resourceURL {
            let candidate = mainRes
                .appendingPathComponent("PiTask_PiTaskDesignSystem.bundle")
                .appendingPathComponent("Monaco")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}

private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

private enum MonacoPayload: Equatable {
    case file(content: String, path: String, fontSize: Int, line: Int?, theme: String)
    case diff(original: String, modified: String, path: String, sideBySide: Bool, fontSize: Int, theme: String)
}

public enum MonacoDiffDirection: Sendable {
    case next
    case previous
}

public struct MonacoDiffCommand: Equatable, Sendable {
    public let id: UUID
    public let direction: MonacoDiffDirection

    public init(_ direction: MonacoDiffDirection) {
        self.id = UUID()
        self.direction = direction
    }
}

private struct MonacoWebHostView: NSViewRepresentable {
    let payload: MonacoPayload
    let diffCommand: MonacoDiffCommand?
    let onDiffChangeCount: ((Int) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(onDiffChangeCount: onDiffChangeCount)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let userContent = WKUserContentController()
        userContent.add(WeakScriptMessageProxy(target: context.coordinator), name: "pitaskMonaco")
        config.userContentController = userContent

        if let rootDir = PiTaskMonacoResources.rootDirectory {
            config.setURLSchemeHandler(PiTaskMonacoSchemeHandler(rootDirectory: rootDir), forURLScheme: "pitask-monaco")
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = webView
        context.coordinator.pendingPayload = payload
        context.coordinator.lastDiffCommandID = diffCommand?.id

        if let url = URL(string: "pitask-monaco://host/index.html") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onDiffChangeCount = onDiffChangeCount
        context.coordinator.apply(payload: payload)
        if let diffCommand, diffCommand.id != context.coordinator.lastDiffCommandID {
            context.coordinator.lastDiffCommandID = diffCommand.id
            context.coordinator.goToDiff(diffCommand.direction)
        }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "pitaskMonaco")
        coordinator.webView = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var isReady = false
        var pendingPayload: MonacoPayload?
        var lastAppliedPayload: MonacoPayload?
        var lastDiffCommandID: UUID?
        var onDiffChangeCount: ((Int) -> Void)?

        init(onDiffChangeCount: ((Int) -> Void)?) {
            self.onDiffChangeCount = onDiffChangeCount
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String
            else { return }

            switch type {
            case "ready":
                isReady = true
                if let pending = pendingPayload {
                    pendingPayload = nil
                    send(payload: pending)
                }
            case "diffStats":
                if let changeCount = body["changeCount"] as? Int {
                    onDiffChangeCount?(changeCount)
                }
            default:
                break
            }
        }

        func apply(payload: MonacoPayload) {
            if payload == lastAppliedPayload { return }
            if !isReady {
                pendingPayload = payload
                return
            }
            send(payload: payload)
        }

        func goToDiff(_ direction: MonacoDiffDirection) {
            guard isReady, let webView else { return }
            let dir = direction == .previous ? "previous" : "next"
            webView.evaluateJavaScript("window.PiTaskMonaco?.goToDiff('\(dir)')")
        }

        private func send(payload: MonacoPayload) {
            guard let webView else { return }
            let previous = lastAppliedPayload
            lastAppliedPayload = payload

            switch (previous, payload) {
            case let (
                .file(oldContent, oldPath, oldFont, oldLine, oldTheme),
                .file(newContent, newPath, newFont, newLine, newTheme)
            ) where oldContent == newContent && oldPath == newPath:
                if oldFont != newFont || oldTheme != newTheme {
                    evalCall("updateOptions", dict: ["fontSize": newFont, "theme": newTheme], on: webView)
                }
                if oldLine != newLine, let newLine {
                    webView.evaluateJavaScript("window.PiTaskMonaco?.revealLine(\(newLine))")
                }
                return

            case let (
                .diff(oldOrig, oldMod, oldPath, oldSide, oldFont, oldTheme),
                .diff(newOrig, newMod, newPath, newSide, newFont, newTheme)
            ) where oldOrig == newOrig && oldMod == newMod && oldPath == newPath:
                if oldSide != newSide || oldFont != newFont || oldTheme != newTheme {
                    evalCall(
                        "updateOptions",
                        dict: ["fontSize": newFont, "sideBySide": newSide, "theme": newTheme],
                        on: webView
                    )
                }
                return

            default:
                break
            }

            switch payload {
            case let .file(content, path, fontSize, line, theme):
                var dict: [String: Any] = [
                    "content": content,
                    "path": path,
                    "fontSize": fontSize,
                    "theme": theme,
                ]
                if let line { dict["line"] = line }
                evalCall("setFile", dict: dict, on: webView)

            case let .diff(original, modified, path, sideBySide, fontSize, theme):
                let dict: [String: Any] = [
                    "original": original,
                    "modified": modified,
                    "path": path,
                    "sideBySide": sideBySide,
                    "fontSize": fontSize,
                    "theme": theme,
                ]
                evalCall("setDiff", dict: dict, on: webView)
            }
        }

        private func evalCall(_ method: String, dict: [String: Any], on webView: WKWebView) {
            guard let data = try? JSONSerialization.data(withJSONObject: dict),
                  let json = String(data: data, encoding: .utf8)
            else { return }
            webView.evaluateJavaScript("window.PiTaskMonaco?.\(method)(\(json))")
        }
    }
}

/// Offline read-only Monaco code viewer (`pitask-monaco://`), instantiated strictly on demand inside `CodeWorkspaceWindow`.
public struct MonacoFileView: View {
    @Environment(\.colorScheme) private var colorScheme

    public let content: String
    public let path: String
    public let fontSize: Int
    public let line: Int?

    public init(content: String, path: String, fontSize: Int = 13, line: Int? = nil) {
        self.content = content
        self.path = path
        self.fontSize = fontSize
        self.line = line
    }

    public var body: some View {
        MonacoWebHostView(
            payload: .file(
                content: content,
                path: path,
                fontSize: fontSize,
                line: line,
                theme: colorScheme == .light ? "light" : "dark"
            ),
            diffCommand: nil,
            onDiffChangeCount: nil
        )
    }
}

/// Offline read-only Monaco full-context Diff viewer (`pitask-monaco://`) with Side-by-Side / Inline toggle.
public struct MonacoDiffView: View {
    @Environment(\.colorScheme) private var colorScheme

    public let original: String
    public let modified: String
    public let path: String
    public let sideBySide: Bool
    public let fontSize: Int
    public let command: MonacoDiffCommand?
    public let onChangeCount: ((Int) -> Void)?

    public init(
        original: String,
        modified: String,
        path: String,
        sideBySide: Bool = true,
        fontSize: Int = 13,
        command: MonacoDiffCommand? = nil,
        onChangeCount: ((Int) -> Void)? = nil
    ) {
        self.original = original
        self.modified = modified
        self.path = path
        self.sideBySide = sideBySide
        self.fontSize = fontSize
        self.command = command
        self.onChangeCount = onChangeCount
    }

    public var body: some View {
        MonacoWebHostView(
            payload: .diff(
                original: original,
                modified: modified,
                path: path,
                sideBySide: sideBySide,
                fontSize: fontSize,
                theme: colorScheme == .light ? "light" : "dark"
            ),
            diffCommand: command,
            onDiffChangeCount: onChangeCount
        )
    }
}

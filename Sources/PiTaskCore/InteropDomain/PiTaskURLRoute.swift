import Foundation

/// Parsed deep-link route for `pitask://` URL Scheme (`docs/04` section 2.4).
public enum PiTaskURLRoute: Sendable, Equatable {
    case task(taskId: String, tab: String?)
    case project(slug: String)
    case code(projectSlug: String?, repoSlug: String?)
    case secret(slotId: String)
    case scheduler

    public static func parse(_ url: URL) -> PiTaskURLRoute? {
        guard url.scheme?.lowercased() == "pitask" else { return nil }
        let host = (url.host() ?? "").lowercased()
        let pathParts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func query(_ name: String) -> String? {
            queryItems.first(where: { $0.name == name })?.value
        }

        switch host {
        case "task":
            guard let taskId = pathParts.first else { return nil }
            return .task(taskId: taskId, tab: query("tab"))
        case "project":
            guard let slug = pathParts.first else { return nil }
            return .project(slug: slug)
        case "code":
            return .code(projectSlug: query("project"), repoSlug: query("repo") ?? pathParts.first)
        case "secret":
            guard let slotId = pathParts.first else { return nil }
            return .secret(slotId: slotId)
        case "scheduler":
            return .scheduler
        default:
            return nil
        }
    }
}

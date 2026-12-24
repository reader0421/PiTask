import Foundation

public enum ProjectDiscoveryError: LocalizedError, Equatable, Sendable {
    case ambiguous([String])
    case pathUnavailable(String)

    public var code: String {
        switch self {
        case .ambiguous: "ambiguous"
        case .pathUnavailable: "path_unavailable"
        }
    }

    public var errorDescription: String? {
        switch self {
        case let .ambiguous(options): "Choose one: " + options.joined(separator: "; ")
        case let .pathUnavailable(ref): "Directory unavailable for \(ref). Check the registered path and permissions."
        }
    }
}

public struct ProjectIndexEntry: Codable, Sendable, Equatable, Identifiable {
    public let id, slug, name: String
    public let aliases: [String]
    public let repositoryCount: Int
    public let matchReason: String?

    enum CodingKeys: String, CodingKey {
        case id, slug, name, aliases
        case repositoryCount = "repository_count"
        case matchReason = "match_reason"
    }

    fileprivate init(_ project: ProjectDefinition, reason: String? = nil) {
        id = project.id
        slug = project.slug
        name = project.name
        aliases = project.aliases ?? []
        repositoryCount = project.repositories.count
        matchReason = reason
    }
}

/// Explicit projection: never serialize commands, actions, tags or arbitrary metadata.
public struct ProjectContext: Codable, Sendable, Equatable, Identifiable {
    public struct Repository: Codable, Sendable, Equatable, Identifiable {
        public let id, name, slug, path: String
        public let exists: Bool
        public let agentsPath: String?

        enum CodingKeys: String, CodingKey {
            case id, name, slug, path, exists
            case agentsPath = "agents_path"
        }
    }

    public struct StewardTask: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let title: String
        public let status: TaskStatus
        public let isPrimaryProject: Bool

        public init(id: String, title: String, status: TaskStatus, isPrimaryProject: Bool) {
            self.id = id
            self.title = title
            self.status = status
            self.isPrimaryProject = isPrimaryProject
        }

        enum CodingKeys: String, CodingKey {
            case id, title, status
            case isPrimaryProject = "is_primary_project"
        }
    }

    public let id, slug, name, description: String
    public let aliases: [String]
    public let externalRefs: [String: String]
    public let repositories: [Repository]
    public var stewardTasks: [StewardTask]

    enum CodingKeys: String, CodingKey {
        case id, slug, name, description, aliases, repositories
        case externalRefs = "external_refs"
        case stewardTasks = "steward_tasks"
    }

    public init(
        id: String,
        slug: String,
        name: String,
        description: String,
        aliases: [String],
        externalRefs: [String: String],
        repositories: [Repository],
        stewardTasks: [StewardTask] = []
    ) {
        self.id = id
        self.slug = slug
        self.name = name
        self.description = description
        self.aliases = aliases
        self.externalRefs = externalRefs
        self.repositories = repositories
        self.stewardTasks = stewardTasks
    }
}

public struct ProjectPath: Codable, Sendable, Equatable {
    public let projectId: String
    public let repositoryId: String?
    public let path: String

    enum CodingKeys: String, CodingKey {
        case projectId = "project_id"
        case repositoryId = "repository_id"
        case path
    }
}

private func normalized(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
}

extension ProjectStore {
    static func cleanAliases(_ values: [String]) throws -> [String] {
        var seen = Set<String>()
        var aliases: [String] = []
        for value in values {
            let alias = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !alias.isEmpty else { continue }
            guard alias.count <= 100, alias.rangeOfCharacter(from: .controlCharacters) == nil,
                  !alias.contains("/"), !alias.contains(","), !alias.contains("，") else {
                throw PiTaskError.invalidInput("Use short, single-line aliases without commas or slashes.")
            }
            if seen.insert(normalized(alias)).inserted { aliases.append(alias) }
        }
        return aliases
    }

    static func cleanReferences(_ values: [String: String]) throws -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in values {
            let provider = normalized(key)
            let ref = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard provider.wholeMatch(of: /[a-z][a-z0-9._-]{0,63}/) != nil,
                  ref.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]{0,127}/) != nil,
                  result[provider] == nil else {
                throw PiTaskError.invalidInput("Use unique provider=project-id mappings (non-secret identifiers only).")
            }
            result[provider] = ref
        }
        return result
    }

    public static func parseExternalRefs(_ entries: [String]) throws -> [String: String] {
        var result: [String: String] = [:]
        for entry in entries where !normalized(entry).isEmpty {
            let pair = entry.components(separatedBy: "=")
            guard pair.count == 2, result[pair[0]] == nil else {
                throw PiTaskError.invalidInput("Expected one provider=project-id per provider.")
            }
            result[pair[0]] = pair[1]
        }
        return try cleanReferences(result)
    }

    public func projectIndex() throws -> [ProjectIndexEntry] {
        try list().map { ProjectIndexEntry($0) }
    }

    public func searchProjects(_ query: String) throws -> [ProjectIndexEntry] {
        let key = normalized(query)
        guard !key.isEmpty else { throw PiTaskError.invalidInput("Empty project query.") }
        var exact: [ProjectIndexEntry] = []
        var partial: [ProjectIndexEntry] = []
        for project in try list() {
            let fields = [("id", project.id), ("slug", project.slug), ("name", project.name)]
                + (project.aliases ?? []).map { ("alias", $0) }
            if let field = fields.first(where: { normalized($0.1) == key }) {
                exact.append(ProjectIndexEntry(project, reason: "exact_" + field.0))
            } else if let field = fields.first(where: { normalized($0.1).contains(key) }) {
                partial.append(ProjectIndexEntry(project, reason: "partial_" + field.0))
            }
        }
        return exact + partial
    }

    /// Stable identifiers take precedence over display names. Never fall back from an
    /// archived identifier to a different active project's name or alias.
    public func resolveProject(_ ref: String) throws -> ProjectDefinition {
        try resolveProject(ref, includeArchived: false)
    }

    public func resolveProject(_ ref: String, includeArchived: Bool) throws -> ProjectDefinition {
        let key = normalized(ref)
        guard !key.isEmpty else { throw PiTaskError.invalidInput("Empty project reference.") }
        let projects = try list(includeArchived: true)
        let identifiers = projects.filter { normalized($0.id) == key || normalized($0.slug) == key }
        let matches = identifiers.isEmpty ? projects.filter {
            !$0.archived && (normalized($0.name) == key || ($0.aliases ?? []).contains { normalized($0) == key })
        } : identifiers.filter { includeArchived || !$0.archived }
        guard let project = matches.first else { throw PiTaskError.notFound("Project not found: '\(ref)'") }
        guard matches.count == 1 else {
            throw ProjectDiscoveryError.ambiguous(matches.map { "\($0.name) (\($0.slug), \($0.id))" })
        }
        return project
    }

    private func available(_ path: String) -> Bool {
        let fm = FileManager.default
        var directory: ObjCBool = false
        return path.hasPrefix("/") && !path.utf8.contains(0) && fm.fileExists(atPath: path, isDirectory: &directory)
            && directory.boolValue && fm.isReadableFile(atPath: path) && fm.isExecutableFile(atPath: path)
    }

    public func projectContext(_ ref: String) throws -> ProjectContext {
        let project = try resolveProject(ref)
        let repositories = project.repositories.map { repo in
            let exists = available(repo.path)
            let agents = (repo.path as NSString).appendingPathComponent("AGENTS.md")
            let hasGuide = exists && (try? URL(fileURLWithPath: agents).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            return ProjectContext.Repository(id: repo.id, name: repo.name, slug: repo.slug, path: repo.path,
                                             exists: exists, agentsPath: hasGuide ? agents : nil)
        }
        return ProjectContext(id: project.id, slug: project.slug, name: project.name, description: project.description,
                              aliases: project.aliases ?? [], externalRefs: try Self.cleanReferences(project.externalRefs ?? [:]),
                              repositories: repositories)
    }

    public func projectPath(_ ref: String) throws -> ProjectPath {
        let parts = ref.components(separatedBy: "/").map(normalized)
        guard parts.count <= 2, !parts.contains(where: { ["", ".", ".."].contains($0) }) else {
            throw PiTaskError.invalidInput("Expected project[/repository].")
        }
        let project = try resolveProject(parts[0])
        if parts.count == 1, let workspace = project.workspacePath {
            guard available(workspace) else { throw ProjectDiscoveryError.pathUnavailable(project.slug) }
            return ProjectPath(projectId: project.id, repositoryId: nil, path: workspace)
        }
        var candidates = project.repositories
        if parts.count == 2 {
            let key = parts[1]
            let ids = candidates.filter { normalized($0.slug) == key || normalized($0.id) == key }
            candidates = ids.isEmpty ? candidates.filter { normalized($0.name) == key } : ids
        }
        guard let repo = candidates.first else { throw PiTaskError.notFound("No registered directory for '\(ref)'.") }
        guard candidates.count == 1 else {
            throw ProjectDiscoveryError.ambiguous(candidates.map { "\($0.name) (\(project.slug)/\($0.slug))" })
        }
        guard available(repo.path) else { throw ProjectDiscoveryError.pathUnavailable("\(project.slug)/\(repo.slug)") }
        return ProjectPath(projectId: project.id, repositoryId: repo.id, path: repo.path)
    }
}

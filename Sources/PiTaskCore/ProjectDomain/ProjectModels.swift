import Foundation

public struct RepositoryCommand: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var command: String
    public var workingSubdir: String?
    public var runInTerminal: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case command
        case workingSubdir = "working_subdir"
        case runInTerminal = "run_in_terminal"
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        command: String,
        workingSubdir: String? = nil,
        runInTerminal: Bool = false
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.workingSubdir = workingSubdir
        self.runInTerminal = runInTerminal
    }
}

public struct RepositoryDefinition: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var slug: String
    public var name: String
    /// Absolute path on disk (may be a Git repo or a plain directory).
    public var path: String
    public var defaultOpenerId: String?
    public var commands: [RepositoryCommand]

    enum CodingKeys: String, CodingKey {
        case id
        case slug
        case name
        case path
        case defaultOpenerId = "default_opener_id"
        case commands
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        slug: String,
        name: String,
        path: String,
        defaultOpenerId: String? = nil,
        commands: [RepositoryCommand] = []
    ) {
        self.id = id
        self.slug = slug
        self.name = name
        self.path = path
        self.defaultOpenerId = defaultOpenerId
        self.commands = commands
    }
}

/// Declarative external app/command jump action for plugin-free interop.
public struct ExternalActionDefinition: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case url
        case command
    }

    public var id: String
    public var name: String
    public var kind: Kind
    /// Template variables: {{project_id}}, {{project_slug}}, {{repo_path}}, {{task_id}}, {{task_dir}}
    public var targetTemplate: String

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case kind
        case targetTemplate = "target_template"
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        kind: Kind,
        targetTemplate: String
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.targetTemplate = targetTemplate
    }
}

public struct ProjectDefinition: Codable, Sendable, Equatable, Identifiable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: String
    public var slug: String
    public var name: String
    public var description: String
    // Absent in v1 files created before project discovery.
    public var aliases: [String]?
    public var externalRefs: [String: String]?
    public var workspacePath: String?
    /// 0..N bound repositories/directories; Git is strictly optional.
    public var repositories: [RepositoryDefinition]
    public var externalActions: [ExternalActionDefinition]
    public var tags: [String]
    public var metadata: [String: String]
    public var archived: Bool
    public var createdAt: String
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case id
        case slug
        case name
        case description, aliases
        case externalRefs = "external_refs"
        case workspacePath = "workspace_path"
        case repositories
        case externalActions = "external_actions"
        case tags
        case metadata
        case archived
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        schemaVersion: Int = ProjectDefinition.currentSchemaVersion,
        id: String = "proj-\(String(UUID().uuidString.prefix(8)).lowercased())",
        slug: String,
        name: String,
        description: String = "",
        aliases: [String]? = nil,
        externalRefs: [String: String]? = nil,
        workspacePath: String? = nil,
        repositories: [RepositoryDefinition] = [],
        externalActions: [ExternalActionDefinition] = [],
        tags: [String] = [],
        metadata: [String: String] = [:],
        archived: Bool = false,
        createdAt: String = ISO8601Clock.nowString(),
        updatedAt: String = ISO8601Clock.nowString()
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.slug = slug
        self.name = name
        self.description = description
        self.aliases = aliases
        self.externalRefs = externalRefs
        self.workspacePath = workspacePath
        self.repositories = repositories
        self.externalActions = externalActions
        self.tags = tags
        self.metadata = metadata
        self.archived = archived
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Flattened, read-only repository catalog entry for external tools consuming PiTask as the project SSOT.
public struct ProjectRepositoryCatalogItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(projectId):\(repoId)" }
    public var projectId: String
    public var projectSlug: String
    public var projectName: String
    public var projectArchived: Bool
    public var repoId: String
    public var slug: String
    public var name: String
    public var path: String
    public var exists: Bool

    enum CodingKeys: String, CodingKey {
        case projectId = "project_id"
        case projectSlug = "project_slug"
        case projectName = "project_name"
        case projectArchived = "project_archived"
        case repoId = "repo_id"
        case slug
        case name
        case path
        case exists
    }
}

/// Stable workspace directory and schema metadata exposed by `pitask workspace info --json`.
public struct WorkspaceInfo: Codable, Sendable, Equatable {
    public var dataDir: String
    public var projectsDir: String
    public var appSupportDir: String
    public var sqlitePath: String
    public var socketPath: String
    public var schemaVersion: Int32

    enum CodingKeys: String, CodingKey {
        case dataDir = "data_dir"
        case projectsDir = "projects_dir"
        case appSupportDir = "app_support_dir"
        case sqlitePath = "sqlite_path"
        case socketPath = "socket_path"
        case schemaVersion = "schema_version"
    }

    public init(paths: PiTaskPaths, schemaVersion: Int32 = PiTaskSchema.currentVersion) {
        self.dataDir = paths.dataDir.path
        self.projectsDir = paths.projectsDir.path
        self.appSupportDir = paths.appSupportDir.path
        self.sqlitePath = paths.sqliteFile.path
        self.socketPath = paths.socketFile.path
        self.schemaVersion = schemaVersion
    }
}

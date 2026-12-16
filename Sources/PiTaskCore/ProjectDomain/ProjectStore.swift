import Foundation

/// File-backed store for `<PiTaskData>/projects/<slug>.json`.
public final class ProjectStore: Sendable {
    public let paths: PiTaskPaths

    public init(paths: PiTaskPaths) {
        self.paths = paths
    }

    public static func validateSlug(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed.count <= 64 else {
            throw PiTaskError.validationError("Project or repository slug must be 1..64 characters.")
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              !trimmed.hasPrefix("-"),
              !trimmed.hasPrefix("_")
        else {
            throw PiTaskError.validationError("Invalid slug '\(raw)'. Allowed characters: lowercase letters, digits, '-', '_'.")
        }
        return trimmed
    }

    private func fileURL(forSlug slug: String) -> URL {
        paths.projectsDir.appendingPathComponent("\(slug).json", isDirectory: false)
    }

    private func readProject(at url: URL) throws -> ProjectDefinition {
        let project = try CanonicalJSON.decode(ProjectDefinition.self, from: url)
        // Later mutations use the decoded slug to select the output file.
        guard try Self.validateSlug(project.slug) == project.slug,
              url.lastPathComponent == "\(project.slug).json" else {
            throw PiTaskError.validationError("Project slug does not match \(url.lastPathComponent).")
        }
        return project
    }

    public func list(includeArchived: Bool = false) throws -> [ProjectDefinition] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.projectsDir.path) else { return [] }
        let urls = try fm.contentsOfDirectory(at: paths.projectsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        var projects: [ProjectDefinition] = []
        for url in urls {
            let project = try readProject(at: url)
            if includeArchived || !project.archived {
                projects.append(project)
            }
        }
        return projects.sorted { $0.slug < $1.slug }
    }

    /// Finds a project by either `slug` or `id`.
    public func find(_ identifier: String) throws -> ProjectDefinition? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let slug = try? Self.validateSlug(trimmed) {
            let url = fileURL(forSlug: slug)
            if FileManager.default.fileExists(atPath: url.path) {
                return try readProject(at: url)
            }
        }

        let all = try list(includeArchived: true)
        return all.first { $0.id == trimmed || $0.slug == trimmed.lowercased() }
    }

    public func require(_ identifier: String) throws -> ProjectDefinition {
        guard let project = try find(identifier) else {
            throw PiTaskError.notFound("Project not found: '\(identifier)'")
        }
        return project
    }

    @discardableResult
    public func create(
        slug rawSlug: String,
        name: String,
        description: String = "",
        workspacePath: String? = nil,
        tags: [String] = [],
        aliases: [String]? = nil,
        externalRefs: [String: String]? = nil,
        now: Date = Date()
    ) throws -> ProjectDefinition {
        let slug = try Self.validateSlug(rawSlug)
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            throw PiTaskError.invalidInput("Project name cannot be empty.")
        }
        let url = fileURL(forSlug: slug)
        if FileManager.default.fileExists(atPath: url.path) {
            throw PiTaskError.conflict("Project with slug '\(slug)' already exists.")
        }

        let nowStr = ISO8601Clock.nowString(date: now)
        let normalizedWorkspace = workspacePath.flatMap { path -> String? in
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).standardizedFileURL.path
        }

        let project = ProjectDefinition(
            slug: slug,
            name: cleanName,
            description: description,
            aliases: try aliases.map(Self.cleanAliases),
            externalRefs: try externalRefs.map(Self.cleanReferences),
            workspacePath: normalizedWorkspace,
            tags: tags,
            createdAt: nowStr,
            updatedAt: nowStr
        )
        try FileManager.default.createDirectory(at: paths.projectsDir, withIntermediateDirectories: true)
        try CanonicalJSON.atomicWrite(project, to: url)
        return project
    }

    @discardableResult
    public func update(
        _ identifier: String,
        name: String? = nil,
        description: String? = nil,
        workspacePath: String?? = nil,
        tags: [String]? = nil,
        archived: Bool? = nil,
        externalActions: [ExternalActionDefinition]? = nil,
        metadata: [String: String]? = nil,
        aliases: [String]? = nil,
        externalRefs: [String: String]? = nil,
        now: Date = Date()
    ) throws -> ProjectDefinition {
        var project = try require(identifier)
        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PiTaskError.invalidInput("Project name cannot be empty.")
            }
            project.name = trimmed
        }
        if let description {
            project.description = description
        }
        if let workspacePath {
            project.workspacePath = workspacePath.flatMap { path in
                let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).standardizedFileURL.path
            }
        }
        if let tags {
            project.tags = tags
        }
        if let aliases { project.aliases = try Self.cleanAliases(aliases) }
        if let externalRefs { project.externalRefs = try Self.cleanReferences(externalRefs) }
        if let archived {
            project.archived = archived
        }
        if let externalActions {
            project.externalActions = externalActions
        }
        if let metadata {
            project.metadata = metadata
        }
        project.updatedAt = ISO8601Clock.nowString(date: now)
        try CanonicalJSON.atomicWrite(project, to: fileURL(forSlug: project.slug))
        return project
    }

    @discardableResult
    public func addRepository(
        to identifier: String,
        slug rawSlug: String,
        name: String? = nil,
        path rawPath: String,
        defaultOpenerId: String? = nil,
        now: Date = Date()
    ) throws -> ProjectDefinition {
        var project = try require(identifier)
        let repoSlug = try Self.validateSlug(rawSlug)
        if project.repositories.contains(where: { $0.slug == repoSlug }) {
            throw PiTaskError.conflict("Repository '\(repoSlug)' already exists in project '\(project.slug)'.")
        }
        let trimmedPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            throw PiTaskError.invalidInput("Repository path cannot be empty.")
        }
        let expandedPath = URL(fileURLWithPath: (trimmedPath as NSString).expandingTildeInPath).standardizedFileURL.path
        let repoName = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? repoSlug

        let repo = RepositoryDefinition(
            slug: repoSlug,
            name: repoName,
            path: expandedPath,
            defaultOpenerId: defaultOpenerId
        )
        project.repositories.append(repo)
        project.repositories.sort { $0.slug < $1.slug }
        project.updatedAt = ISO8601Clock.nowString(date: now)
        try CanonicalJSON.atomicWrite(project, to: fileURL(forSlug: project.slug))
        return project
    }

    /// A missing opener argument preserves it. Passing .some(nil) clears the override.
    @discardableResult
    public func updateRepository(
        in identifier: String, repoIdentifier: String, name: String? = nil,
        defaultOpenerId: String?? = nil, now: Date = Date()
    ) throws -> ProjectDefinition {
        var project = try require(identifier)
        guard let index = project.repositories.firstIndex(where: {
            $0.id == repoIdentifier || $0.slug == repoIdentifier.lowercased()
        }) else {
            throw PiTaskError.notFound("Repository '\(repoIdentifier)' not found in project '\(project.slug)'.")
        }
        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw PiTaskError.invalidInput("Repository name cannot be empty.") }
            project.repositories[index].name = trimmed
        }
        if let defaultOpenerId { project.repositories[index].defaultOpenerId = defaultOpenerId }
        project.updatedAt = ISO8601Clock.nowString(date: now)
        try CanonicalJSON.atomicWrite(project, to: fileURL(forSlug: project.slug))
        return project
    }

    @discardableResult
    public func removeRepository(
        from identifier: String,
        repoIdentifier: String,
        now: Date = Date()
    ) throws -> ProjectDefinition {
        var project = try require(identifier)
        let beforeCount = project.repositories.count
        project.repositories.removeAll { $0.slug == repoIdentifier.lowercased() || $0.id == repoIdentifier }
        guard project.repositories.count < beforeCount else {
            throw PiTaskError.notFound("Repository '\(repoIdentifier)' not found in project '\(project.slug)'.")
        }
        project.updatedAt = ISO8601Clock.nowString(date: now)
        try CanonicalJSON.atomicWrite(project, to: fileURL(forSlug: project.slug))
        return project
    }

    /// Returns a flattened repository catalog across all (or one specified) projects.
    public func listRepositories(projectRef: String? = nil, includeArchived: Bool = false) throws -> [ProjectRepositoryCatalogItem] {
        let projects: [ProjectDefinition]
        if let ref = projectRef?.trimmingCharacters(in: .whitespacesAndNewlines), !ref.isEmpty {
            let one = try resolveProject(ref, includeArchived: true)
            projects = [one]
        } else {
            projects = try list(includeArchived: includeArchived)
        }
        let fm = FileManager.default
        return projects.flatMap { project in
            project.repositories.map { repo in
                ProjectRepositoryCatalogItem(
                    projectId: project.id,
                    projectSlug: project.slug,
                    projectName: project.name,
                    projectArchived: project.archived,
                    repoId: repo.id,
                    slug: repo.slug,
                    name: repo.name,
                    path: repo.path,
                    exists: fm.fileExists(atPath: repo.path)
                )
            }
        }
    }
}

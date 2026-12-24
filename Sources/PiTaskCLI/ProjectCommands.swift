import Foundation
import PiTaskCore

enum ProjectCommands {
    // MARK: - Project Commands

    static func handle(_ parsed: ParsedArgs, env: PiTaskEnvironment) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")

        switch sub {
        case "list":
            let projects = try env.projects.list(includeArchived: parsed.hasFlag("all") || parsed.hasFlag("include-archived"))
            if parsed.jsonOutput {
                try CLIOutput.printJSON(projects)
            } else if projects.isEmpty {
                print("No projects registered.")
            } else {
                for p in projects {
                    let archivedTag = p.archived ? " [archived]" : ""
                    print("\(p.slug)\t\(p.name)\t(\(p.repositories.count) repos)\(archivedTag)")
                }
            }

        case "repos":
            let repos = try env.projects.listRepositories(
                projectRef: parsed.option("project"),
                includeArchived: parsed.hasFlag("all") || parsed.hasFlag("include-archived")
            )
            if parsed.jsonOutput {
                try CLIOutput.printJSON(repos)
            } else if repos.isEmpty {
                print("No repositories registered.")
            } else {
                for r in repos {
                    let statusTag = r.exists ? "" : " [missing]"
                    print("\(r.projectSlug)/\(r.slug)\t\(r.projectId)\t\(r.repoId)\t\(r.path)\(statusTag)")
                }
            }

        case "index", "search":
            let items = try sub == "index" ? env.projects.projectIndex()
                : env.projects.searchProjects(parsed.requirePositional(2, label: "query"))
            if parsed.jsonOutput { return try CLIOutput.printJSON(items) }
            for item in items {
                let aliases = item.aliases.joined(separator: ", ")
                print("\(item.slug)\t\(item.name)\t\(item.repositoryCount) repos\t\(aliases)\t\(item.matchReason ?? "")")
            }

        case "context":
            let context = try env.projectContext(parsed.requirePositional(2, label: "ref"))
            if parsed.jsonOutput { return try CLIOutput.printJSON(context) }
            print("# \(context.name) (`\(context.slug)`)\n\n\(context.description)")
            if !context.aliases.isEmpty { print("Aliases: \(context.aliases.joined(separator: ", "))") }
            if !context.stewardTasks.isEmpty {
                print("\n## Project Stewards (\(context.stewardTasks.count))")
                for st in context.stewardTasks {
                    let roleNote = st.isPrimaryProject ? "" : " (secondary)"
                    print("- \(st.id) [\(st.status.rawValue)] \(st.title)\(roleNote)")
                }
            }
            print("\n## Repositories (\(context.repositories.count))")
            for repo in context.repositories {
                print("- \(repo.name) (`\(repo.slug)`): `\(repo.path)`\(repo.exists ? "" : " **unavailable**")")
                if let guide = repo.agentsPath { print("  - Read `\(guide)` before working here.") }
            }
            if !context.externalRefs.isEmpty { print("\n## External references") }
            for (key, value) in context.externalRefs.sorted(by: { $0.key < $1.key }) {
                print("- \(key): `\(value)`")
            }

        case "path":
            let result = try env.projects.projectPath(parsed.requirePositional(2, label: "project[/repository]"))
            if parsed.jsonOutput { return try CLIOutput.printJSON(result) }
            print(result.path)

        case "show":
            let id = try parsed.requirePositional(2, label: "ref")
            let project = try env.projects.resolveProject(id, includeArchived: true)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(project)
            } else {
                print("Project: \(project.name) (\(project.slug)) [\(project.id)]")
                if !project.description.isEmpty { print("  Description: \(project.description)") }
                if let ws = project.workspacePath { print("  Workspace:   \(ws)") }
                print("  Repositories (\(project.repositories.count)):")
                for repo in project.repositories {
                    print("    - \(repo.slug) (\(repo.name)): \(repo.path)")
                }
            }

        case "add":
            let slug = try parsed.requirePositional(2, label: "slug")
            let name = parsed.option("name") ?? slug
            let description = parsed.option("description") ?? ""
            let workspace = parsed.option("workspace")
            let tags = parsed.optionList("tag")
            let project = try env.projects.create(
                slug: slug,
                name: name,
                description: description,
                workspacePath: workspace,
                tags: tags,
                aliases: parsed.options["alias"],
                externalRefs: try parsed.options["external-ref"].map(ProjectStore.parseExternalRefs)
            )
            notifyProjectChanged(env: env, action: "created", project: project)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(project)
            } else {
                print("Created project '\(project.slug)' (\(project.id))")
            }

        case "update":
            let id = try parsed.requirePositional(2, label: "project-slug-or-id")
            let project = try env.projects.update(
                id,
                name: parsed.option("name"),
                description: parsed.option("description"),
                workspacePath: parsed.option("workspace").map { Optional($0) },
                tags: parsed.optionList("tag").isEmpty ? nil : parsed.optionList("tag"),
                aliases: parsed.options["alias"],
                externalRefs: try parsed.options["external-ref"].map(ProjectStore.parseExternalRefs)
            )
            notifyProjectChanged(env: env, action: "updated", project: project)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(project)
            } else {
                print("Updated project '\(project.slug)'")
            }

        case "archive":
            let id = try parsed.requirePositional(2, label: "project-slug-or-id")
            let project = try env.projects.update(id, archived: true)
            notifyProjectChanged(env: env, action: "archived", project: project)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(project)
            } else {
                print("Archived project '\(project.slug)'")
            }

        case "repo":
            let action = try parsed.requirePositional(2, label: "add|remove")
            let projectId = try parsed.requirePositional(3, label: "project-slug")
            switch action {
            case "add":
                let repoSlug = try parsed.requireOption("slug")
                let repoPath = try parsed.requireOption("path")
                let project = try env.projects.addRepository(
                    to: projectId,
                    slug: repoSlug,
                    name: parsed.option("name"),
                    path: repoPath,
                    defaultOpenerId: parsed.option("opener")
                )
                notifyProjectChanged(env: env, action: "repo_added", project: project)
                if parsed.jsonOutput {
                    try CLIOutput.printJSON(project)
                } else {
                    print("Added repository '\(repoSlug)' to project '\(project.slug)'")
                }
            case "remove":
                let repoSlug = try parsed.requirePositional(4, label: "repo-slug")
                let project = try env.projects.removeRepository(from: projectId, repoIdentifier: repoSlug)
                notifyProjectChanged(env: env, action: "repo_removed", project: project)
                if parsed.jsonOutput {
                    try CLIOutput.printJSON(project)
                } else {
                    print("Removed repository '\(repoSlug)' from project '\(project.slug)'")
                }
            default:
                throw PiTaskError.invalidInput("Unknown `project repo` action '\(action)'. Expected add or remove.")
            }

        default:
            throw PiTaskError.invalidInput("Unknown `project` subcommand '\(sub)'.")
        }
    }

    private static func notifyProjectChanged(env: PiTaskEnvironment, action: String, project: ProjectDefinition) {
        UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "project_updated")
        let dispatcher = HookDispatcher(paths: env.paths)
        dispatcher.dispatch(
            event: "project.updated",
            projectId: project.id,
            payload: [
                "action": .string(action),
                "project_id": .string(project.id),
                "project_slug": .string(project.slug),
                "project_name": .string(project.name),
                "archived": .bool(project.archived),
                "repository_count": .number(Double(project.repositories.count)),
            ]
        )
    }
}

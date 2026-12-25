import AppKit
import Foundation
import PiTaskCore
import PiTaskDesignSystem

extension PiTaskAppState {
    // MARK: - Code Workspace (Multi-Repo Scan, Openers & Repo Management)

    public var abnormalRepoCount: Int {
        repoScanItems.filter { $0.status.isAbnormal }.count
    }

    public func findProjectAndRepo(byRepoID repoID: String) -> (project: ProjectDefinition, repo: RepositoryDefinition)? {
        for proj in projects {
            if let repo = proj.repositories.first(where: { $0.id == repoID }) {
                return (proj, repo)
            }
        }
        return nil
    }

    public func scanAllRepositories(fetchRemote: Bool = false) async {
        guard !isScanningRepos else { return }
        isScanningRepos = true
        defer { isScanningRepos = false }

        let pairs: [(ProjectDefinition, RepositoryDefinition)] = projects.flatMap { p in
            p.repositories.map { (p, $0) }
        }
        let gitService = self.git
        let results: [RepoScanItem] = await withTaskGroup(of: RepoScanItem?.self) { group in
            for (proj, repo) in pairs {
                group.addTask {
                    if fetchRemote {
                        _ = try? await gitService.fetch(repoPath: repo.path)
                    }
                    guard let status = try? await gitService.status(repoPath: repo.path) else {
                        return nil
                    }
                    return RepoScanItem(
                        projectId: proj.id,
                        projectSlug: proj.slug,
                        projectName: proj.name,
                        repositoryId: repo.id,
                        repositorySlug: repo.slug,
                        repositoryName: repo.name,
                        path: repo.path,
                        status: status
                    )
                }
            }
            var items: [RepoScanItem] = []
            for await item in group {
                if let item { items.append(item) }
            }
            return items
        }
        repoScanItems = results.sorted { ($0.projectSlug, $0.repositorySlug) < ($1.projectSlug, $1.repositorySlug) }
    }

    public func gitService() -> GitService {
        git
    }

    public func updateRepositoryScanStatus(project: ProjectDefinition, repository: RepositoryDefinition, status: GitStatusReport) {
        updateRepositoryScanStatus(repoID: repository.id, status: status)
    }

    public func updateRepositoryScanStatus(repoID: String, status: GitStatusReport) {
        if let idx = repoScanItems.firstIndex(where: { $0.repositoryId == repoID }) {
            repoScanItems[idx].status = status
        } else if let found = findProjectAndRepo(byRepoID: repoID) {
            repoScanItems.append(RepoScanItem(
                projectId: found.project.id,
                projectSlug: found.project.slug,
                projectName: found.project.name,
                repositoryId: found.repo.id,
                repositorySlug: found.repo.slug,
                repositoryName: found.repo.name,
                path: found.repo.path,
                status: status
            ))
        }
    }

    public func recordRepoWindowUsage(repo: RepositoryDefinition, project: ProjectDefinition) {
        do {
            try env.recordRepositoryUsage(repoId: repo.id, projectId: project.id)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func copyToClipboard(_ text: String, label: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    public func openRepository(_ repo: RepositoryDefinition, project: ProjectDefinition, openerId: String? = nil) {
        let chosenID = (openerId?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? repo.defaultOpenerId
            ?? config.defaultOpenerId
        guard let opener = config.openers.first(where: { $0.id == chosenID }) ?? config.openers.first else {
            errorBanner = L10n.t("未找到可用的外部编辑器 Opener", "No external editor opener configured")
            return
        }
        guard opener.isAvailableOnCurrentMac() else {
            errorBanner = L10n.t(
                "本机未安装「\(opener.name)」，请在 Opener 设置中重新探测或更换默认编辑器。",
                "\"\(opener.name)\" is not installed on this Mac. Re-detect or pick another default editor in Opener Settings."
            )
            return
        }
        guard let bin = ShellEnvironmentResolver.shared.resolveExecutable(opener.command) else {
            errorBanner = L10n.t("找不到外部命令：\(opener.command)", "External command not found: \(opener.command)")
            return
        }
        let args = opener.args.map {
            $0.replacingOccurrences(of: "{{path}}", with: repo.path)
                .replacingOccurrences(of: "{path}", with: repo.path)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = args
        proc.environment = ShellEnvironmentResolver.shared.childEnvironment()
        do {
            try proc.run()
            recordRepoWindowUsage(repo: repo, project: project)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func openRepositoryInTerminal(_ repo: RepositoryDefinition, project: ProjectDefinition) {
        openRepository(repo, project: project, openerId: config.defaultTerminalOpenerId)
    }

    /// Opens an arbitrary local file or directory with the chosen (or global default) Opener.
    public func openLocalPathWithOpener(_ path: String, openerId: String? = nil) {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: standardized) else {
            showInfoNotice(L10n.t("路径不存在：\(URL(fileURLWithPath: standardized).lastPathComponent)", "Path does not exist: \(URL(fileURLWithPath: standardized).lastPathComponent)"))
            return
        }
        let chosenID = (openerId?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? config.defaultOpenerId
        guard let opener = config.openers.first(where: { $0.id == chosenID }) ?? config.openers.first,
              opener.isAvailableOnCurrentMac(),
              let bin = ShellEnvironmentResolver.shared.resolveExecutable(opener.command)
        else {
            NSWorkspace.shared.open(URL(fileURLWithPath: standardized))
            return
        }
        let args = opener.args.map {
            $0.replacingOccurrences(of: "{{path}}", with: standardized)
                .replacingOccurrences(of: "{path}", with: standardized)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = args
        proc.environment = ShellEnvironmentResolver.shared.childEnvironment()
        do {
            try proc.run()
        } catch {
            NSWorkspace.shared.open(URL(fileURLWithPath: standardized))
        }
    }

    /// Opens a local file with macOS Preview.app (falling back to the system default app if unavailable).
    public func openLocalPathInPreviewApp(_ path: String) {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: standardized) else {
            showInfoNotice(L10n.t("路径不存在：\(URL(fileURLWithPath: standardized).lastPathComponent)", "Path does not exist: \(URL(fileURLWithPath: standardized).lastPathComponent)"))
            return
        }
        let fileURL = URL(fileURLWithPath: standardized)
        let previewURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview")
            ?? URL(fileURLWithPath: "/System/Applications/Preview.app")
        if FileManager.default.fileExists(atPath: previewURL.path) {
            let cfg = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([fileURL], withApplicationAt: previewURL, configuration: cfg) { _, error in
                if error != nil {
                    DispatchQueue.main.async {
                        NSWorkspace.shared.open(fileURL)
                    }
                }
            }
        } else {
            NSWorkspace.shared.open(fileURL)
        }
    }

    /// Reveals a file in Finder (or opens a directory directly in Finder).
    public func revealLocalPathInFinder(_ path: String, openDirectoryDirectly: Bool = false) {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized, isDirectory: &isDir) else {
            showInfoNotice(L10n.t("路径不存在：\(URL(fileURLWithPath: standardized).lastPathComponent)", "Path does not exist: \(URL(fileURLWithPath: standardized).lastPathComponent)"))
            return
        }
        let url = URL(fileURLWithPath: standardized)
        if openDirectoryDirectly && isDir.boolValue {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    /// Copies a path (optionally with `:line`) or URL to the pasteboard with a brief confirmation toast.
    public func copyLinkTarget(_ text: String, label: String? = nil) {
        copyToClipboard(text, label: label)
        let display = label ?? URL(fileURLWithPath: text).lastPathComponent
        showInfoNotice(L10n.t("已复制：\(display)", "Copied: \(display)"), durationSeconds: 2.5)
    }

    /// Finds the bound repository containing `path`, if any.
    public func boundRepositoryLocation(for path: String) -> (repo: RepositoryDefinition, relativePath: String)? {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        for project in projects {
            for repo in project.repositories {
                let repoRoot = URL(fileURLWithPath: repo.path).standardizedFileURL.path
                let prefix = repoRoot.hasSuffix("/") ? repoRoot : repoRoot + "/"
                if standardized.hasPrefix(prefix) {
                    return (repo, String(standardized.dropFirst(prefix.count)))
                }
            }
        }
        return nil
    }

    public func redetectInstalledOpeners() {
        config.reconcileInstalledOpeners()
        try? config.save(to: env.paths)
    }

    public func setGlobalDefaultOpener(_ openerId: String) {
        if let opener = config.openers.first(where: { $0.id == openerId }), opener.mode == .terminal {
            config.defaultTerminalOpenerId = openerId
        } else {
            config.defaultOpenerId = openerId
        }
        try? config.save(to: env.paths)
    }

    public func setGlobalDefaultEditorOpener(_ openerId: String) {
        config.defaultOpenerId = openerId
        try? config.save(to: env.paths)
    }

    public func setGlobalDefaultTerminalOpener(_ openerId: String) {
        config.defaultTerminalOpenerId = openerId
        try? config.save(to: env.paths)
    }

    public func setRepositoryDefaultOpener(projectRef: String, repoID: String, openerID: String?) {
        do {
            try env.projects.updateRepository(in: projectRef, repoIdentifier: repoID, defaultOpenerId: .some(openerID))
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func saveOpener(_ opener: OpenerDefinition) {
        if let idx = config.openers.firstIndex(where: { $0.id == opener.id }) {
            config.openers[idx] = opener
        } else {
            config.openers.append(opener)
        }
        try? config.save(to: env.paths)
    }

    public func removeOpener(id: String) {
        config.openers.removeAll { $0.id == id }
        if config.defaultOpenerId == id {
            config.defaultOpenerId = config.openers.first(where: { $0.mode == .gui })?.id
                ?? config.openers.first?.id
                ?? "finder"
        }
        if config.defaultTerminalOpenerId == id {
            config.defaultTerminalOpenerId = config.openers.first(where: { $0.mode == .terminal })?.id
                ?? "terminal"
        }
        try? config.save(to: env.paths)
    }

    @discardableResult
    public func addProjectRepository(projectRef: String, path: String, name: String?, slug: String?) -> RepositoryDefinition? {
        do {
            let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
            let dirName = URL(fileURLWithPath: trimmedPath).lastPathComponent
            let cleanSlug = (slug?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? dirName.lowercased().replacingOccurrences(of: " ", with: "-").filter { "abcdefghijklmnopqrstuvwxyz0123456789-_".contains($0) }
            let resolvedSlug = cleanSlug.isEmpty ? "repo-\(Int.random(in: 100...999))" : cleanSlug
            let resolvedName = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? dirName
            let updated = try env.projects.addRepository(to: projectRef, slug: resolvedSlug, name: resolvedName, path: trimmedPath)
            hooks.dispatch(event: "project.updated", projectId: updated.id, payload: [
                "action": .string("repo_added"),
                "project_id": .string(updated.id),
                "project_slug": .string(updated.slug),
                "repository_count": .number(Double(updated.repositories.count)),
            ])
            reloadAll()
            return updated.repositories.first { $0.slug == resolvedSlug.lowercased() }
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func removeProjectRepository(projectRef: String, repoRef: String) {
        do {
            let updated = try env.projects.removeRepository(from: projectRef, repoIdentifier: repoRef)
            hooks.dispatch(event: "project.updated", projectId: updated.id, payload: [
                "action": .string("repo_removed"),
                "project_id": .string(updated.id),
                "project_slug": .string(updated.slug),
                "repository_count": .number(Double(updated.repositories.count)),
            ])
            repoScanItems.removeAll { $0.repositoryId == repoRef || $0.repositorySlug == repoRef }
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func renameProjectRepository(projectRef: String, repoID: String, newName: String) {
        do {
            try env.projects.updateRepository(in: projectRef, repoIdentifier: repoID, name: newName)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }
}

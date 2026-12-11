import Foundation

public enum TaskValidation {
    public static func requireText(_ value: String, label: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PiTaskError.invalidInput("Missing required \(label).")
        }
        return trimmed
    }
}

public enum GitOperationKind: String, Codable, Sendable, Equatable {
    case rebase
    case merge
    case cherryPick = "cherry-pick"
    case revert
    case sequencer
}

public struct GitFileChange: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(code):\(path)" }
    public var code: String
    public var path: String
    public var originalPath: String?
    public var staged: Bool
    public var unstaged: Bool
    public var untracked: Bool

    public init(
        code: String,
        path: String,
        originalPath: String? = nil,
        staged: Bool,
        unstaged: Bool,
        untracked: Bool
    ) {
        self.code = code
        self.path = path
        self.originalPath = originalPath
        self.staged = staged
        self.unstaged = unstaged
        self.untracked = untracked
    }

    enum CodingKeys: String, CodingKey {
        case code
        case path
        case originalPath = "original_path"
        case staged
        case unstaged
        case untracked
    }
}

public struct GitCommitSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { hash }
    public var hash: String
    public var authoredAt: String
    public var author: String
    public var subject: String

    public init(hash: String, authoredAt: String, author: String, subject: String) {
        self.hash = hash
        self.authoredAt = authoredAt
        self.author = author
        self.subject = subject
    }

    enum CodingKeys: String, CodingKey {
        case hash
        case authoredAt = "authored_at"
        case author
        case subject
    }
}

public struct GitCommitGraphEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String { hash }
    public var hash: String
    public var shortHash: String
    public var parentHashes: [String]
    public var refs: [String]
    public var author: String
    public var authoredAt: String
    public var subject: String

    public init(
        hash: String,
        shortHash: String,
        parentHashes: [String],
        refs: [String],
        author: String,
        authoredAt: String,
        subject: String
    ) {
        self.hash = hash
        self.shortHash = shortHash
        self.parentHashes = parentHashes
        self.refs = refs
        self.author = author
        self.authoredAt = authoredAt
        self.subject = subject
    }

    enum CodingKeys: String, CodingKey {
        case hash
        case shortHash = "short_hash"
        case parentHashes = "parent_hashes"
        case refs
        case author
        case authoredAt = "authored_at"
        case subject
    }
}

public struct GitBranchInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var isCurrent: Bool
    public var upstream: String?
    public var commitHash: String

    public init(name: String, isCurrent: Bool, upstream: String? = nil, commitHash: String) {
        self.name = name
        self.isCurrent = isCurrent
        self.upstream = upstream
        self.commitHash = commitHash
    }

    enum CodingKeys: String, CodingKey {
        case name
        case isCurrent = "is_current"
        case upstream
        case commitHash = "commit_hash"
    }
}

public struct GitStatusReport: Codable, Sendable, Equatable {
    public var isGitRepo: Bool
    public var path: String
    public var branch: String?
    public var oid: String?
    public var upstream: String?
    public var ahead: Int
    public var behind: Int
    public var detached: Bool
    public var dirty: Bool
    public var operation: GitOperationKind?
    public var changes: [GitFileChange]
    public var recentCommits: [GitCommitSummary]
    public var unpushedCommits: [GitCommitSummary]
    public var remoteCommits: [GitCommitSummary]

    public init(
        isGitRepo: Bool,
        path: String,
        branch: String? = nil,
        oid: String? = nil,
        upstream: String? = nil,
        ahead: Int = 0,
        behind: Int = 0,
        detached: Bool = false,
        dirty: Bool = false,
        operation: GitOperationKind? = nil,
        changes: [GitFileChange] = [],
        recentCommits: [GitCommitSummary] = [],
        unpushedCommits: [GitCommitSummary] = [],
        remoteCommits: [GitCommitSummary] = []
    ) {
        self.isGitRepo = isGitRepo
        self.path = path
        self.branch = branch
        self.oid = oid
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
        self.detached = detached
        self.dirty = dirty
        self.operation = operation
        self.changes = changes
        self.recentCommits = recentCommits
        self.unpushedCommits = unpushedCommits
        self.remoteCommits = remoteCommits
    }

    public var isAbnormal: Bool {
        !isGitRepo || dirty || ahead > 0 || behind > 0 || detached || operation != nil
    }

    enum CodingKeys: String, CodingKey {
        case isGitRepo = "is_git_repo"
        case path
        case branch
        case oid
        case upstream
        case ahead
        case behind
        case detached
        case dirty
        case operation
        case changes
        case recentCommits = "recent_commits"
        case unpushedCommits = "unpushed_commits"
        case remoteCommits = "remote_commits"
    }
}

public struct RepoScanItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { repositoryId }
    public var projectId: String
    public var projectSlug: String
    public var projectName: String
    public var repositoryId: String
    public var repositorySlug: String
    public var repositoryName: String
    public var path: String
    public var status: GitStatusReport

    public init(
        projectId: String,
        projectSlug: String,
        projectName: String,
        repositoryId: String,
        repositorySlug: String,
        repositoryName: String,
        path: String,
        status: GitStatusReport
    ) {
        self.projectId = projectId
        self.projectSlug = projectSlug
        self.projectName = projectName
        self.repositoryId = repositoryId
        self.repositorySlug = repositorySlug
        self.repositoryName = repositoryName
        self.path = path
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case projectId = "project_id"
        case projectSlug = "project_slug"
        case projectName = "project_name"
        case repositoryId = "repository_id"
        case repositorySlug = "repository_slug"
        case repositoryName = "repository_name"
        case path
        case status
    }
}

public struct GitSearchMatch: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(path):\(lineNumber):\(lineText.prefix(24))" }
    public var path: String
    public var lineNumber: Int
    public var lineText: String

    public init(path: String, lineNumber: Int, lineText: String) {
        self.path = path
        self.lineNumber = lineNumber
        self.lineText = lineText
    }

    enum CodingKeys: String, CodingKey {
        case path
        case lineNumber = "line_number"
        case lineText = "line_text"
    }
}

public struct RepoUsageRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String { repoId }
    public var repoId: String
    public var projectId: String
    public var openCount: Int
    public var lastOpenedAt: String

    public init(repoId: String, projectId: String, openCount: Int, lastOpenedAt: String) {
        self.repoId = repoId
        self.projectId = projectId
        self.openCount = openCount
        self.lastOpenedAt = lastOpenedAt
    }

    enum CodingKeys: String, CodingKey {
        case repoId = "repo_id"
        case projectId = "project_id"
        case openCount = "open_count"
        case lastOpenedAt = "last_opened_at"
    }
}

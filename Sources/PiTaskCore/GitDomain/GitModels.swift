import Foundation

public struct GitChangedFile: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(staged ? "S" : "U"):\(path)" }
    public var path: String
    public var statusCode: String
    public var staged: Bool
    public var untracked: Bool

    public init(path: String, statusCode: String, staged: Bool, untracked: Bool = false) {
        self.path = path
        self.statusCode = statusCode
        self.staged = staged
        self.untracked = untracked
    }
}

public struct RepoGitStatus: Codable, Sendable, Equatable {
    public var repoPath: String
    public var isGitRepo: Bool
    public var branch: String
    public var ahead: Int
    public var behind: Int
    public var changedFiles: [GitChangedFile]

    public var dirtyCount: Int {
        Set(changedFiles.map(\.path)).count
    }

    public init(
        repoPath: String,
        isGitRepo: Bool,
        branch: String = "",
        ahead: Int = 0,
        behind: Int = 0,
        changedFiles: [GitChangedFile] = []
    ) {
        self.repoPath = repoPath
        self.isGitRepo = isGitRepo
        self.branch = branch
        self.ahead = ahead
        self.behind = behind
        self.changedFiles = changedFiles
    }
}

public struct FullFileDiffPayload: Codable, Sendable, Equatable {
    public var path: String
    public var originalContent: String
    public var modifiedContent: String
    public var isBinary: Bool

    public init(path: String, originalContent: String, modifiedContent: String, isBinary: Bool = false) {
        self.path = path
        self.originalContent = originalContent
        self.modifiedContent = modifiedContent
        self.isBinary = isBinary
    }
}

public struct GitCommitSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { hash }
    public var hash: String
    public var shortHash: String
    public var author: String
    public var date: String
    public var subject: String

    public init(hash: String, shortHash: String, author: String, date: String, subject: String) {
        self.hash = hash
        self.shortHash = shortHash
        self.author = author
        self.date = date
        self.subject = subject
    }
}

public struct RepoFileNode: Sendable, Equatable, Identifiable {
    public var id: String { relativePath }
    public var name: String
    public var relativePath: String
    public var isDirectory: Bool
    public var children: [RepoFileNode]?

    public init(name: String, relativePath: String, isDirectory: Bool, children: [RepoFileNode]? = nil) {
        self.name = name
        self.relativePath = relativePath
        self.isDirectory = isDirectory
        self.children = children
    }
}

public struct CodeSearchMatch: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(path):\(line):\(column)" }
    public var path: String
    public var line: Int
    public var column: Int
    public var snippet: String

    public init(path: String, line: Int, column: Int, snippet: String) {
        self.path = path
        self.line = line
        self.column = column
        self.snippet = snippet
    }
}

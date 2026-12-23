import Foundation

// MARK: - Structured Refs & Commit Graph

public enum GitCommitRefType: String, Codable, Sendable, Equatable {
    case local
    case remote
    case tag
    case head
}

public struct GitCommitRef: Codable, Sendable, Equatable, Hashable {
    public var name: String
    public var type: GitCommitRefType
    public var isCurrent: Bool

    public init(name: String, type: GitCommitRefType, isCurrent: Bool = false) {
        self.name = name
        self.type = type
        self.isCurrent = isCurrent
    }
}

public struct GitGraphCommit: Codable, Sendable, Equatable, Identifiable {
    public var id: String { hash }
    public var hash: String
    public var shortHash: String
    public var parentHashes: [String]
    public var refs: [GitCommitRef]
    public var author: String
    public var authoredAt: String
    public var subject: String
    public var unpulled: Bool

    public init(
        hash: String,
        shortHash: String,
        parentHashes: [String],
        refs: [GitCommitRef],
        author: String,
        authoredAt: String,
        subject: String,
        unpulled: Bool = false
    ) {
        self.hash = hash
        self.shortHash = shortHash
        self.parentHashes = parentHashes
        self.refs = refs
        self.author = author
        self.authoredAt = authoredAt
        self.subject = subject
        self.unpulled = unpulled
    }
}

public struct GitCommitGraphPage: Sendable, Equatable {
    public var commits: [GitGraphCommit]
    public var hasMore: Bool
    public var localBranches: [String]
    public var remoteBranches: [String]
    public var unpulledCount: Int

    public init(
        commits: [GitGraphCommit],
        hasMore: Bool,
        localBranches: [String],
        remoteBranches: [String],
        unpulledCount: Int
    ) {
        self.commits = commits
        self.hasMore = hasMore
        self.localBranches = localBranches
        self.remoteBranches = remoteBranches
        self.unpulledCount = unpulledCount
    }
}

// MARK: - Commit Graph Lane Layout (Direct Swift port of commit-graph-layout.js)

public struct CommitGraphLine: Sendable, Equatable {
    public let from: Int
    public let to: Int
    public let color: Int
    public let dim: Bool
}

public struct CommitGraphRowLayout: Sendable, Equatable {
    public let hash: String
    public let column: Int
    public let color: Int
    public let top: [CommitGraphLine]
    public let bottom: [CommitGraphLine]
    public let isMerge: Bool
    public let isTip: Bool
    public let dim: Bool
}

public struct CommitGraphLayoutResult: Sendable, Equatable {
    public let rows: [CommitGraphRowLayout]
    public let width: Int

    public init(rows: [CommitGraphRowLayout], width: Int) {
        self.rows = rows
        self.width = width
    }

    public static let laneColors = 8
    private static let mainBranches: Set<String> = ["master", "main", "develop", "dev"]

    public static func compute(for commits: [GitGraphCommit]) -> CommitGraphLayoutResult {
        guard !commits.isEmpty else {
            return CommitGraphLayoutResult(rows: [], width: 0)
        }

        var byHash: [String: GitGraphCommit] = [:]
        byHash.reserveCapacity(commits.count)
        for commit in commits {
            byHash[commit.hash] = commit
        }

        let currentName = commits
            .flatMap(\.refs)
            .first(where: \.isCurrent)?
            .name

        func shortName(_ name: String) -> String {
            if let slash = name.firstIndex(of: "/") {
                return String(name[name.index(after: slash)...])
            }
            return name
        }

        func tipRank(_ commit: GitGraphCommit) -> Int {
            var rank = 2
            for ref in commit.refs {
                guard ref.type == .local || ref.type == .remote else { continue }
                let normalized = ref.type == .remote ? shortName(ref.name) : ref.name
                if ref.isCurrent || normalized == currentName {
                    return 0
                }
                if mainBranches.contains(normalized) {
                    rank = 1
                }
            }
            return rank
        }

        var chains: [String: Int] = [:]
        var nextChain = 0
        func claim(_ tip: GitGraphCommit) {
            guard chains[tip.hash] == nil else { return }
            let id = nextChain
            nextChain += 1
            var current: GitGraphCommit? = tip
            while let c = current, chains[c.hash] == nil {
                chains[c.hash] = id
                if let firstParent = c.parentHashes.first {
                    current = byHash[firstParent]
                } else {
                    current = nil
                }
            }
        }

        let rankedTips = commits.filter { tipRank($0) < 2 }
        for rank in [0, 1] {
            for tip in rankedTips where tipRank(tip) == rank {
                claim(tip)
            }
        }
        for commit in commits {
            claim(commit)
        }

        func chainOf(_ hash: String) -> Int {
            if let existing = chains[hash] { return existing }
            let id = nextChain
            nextChain += 1
            chains[hash] = id
            return id
        }

        func colorOf(_ hash: String) -> Int {
            chainOf(hash) % laneColors
        }

        struct Lane {
            var hash: String
            var color: Int
            var chain: Int
            var dim: Bool
            var firstParent: Bool
        }

        var lanes: [Lane?] = []
        var rows: [CommitGraphRowLayout] = []
        rows.reserveCapacity(commits.count)
        var maxWidth = 0

        func freeLane() -> Int {
            if let idx = lanes.firstIndex(where: { $0 == nil }) {
                return idx
            }
            lanes.append(nil)
            return lanes.count - 1
        }

        for commit in commits {
            let dim = commit.unpulled
            let chain = chainOf(commit.hash)
            let color = colorOf(commit.hash)
            var top: [CommitGraphLine] = []

            var column = lanes.firstIndex { $0?.hash == commit.hash && $0?.chain == chain && $0?.firstParent == true }
            if column == nil {
                column = lanes.firstIndex { $0?.hash == commit.hash && $0?.chain == chain }
            }
            if column == nil {
                column = lanes.firstIndex { $0?.hash == commit.hash }
            }
            let isTip = (column == nil)
            let resolvedCol = column ?? freeLane()
            while lanes.count <= resolvedCol {
                lanes.append(nil)
            }

            for index in 0..<lanes.count {
                guard let lane = lanes[index] else { continue }
                if lane.hash == commit.hash {
                    top.append(CommitGraphLine(from: index, to: resolvedCol, color: lane.color, dim: lane.dim))
                    lanes[index] = nil
                } else {
                    top.append(CommitGraphLine(from: index, to: index, color: lane.color, dim: lane.dim))
                }
            }

            var bottom: [CommitGraphLine] = []
            var started = Set<Int>()

            func openLane(parent: String, laneIndex: Int, laneColor: Int, laneChain: Int, firstParent: Bool) {
                while lanes.count <= laneIndex {
                    lanes.append(nil)
                }
                lanes[laneIndex] = Lane(hash: parent, color: laneColor, chain: laneChain, dim: dim, firstParent: firstParent)
                started.insert(laneIndex)
                bottom.append(CommitGraphLine(from: resolvedCol, to: laneIndex, color: laneColor, dim: dim))
            }

            func joinLane(index: Int) {
                if !dim, var existing = lanes[index] {
                    existing.dim = false
                    lanes[index] = existing
                }
                if let existing = lanes[index] {
                    bottom.append(CommitGraphLine(from: resolvedCol, to: index, color: existing.color, dim: dim))
                }
            }

            for (order, parent) in commit.parentHashes.enumerated() {
                let existing = lanes.firstIndex { $0?.hash == parent }
                if order == 0 {
                    if let existing, chainOf(parent) != chain {
                        joinLane(index: existing)
                    } else {
                        openLane(parent: parent, laneIndex: resolvedCol, laneColor: color, laneChain: chain, firstParent: true)
                    }
                } else if let existing {
                    joinLane(index: existing)
                } else {
                    let nextFree = freeLane()
                    openLane(parent: parent, laneIndex: nextFree, laneColor: colorOf(parent), laneChain: chainOf(parent), firstParent: false)
                }
            }

            for (index, lane) in lanes.enumerated() {
                if let lane, !started.contains(index) {
                    bottom.append(CommitGraphLine(from: index, to: index, color: lane.color, dim: lane.dim))
                }
            }

            while let last = lanes.last, last == nil {
                lanes.removeLast()
            }

            var rowMax = resolvedCol
            for line in top {
                rowMax = max(rowMax, line.from, line.to)
            }
            for line in bottom {
                rowMax = max(rowMax, line.from, line.to)
            }
            maxWidth = max(maxWidth, rowMax + 1)

            rows.append(
                CommitGraphRowLayout(
                    hash: commit.hash,
                    column: resolvedCol,
                    color: color,
                    top: top,
                    bottom: bottom,
                    isMerge: commit.parentHashes.count > 1,
                    isTip: isTip,
                    dim: dim
                )
            )
        }

        return CommitGraphLayoutResult(rows: rows, width: maxWidth)
    }
}

// MARK: - Commit Detail, Diff Files & File Pairs

public struct GitDiffFileEntry: Sendable, Equatable, Identifiable, Hashable {
    public var id: String { "\(state):\(path)" }
    public var path: String
    public var originalPath: String?
    public var state: String // A, M, D, R, C, T, U, ?

    public init(path: String, originalPath: String? = nil, state: String) {
        self.path = path
        self.originalPath = originalPath
        self.state = state
    }

    public var stateLabel: String {
        switch state {
        case "A", "?": return "Added"
        case "M": return "Modified"
        case "D": return "Deleted"
        case "R": return "Renamed"
        case "C": return "Copied"
        case "T": return "Type Changed"
        case "U": return "Conflict"
        default: return state
        }
    }
}

public struct GitCommitDetail: Sendable, Equatable {
    public var hash: String
    public var subject: String
    public var body: String
    public var author: String
    public var committer: String
    public var authoredAt: String
    public var parents: [String]
    public var localBranches: [String]
    public var currentBranch: String?
    public var remoteBranches: [String]
    public var tags: [String]
    public var changedFiles: [GitDiffFileEntry]

    public init(
        hash: String,
        subject: String,
        body: String,
        author: String,
        committer: String,
        authoredAt: String,
        parents: [String],
        localBranches: [String],
        currentBranch: String?,
        remoteBranches: [String],
        tags: [String],
        changedFiles: [GitDiffFileEntry]
    ) {
        self.hash = hash
        self.subject = subject
        self.body = body
        self.author = author
        self.committer = committer
        self.authoredAt = authoredAt
        self.parents = parents
        self.localBranches = localBranches
        self.currentBranch = currentBranch
        self.remoteBranches = remoteBranches
        self.tags = tags
        self.changedFiles = changedFiles
    }
}

public struct GitFileDiffContent: Sendable, Equatable {
    public var path: String
    public var original: String
    public var modified: String
    public var isBinary: Bool
    public var notice: String?

    public init(
        path: String,
        original: String,
        modified: String,
        isBinary: Bool = false,
        notice: String? = nil
    ) {
        self.path = path
        self.original = original
        self.modified = modified
        self.isBinary = isBinary
        self.notice = notice
    }
}

public struct GitFileReadResult: Sendable, Equatable {
    public var path: String
    public var content: String
    public var isBinary: Bool
    public var notice: String?
    public var revisionLabel: String?

    public init(
        path: String,
        content: String,
        isBinary: Bool = false,
        notice: String? = nil,
        revisionLabel: String? = nil
    ) {
        self.path = path
        self.content = content
        self.isBinary = isBinary
        self.notice = notice
        self.revisionLabel = revisionLabel
    }
}

// MARK: - Branch Compare

public struct GitCompareRefs: Sendable, Equatable {
    public var local: [String]
    public var remote: [String]
    public var defaultSource: String
    public var defaultTarget: String

    public init(local: [String], remote: [String], defaultSource: String, defaultTarget: String) {
        self.local = local
        self.remote = remote
        self.defaultSource = defaultSource
        self.defaultTarget = defaultTarget
    }
}

public struct GitBranchCompareResult: Sendable, Equatable {
    public var source: String
    public var target: String
    public var sourceOid: String
    public var baseOid: String
    public var commitCount: Int
    public var targetAhead: Int
    public var additions: Int
    public var deletions: Int
    public var entries: [GitDiffFileEntry]
    public var commits: [GitCommitSummary]
    public var conflicts: [String]

    public init(
        source: String,
        target: String,
        sourceOid: String,
        baseOid: String,
        commitCount: Int,
        targetAhead: Int,
        additions: Int,
        deletions: Int,
        entries: [GitDiffFileEntry],
        commits: [GitCommitSummary],
        conflicts: [String]
    ) {
        self.source = source
        self.target = target
        self.sourceOid = sourceOid
        self.baseOid = baseOid
        self.commitCount = commitCount
        self.targetAhead = targetAhead
        self.additions = additions
        self.deletions = deletions
        self.entries = entries
        self.commits = commits
        self.conflicts = conflicts
    }
}

// MARK: - Lazy Directory Entry

public enum GitDirectoryEntryKind: String, Sendable, Equatable {
    case directory
    case file
    case symlink
}

public struct GitDirectoryEntry: Sendable, Equatable, Identifiable {
    public var id: String { path }
    public var name: String
    public var path: String
    public var kind: GitDirectoryEntryKind
    public var ignored: Bool

    public init(name: String, path: String, kind: GitDirectoryEntryKind, ignored: Bool = false) {
        self.name = name
        self.path = path
        self.kind = kind
        self.ignored = ignored
    }
}

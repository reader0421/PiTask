import Foundation

public struct MilestoneLayoutPoint: Sendable, Equatable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct PositionedMilestoneNode: Sendable, Equatable, Identifiable {
    public var id: String { milestone.id }
    public let milestone: MilestoneRecord
    public let layer: Int
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public var centerX: Double { x + width * 0.5 }
    public var minY: Double { y }
    public var maxY: Double { y + height }

    public init(
        milestone: MilestoneRecord,
        layer: Int,
        x: Double,
        y: Double,
        width: Double,
        height: Double
    ) {
        self.milestone = milestone
        self.layer = layer
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct MilestoneLayoutEdge: Sendable, Equatable, Identifiable {
    public var id: String { "\(fromId)->\(toId)" }
    public let fromId: String
    public let toId: String
    public let waypoints: [MilestoneLayoutPoint]

    public init(fromId: String, toId: String, waypoints: [MilestoneLayoutPoint]) {
        self.fromId = fromId
        self.toId = toId
        self.waypoints = waypoints
    }
}

public struct MilestoneDAGCluster: Sendable, Equatable, Identifiable {
    public let id: String
    public let nodes: [PositionedMilestoneNode]
    public let edges: [MilestoneLayoutEdge]
    public let width: Double
    public let height: Double

    public init(
        id: String,
        nodes: [PositionedMilestoneNode],
        edges: [MilestoneLayoutEdge],
        width: Double,
        height: Double
    ) {
        self.id = id
        self.nodes = nodes
        self.edges = edges
        self.width = width
        self.height = height
    }
}

public struct MilestoneBoardLayout: Sendable, Equatable {
    public let clusters: [MilestoneDAGCluster]
    public let standaloneActive: [MilestoneRecord]
    public let readyUnstarted: [MilestoneRecord]
    public let completed: [MilestoneRecord]

    public init(
        clusters: [MilestoneDAGCluster],
        standaloneActive: [MilestoneRecord],
        readyUnstarted: [MilestoneRecord],
        completed: [MilestoneRecord]
    ) {
        self.clusters = clusters
        self.standaloneActive = standaloneActive
        self.readyUnstarted = readyUnstarted
        self.completed = completed
    }
}

/// Pure Foundation top-down layered DAG layout for PiTask milestones.
/// Prerequisites are placed in upper rows; blocked/waiting milestones sit directly
/// beneath them side-by-side with transitive reduction and dummy pass-through lanes.
public enum MilestoneDAGLayout {
    public static let defaultCardWidth: Double = 176
    public static let defaultCardHeight: Double = 152
    public static let defaultHorizontalSpacing: Double = 18
    public static let defaultVerticalLayerGap: Double = 64
    public static let defaultDummyLaneWidth: Double = 36

    public static func compute(
        milestones: [MilestoneRecord],
        cardWidth: Double = defaultCardWidth,
        cardHeight: Double = defaultCardHeight,
        horizontalSpacing: Double = defaultHorizontalSpacing,
        verticalLayerGap: Double = defaultVerticalLayerGap,
        dummyLaneWidth: Double = defaultDummyLaneWidth
    ) -> MilestoneBoardLayout {
        let completed = milestones
            .filter { $0.status.isSatisfied }
            .sorted {
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                return $0.id < $1.id
            }

        let unfinished = milestones.filter { !$0.status.isSatisfied }
        let byId = Dictionary(uniqueKeysWithValues: unfinished.map { ($0.id, $0) })
        let unfinishedIds = Set(byId.keys)

        var activeDeps: [String: [String]] = [:]
        var activeDependents: [String: [String]] = [:]
        for ms in unfinished {
            let deps = Array(Set(ms.dependsOn.filter { $0 != ms.id && unfinishedIds.contains($0) })).sorted()
            activeDeps[ms.id] = deps
            for dep in deps {
                activeDependents[dep, default: []].append(ms.id)
            }
        }
        for key in activeDependents.keys {
            activeDependents[key]?.sort()
        }

        var dagPool = Set<String>()
        var standaloneActive: [MilestoneRecord] = []
        var readyUnstarted: [MilestoneRecord] = []

        for ms in unfinished {
            let hasDeps = !(activeDeps[ms.id]?.isEmpty ?? true)
            let hasChildren = !(activeDependents[ms.id]?.isEmpty ?? true)
            if hasDeps || hasChildren {
                dagPool.insert(ms.id)
            } else if ms.status == .active || ms.status == .blocked {
                standaloneActive.append(ms)
            } else {
                readyUnstarted.append(ms)
            }
        }

        standaloneActive.sort {
            if $0.status != $1.status { return $0.status == .blocked }
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.id < $1.id
        }
        readyUnstarted.sort {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.id < $1.id
        }

        // Split `dagPool` into undirected connected components.
        var visited = Set<String>()
        var components: [[String]] = []
        for id in dagPool.sorted() where !visited.contains(id) {
            var comp: [String] = []
            var stack = [id]
            while let cur = stack.popLast() {
                guard visited.insert(cur).inserted else { continue }
                comp.append(cur)
                for dep in activeDeps[cur] ?? [] where dagPool.contains(dep) && !visited.contains(dep) {
                    stack.append(dep)
                }
                for child in activeDependents[cur] ?? [] where dagPool.contains(child) && !visited.contains(child) {
                    stack.append(child)
                }
            }
            comp.sort()
            components.append(comp)
        }

        // Prioritize clusters containing active or blocked items, then by sortOrder.
        components.sort { lhs, rhs in
            let lPriority = lhs.contains(where: { byId[$0]?.status == .blocked || byId[$0]?.status == .active }) ? 0 : 1
            let rPriority = rhs.contains(where: { byId[$0]?.status == .blocked || byId[$0]?.status == .active }) ? 0 : 1
            if lPriority != rPriority { return lPriority < rPriority }
            let lMin = lhs.compactMap { byId[$0]?.sortOrder }.min() ?? 0
            let rMin = rhs.compactMap { byId[$0]?.sortOrder }.min() ?? 0
            if lMin != rMin { return lMin < rMin }
            return (lhs.first ?? "") < (rhs.first ?? "")
        }

        let clusters = components.map { comp in
            layoutCluster(
                componentIds: comp,
                byId: byId,
                activeDeps: activeDeps,
                activeDependents: activeDependents,
                cardWidth: cardWidth,
                cardHeight: cardHeight,
                horizontalSpacing: horizontalSpacing,
                verticalLayerGap: verticalLayerGap,
                dummyLaneWidth: dummyLaneWidth
            )
        }

        return MilestoneBoardLayout(
            clusters: clusters,
            standaloneActive: standaloneActive,
            readyUnstarted: readyUnstarted,
            completed: completed
        )
    }

    /// Returns `{focusId}` union all transitive prerequisites and dependents (cycle-safe).
    public static func connectedChainIds(for focusId: String, in milestones: [MilestoneRecord]) -> Set<String> {
        let byId = Dictionary(uniqueKeysWithValues: milestones.map { ($0.id, $0) })
        guard byId[focusId] != nil else { return [] }

        var dependents: [String: [String]] = [:]
        for ms in milestones {
            for dep in ms.dependsOn where byId[dep] != nil {
                dependents[dep, default: []].append(ms.id)
            }
        }

        var result = Set<String>([focusId])

        var upStack = byId[focusId]?.dependsOn.filter { byId[$0] != nil } ?? []
        while let cur = upStack.popLast() {
            guard result.insert(cur).inserted else { continue }
            for dep in byId[cur]?.dependsOn ?? [] where byId[dep] != nil {
                upStack.append(dep)
            }
        }

        var downStack = dependents[focusId] ?? []
        while let cur = downStack.popLast() {
            guard result.insert(cur).inserted else { continue }
            downStack.append(contentsOf: dependents[cur] ?? [])
        }

        return result
    }

    // MARK: - Cluster Layout Internals

    private struct LayoutItem {
        let key: String
        let layer: Int
        let isDummy: Bool
        let width: Double
        let sortOrder: Int
    }

    private struct ReducedEdge {
        let fromId: String
        let toId: String
    }

    private static func layoutCluster(
        componentIds: [String],
        byId: [String: MilestoneRecord],
        activeDeps: [String: [String]],
        activeDependents: [String: [String]],
        cardWidth: Double,
        cardHeight: Double,
        horizontalSpacing: Double,
        verticalLayerGap: Double,
        dummyLaneWidth: Double
    ) -> MilestoneDAGCluster {
        let compSet = Set(componentIds)

        // 1. Cycle-safe topological layering.
        var layerById: [String: Int] = [:]
        func computeLayer(_ id: String, visiting: inout Set<String>) -> Int {
            if let cached = layerById[id] { return cached }
            guard visiting.insert(id).inserted else { return 0 }
            defer { visiting.remove(id) }
            let deps = (activeDeps[id] ?? []).filter { compSet.contains($0) }
            let val: Int
            if deps.isEmpty {
                val = 0
            } else {
                val = (deps.map { computeLayer($0, visiting: &visiting) }.max() ?? 0) + 1
            }
            layerById[id] = val
            return val
        }
        for id in componentIds {
            var visiting = Set<String>()
            _ = computeLayer(id, visiting: &visiting)
        }
        let maxLayer = layerById.values.max() ?? 0

        // 2. Transitive reduction: keep edge u -> v only if no other parent w of v is reachable from u.
        func isReachable(from start: String, to target: String) -> Bool {
            var seen = Set<String>()
            var stack = (activeDependents[start] ?? []).filter { compSet.contains($0) }
            while let cur = stack.popLast() {
                if cur == target { return true }
                guard seen.insert(cur).inserted else { continue }
                for next in activeDependents[cur] ?? [] where compSet.contains(next) {
                    stack.append(next)
                }
            }
            return false
        }

        var reducedEdges: [ReducedEdge] = []
        for targetId in componentIds {
            let deps = (activeDeps[targetId] ?? []).filter { compSet.contains($0) }
            for sourceId in deps {
                guard let sLayer = layerById[sourceId], let tLayer = layerById[targetId], sLayer < tLayer else {
                    continue
                }
                let isRedundant = deps.contains { midId in
                    midId != sourceId && isReachable(from: sourceId, to: midId)
                }
                if !isRedundant {
                    reducedEdges.append(ReducedEdge(fromId: sourceId, toId: targetId))
                }
            }
        }
        reducedEdges.sort {
            if $0.fromId != $1.fromId { return $0.fromId < $1.fromId }
            return $0.toId < $1.toId
        }

        // 3. Build layer items + virtual dummy pass-through lanes for multi-layer edges.
        var itemsByKey: [String: LayoutItem] = [:]
        var layers: [[String]] = Array(repeating: [], count: maxLayer + 1)

        for id in componentIds {
            let l = layerById[id] ?? 0
            itemsByKey[id] = LayoutItem(
                key: id,
                layer: l,
                isDummy: false,
                width: cardWidth,
                sortOrder: byId[id]?.sortOrder ?? 0
            )
            layers[l].append(id)
        }

        var dummyChainByEdgeId: [String: [String]] = [:]
        var downAdj: [String: [String]] = [:]
        var upAdj: [String: [String]] = [:]

        for edge in reducedEdges {
            let sLayer = layerById[edge.fromId] ?? 0
            let tLayer = layerById[edge.toId] ?? 0
            let edgeId = "\(edge.fromId)->\(edge.toId)"
            var prevKey = edge.fromId
            var dummies: [String] = []
            if tLayer - sLayer > 1 {
                for l in (sLayer + 1)..<tLayer {
                    let dummyKey = "__dummy__:\(edgeId):L\(l)"
                    itemsByKey[dummyKey] = LayoutItem(
                        key: dummyKey,
                        layer: l,
                        isDummy: true,
                        width: dummyLaneWidth,
                        sortOrder: Int.max
                    )
                    layers[l].append(dummyKey)
                    dummies.append(dummyKey)
                    downAdj[prevKey, default: []].append(dummyKey)
                    upAdj[dummyKey, default: []].append(prevKey)
                    prevKey = dummyKey
                }
            }
            downAdj[prevKey, default: []].append(edge.toId)
            upAdj[edge.toId, default: []].append(prevKey)
            dummyChainByEdgeId[edgeId] = dummies
        }

        for l in 0...maxLayer {
            layers[l].sort { lhs, rhs in
                let li = itemsByKey[lhs]!
                let ri = itemsByKey[rhs]!
                if li.isDummy != ri.isDummy { return !li.isDummy }
                if li.sortOrder != ri.sortOrder { return li.sortOrder < ri.sortOrder }
                return lhs < rhs
            }
        }

        // 4. Root affinity ordering + normalized [0, 1] barycenter sweeps ending on top-down sibling grouping.
        func orderIndex(in layerKeys: [String]) -> [String: Int] {
            var map: [String: Int] = [:]
            for (idx, k) in layerKeys.enumerated() {
                map[k] = idx
            }
            return map
        }

        func normalizedRank(in layerKeys: [String]) -> [String: Double] {
            var map: [String: Double] = [:]
            let denom = Double(max(1, layerKeys.count - 1))
            for (idx, k) in layerKeys.enumerated() {
                map[k] = layerKeys.count <= 1 ? 0.5 : Double(idx) / denom
            }
            return map
        }

        // Order Layer 0 roots by shared-descendant affinity so cooperating roots sit adjacent.
        if layers[0].count > 2 {
            var descendantsByRoot: [String: Set<String>] = [:]
            for root in layers[0] {
                var reached = Set<String>()
                var stack = downAdj[root] ?? []
                while let cur = stack.popLast() {
                    guard reached.insert(cur).inserted else { continue }
                    stack.append(contentsOf: downAdj[cur] ?? [])
                }
                descendantsByRoot[root] = reached
            }
            var remaining = layers[0]
            remaining.sort { lhs, rhs in
                let lo = itemsByKey[lhs]?.sortOrder ?? 0
                let ro = itemsByKey[rhs]?.sortOrder ?? 0
                if lo != ro { return lo < ro }
                return lhs < rhs
            }
            var chained: [String] = [remaining.removeFirst()]
            while !remaining.isEmpty {
                let currentDesc = descendantsByRoot[chained.last!] ?? []
                var bestIdx = 0
                var bestOverlap = -1
                for (idx, candidate) in remaining.enumerated() {
                    let overlap = (descendantsByRoot[candidate] ?? []).intersection(currentDesc).count
                    if overlap > bestOverlap {
                        bestOverlap = overlap
                        bestIdx = idx
                    }
                }
                chained.append(remaining.remove(at: bestIdx))
            }
            layers[0] = chained
        }

        if maxLayer >= 1 {
            for _ in 0..<3 {
                for l in 1...maxLayer {
                    let prevRank = normalizedRank(in: layers[l - 1])
                    let curRank = normalizedRank(in: layers[l])
                    let curIdx = orderIndex(in: layers[l])
                    layers[l].sort { lhs, rhs in
                        let lNeighbors = (upAdj[lhs] ?? []).compactMap { prevRank[$0] }
                        let rNeighbors = (upAdj[rhs] ?? []).compactMap { prevRank[$0] }
                        let lBary = lNeighbors.isEmpty ? (curRank[lhs] ?? 0) : lNeighbors.reduce(0, +) / Double(lNeighbors.count)
                        let rBary = rNeighbors.isEmpty ? (curRank[rhs] ?? 0) : rNeighbors.reduce(0, +) / Double(rNeighbors.count)
                        if abs(lBary - rBary) > 1e-6 { return lBary < rBary }
                        return (curIdx[lhs] ?? 0) < (curIdx[rhs] ?? 0)
                    }
                }
                for l in stride(from: maxLayer - 1, through: 0, by: -1) {
                    let nextRank = normalizedRank(in: layers[l + 1])
                    let curRank = normalizedRank(in: layers[l])
                    let curIdx = orderIndex(in: layers[l])
                    layers[l].sort { lhs, rhs in
                        let lNeighbors = (downAdj[lhs] ?? []).compactMap { nextRank[$0] }
                        let rNeighbors = (downAdj[rhs] ?? []).compactMap { nextRank[$0] }
                        let lBary = lNeighbors.isEmpty ? (curRank[lhs] ?? 0) : lNeighbors.reduce(0, +) / Double(lNeighbors.count)
                        let rBary = rNeighbors.isEmpty ? (curRank[rhs] ?? 0) : rNeighbors.reduce(0, +) / Double(rNeighbors.count)
                        if abs(lBary - rBary) > 1e-6 { return lBary < rBary }
                        return (curIdx[lhs] ?? 0) < (curIdx[rhs] ?? 0)
                    }
                }
            }

            // Final top-down grouping pass: siblings sharing the same parent stay contiguous.
            for l in 1...maxLayer {
                let prevIdx = orderIndex(in: layers[l - 1])
                let nextRank = (l < maxLayer) ? normalizedRank(in: layers[l + 1]) : [:]
                let curIdx = orderIndex(in: layers[l])
                layers[l].sort { lhs, rhs in
                    let lParents = (upAdj[lhs] ?? []).compactMap { prevIdx[$0] }
                    let rParents = (upAdj[rhs] ?? []).compactMap { prevIdx[$0] }
                    let lParentMean = lParents.isEmpty ? Double(curIdx[lhs] ?? 0) : Double(lParents.reduce(0, +)) / Double(lParents.count)
                    let rParentMean = rParents.isEmpty ? Double(curIdx[rhs] ?? 0) : Double(rParents.reduce(0, +)) / Double(rParents.count)
                    if abs(lParentMean - rParentMean) > 1e-6 { return lParentMean < rParentMean }
                    if l < maxLayer {
                        let lChildren = (downAdj[lhs] ?? []).compactMap { nextRank[$0] }
                        let rChildren = (downAdj[rhs] ?? []).compactMap { nextRank[$0] }
                        let lChildMean = lChildren.isEmpty ? 0.5 : lChildren.reduce(0, +) / Double(lChildren.count)
                        let rChildMean = rChildren.isEmpty ? 0.5 : rChildren.reduce(0, +) / Double(rChildren.count)
                        if abs(lChildMean - rChildMean) > 1e-6 { return lChildMean < rChildMean }
                    }
                    let li = itemsByKey[lhs]!
                    let ri = itemsByKey[rhs]!
                    if li.isDummy != ri.isDummy { return !li.isDummy }
                    if li.sortOrder != ri.sortOrder { return li.sortOrder < ri.sortOrder }
                    return lhs < rhs
                }
            }
        }

        // 5. Coordinate assignment: anchor the widest layer tightly and solve adjacent layers symmetrically
        //    with a 1D block-merging solver (zero rightward ratchet drift / no empty left chasms).
        struct PlacementBlock {
            var keys: [String]
            var widths: [Double]
            var totalWidth: Double
            var desiredLeft: Double
            var weight: Double
        }

        func packedWidth(of layerKeys: [String]) -> Double {
            guard !layerKeys.isEmpty else { return 0 }
            let sum = layerKeys.reduce(0.0) { $0 + (itemsByKey[$1]?.width ?? 0) }
            return sum + Double(layerKeys.count - 1) * horizontalSpacing
        }

        func packTight(_ layerKeys: [String]) -> [String: Double] {
            var result: [String: Double] = [:]
            var cursor = 0.0
            for key in layerKeys {
                let w = itemsByKey[key]!.width
                result[key] = cursor
                cursor += w + horizontalSpacing
            }
            return result
        }

        func solveLayerPositions(layerKeys: [String], targetCenter: (String) -> Double?) -> [String: Double] {
            let fallback = packTight(layerKeys)
            var stack: [PlacementBlock] = []
            for key in layerKeys {
                let w = itemsByKey[key]!.width
                let desired = targetCenter(key)
                let desiredLeft = desired.map { $0 - w * 0.5 } ?? (fallback[key] ?? 0)
                let weight = desired == nil ? 0.25 : 1.0
                var block = PlacementBlock(
                    keys: [key],
                    widths: [w],
                    totalWidth: w,
                    desiredLeft: desiredLeft,
                    weight: weight
                )
                while let prev = stack.last, prev.desiredLeft + prev.totalWidth + horizontalSpacing > block.desiredLeft {
                    _ = stack.popLast()
                    let offset = prev.totalWidth + horizontalSpacing
                    let totalWeight = prev.weight + block.weight
                    let mergedLeft = (prev.desiredLeft * prev.weight + (block.desiredLeft - offset) * block.weight) / totalWeight
                    block = PlacementBlock(
                        keys: prev.keys + block.keys,
                        widths: prev.widths + block.widths,
                        totalWidth: prev.totalWidth + horizontalSpacing + block.totalWidth,
                        desiredLeft: mergedLeft,
                        weight: totalWeight
                    )
                }
                stack.append(block)
            }
            var result: [String: Double] = [:]
            for block in stack {
                var cursor = block.desiredLeft
                for (k, w) in zip(block.keys, block.widths) {
                    result[k] = cursor
                    cursor += w + horizontalSpacing
                }
            }
            return result
        }

        var xByKey: [String: Double] = [:]
        var widestLayer = 0
        var widestWidth = -1.0
        for l in 0...maxLayer {
            let pw = packedWidth(of: layers[l])
            if pw > widestWidth {
                widestWidth = pw
                widestLayer = l
            }
        }

        for (k, x) in packTight(layers[widestLayer]) {
            xByKey[k] = x
        }

        func centerX(_ key: String) -> Double {
            (xByKey[key] ?? 0) + (itemsByKey[key]?.width ?? 0) * 0.5
        }

        if widestLayer > 0 {
            for l in stride(from: widestLayer - 1, through: 0, by: -1) {
                let solved = solveLayerPositions(layerKeys: layers[l]) { key in
                    let children = downAdj[key] ?? []
                    guard !children.isEmpty else { return nil }
                    return children.map(centerX).reduce(0, +) / Double(children.count)
                }
                for (k, x) in solved { xByKey[k] = x }
            }
        }
        if widestLayer < maxLayer {
            for l in (widestLayer + 1)...maxLayer {
                let solved = solveLayerPositions(layerKeys: layers[l]) { key in
                    let parents = upAdj[key] ?? []
                    guard !parents.isEmpty else { return nil }
                    return parents.map(centerX).reduce(0, +) / Double(parents.count)
                }
                for (k, x) in solved { xByKey[k] = x }
            }
        }

        // Normalize X coordinates so minimum left edge across the cluster is 0.
        let minX = itemsByKey.keys.compactMap { xByKey[$0] }.min() ?? 0
        for key in xByKey.keys {
            xByKey[key] = (xByKey[key] ?? 0) - minX
        }

        func layerTopY(_ l: Int) -> Double {
            Double(l) * (cardHeight + verticalLayerGap)
        }

        var nodes: [PositionedMilestoneNode] = []
        nodes.reserveCapacity(componentIds.count)
        for id in componentIds {
            guard let ms = byId[id] else { continue }
            let l = layerById[id] ?? 0
            nodes.append(PositionedMilestoneNode(
                milestone: ms,
                layer: l,
                x: xByKey[id] ?? 0,
                y: layerTopY(l),
                width: cardWidth,
                height: cardHeight
            ))
        }
        nodes.sort {
            if $0.layer != $1.layer { return $0.layer < $1.layer }
            return $0.x < $1.x
        }

        var edges: [MilestoneLayoutEdge] = []
        edges.reserveCapacity(reducedEdges.count)
        for edge in reducedEdges {
            let sLayer = layerById[edge.fromId] ?? 0
            let tLayer = layerById[edge.toId] ?? 0
            let edgeId = "\(edge.fromId)->\(edge.toId)"
            var waypoints: [MilestoneLayoutPoint] = [
                MilestoneLayoutPoint(x: centerX(edge.fromId), y: layerTopY(sLayer) + cardHeight),
            ]
            for dummyKey in dummyChainByEdgeId[edgeId] ?? [] {
                let dl = itemsByKey[dummyKey]!.layer
                let cx = centerX(dummyKey)
                waypoints.append(MilestoneLayoutPoint(x: cx, y: layerTopY(dl)))
                waypoints.append(MilestoneLayoutPoint(x: cx, y: layerTopY(dl) + cardHeight))
            }
            waypoints.append(MilestoneLayoutPoint(x: centerX(edge.toId), y: layerTopY(tLayer)))
            edges.append(MilestoneLayoutEdge(fromId: edge.fromId, toId: edge.toId, waypoints: waypoints))
        }

        let maxRight = itemsByKey.keys.map { (xByKey[$0] ?? 0) + (itemsByKey[$0]?.width ?? 0) }.max() ?? cardWidth
        let totalHeight = Double(maxLayer + 1) * cardHeight + Double(maxLayer) * verticalLayerGap
        let rootId = nodes.first?.id ?? (componentIds.first ?? "cluster")

        return MilestoneDAGCluster(
            id: rootId,
            nodes: nodes,
            edges: edges,
            width: maxRight,
            height: totalHeight
        )
    }
}

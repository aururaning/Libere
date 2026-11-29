import Foundation

/// Immutable O(N log N) tree index with O(1) Euler-tour descendant queries.
public struct WorkspaceTreeIndex: Sendable {
    public struct Interval: Sendable {
        public let tin: Int
        public let tout: Int
    }

    public let noteByID: [UUID: Note]
    public let childrenByParent: [UUID?: [Note]]
    public let intervals: [UUID: Interval]

    public init(workspace: Workspace) {
        var byID: [UUID: Note] = [:]
        byID.reserveCapacity(workspace.notes.count)
        var grouped: [UUID?: [Note]] = [:]
        for note in workspace.notes where !note.deleted {
            byID[note.id] = note
            grouped[note.parentID, default: []].append(note)
        }
        for (parent, list) in grouped where list.count > 1 {
            grouped[parent] = list.sorted(by: Workspace.sidebarLess)
        }
        // Orphaned notes whose parent is missing/deleted appear under root in sidebar.
        var roots = grouped[nil] ?? []
        var orphans: [Note] = []
        for (parent, list) in grouped where parent != nil && byID[parent!] == nil {
            orphans.append(contentsOf: list)
        }
        if !orphans.isEmpty {
            roots.append(contentsOf: orphans)
            roots.sort(by: Workspace.sidebarLess)
            grouped[nil] = roots
        }

        var tour: [UUID: Interval] = [:]
        tour.reserveCapacity(byID.count)
        var clock = 0
        var visited: Set<UUID> = []
        visited.reserveCapacity(byID.count)

        func dfs(_ id: UUID) {
            guard visited.insert(id).inserted else { return }
            let start = clock
            clock += 1
            for child in grouped[id] ?? [] {
                dfs(child.id)
            }
            tour[id] = Interval(tin: start, tout: clock - 1)
        }
        for root in grouped[nil] ?? [] {
            dfs(root.id)
        }
        for id in byID.keys where !visited.contains(id) {
            dfs(id)
        }

        self.noteByID = byID
        self.childrenByParent = grouped
        self.intervals = tour
    }

    public func children(of parent: UUID?) -> [Note] {
        childrenByParent[parent] ?? []
    }

    public func childCount(of parent: UUID?) -> Int {
        childrenByParent[parent]?.count ?? 0
    }

    public func isDescendant(_ candidate: UUID, of ancestor: UUID) -> Bool {
        guard let a = intervals[ancestor], let b = intervals[candidate] else { return false }
        return a.tin <= b.tin && b.tout <= a.tout
    }

    public func canMove(_ id: UUID, to parent: UUID?) -> Bool {
        guard noteByID[id] != nil else { return false }
        guard let parent else { return true }
        return noteByID[parent] != nil && !isDescendant(parent, of: id)
    }

    public func destination(for placement: PagePlacement) -> (parent: UUID?, sibling: UUID?)? {
        switch placement {
        case .inside(let parent):
            guard parent == nil || noteByID[parent!] != nil else { return nil }
            return (parent, nil)
        case .before(let sibling), .after(let sibling):
            guard let target = noteByID[sibling] else { return nil }
            return (target.parentID, sibling)
        }
    }

    public func canPlace(_ id: UUID, at placement: PagePlacement) -> Bool {
        guard let target = destination(for: placement), target.sibling != id else { return false }
        return canMove(id, to: target.parent)
    }

    public func liveSubtree(_ id: UUID) -> Set<UUID> {
        guard noteByID[id] != nil else { return [] }
        var ids: Set<UUID> = []
        var stack = [id]
        while let next = stack.popLast() {
            guard ids.insert(next).inserted else { continue }
            for child in childrenByParent[next] ?? [] {
                stack.append(child.id)
            }
        }
        return ids
    }
}

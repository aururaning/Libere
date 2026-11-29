import Foundation

public enum PagePlacement: Equatable, Sendable {
    case inside(UUID?), before(UUID), after(UUID)
}

public extension Workspace {
    func destination(for placement: PagePlacement) -> (parent: UUID?, sibling: UUID?)? {
        switch placement {
        case .inside(let parent):
            guard parent == nil || notes.contains(where: { $0.id == parent && !$0.deleted }) else { return nil }
            return (parent,nil)
        case .before(let sibling), .after(let sibling):
            guard let target = notes.first(where: { $0.id == sibling && !$0.deleted }) else { return nil }
            return (target.parentID,sibling)
        }
    }
    func canPlace(_ id: UUID, at placement: PagePlacement) -> Bool {
        guard let target = destination(for:placement), target.sibling != id else { return false }
        return canMove(id,to:target.parent)
    }
    /// Move a subtree by changing only its root's parent. Explicit sibling order
    /// keeps later edits/renames from undoing the user's chosen sidebar order.
    @discardableResult mutating func place(_ id: UUID, at placement: PagePlacement) -> Set<UUID> {
        guard canPlace(id,at:placement), let target = destination(for:placement),
              let index = notes.firstIndex(where: { $0.id == id }) else { return [] }
        let previous = notes
        let oldParent = notes[index].parentID
        var ordered = children(target.parent).map(\.id).filter { $0 != id }
        let insertion: Int
        switch placement {
        case .inside: insertion = ordered.count
        case .before(let sibling): insertion = ordered.firstIndex(of:sibling) ?? ordered.count
        case .after(let sibling): insertion = (ordered.firstIndex(of:sibling).map { $0 + 1 }) ?? ordered.count
        }
        ordered.insert(id,at:insertion)
        notes[index].parentID = target.parent
        func renumber(_ ids: [UUID], notes: inout [Note]) {
            let positions = Dictionary(uniqueKeysWithValues:ids.enumerated().map { ($1,$0) })
            for i in notes.indices { if let order = positions[notes[i].id] { notes[i].sidebarOrder = order } }
        }
        if oldParent != target.parent { renumber(children(oldParent).map(\.id),notes:&notes) }
        renumber(ordered,notes:&notes)
        return Set(notes.indices.filter { notes[$0] != previous[$0] }.map { notes[$0].id })
    }
    func liveSubtree(_ id: UUID) -> Set<UUID> {
        var childrenByParent: [UUID: [UUID]] = [:]
        var alive: Set<UUID> = []
        for note in notes where !note.deleted {
            alive.insert(note.id)
            if let parent = note.parentID { childrenByParent[parent, default: []].append(note.id) }
        }
        guard alive.contains(id) else { return [] }
        var ids: Set<UUID> = [], pending = [id]
        while let next = pending.popLast() {
            guard ids.insert(next).inserted else { continue }
            pending.append(contentsOf: childrenByParent[next] ?? [])
        }
        return ids
    }
    @discardableResult mutating func trashSubtree(_ id: UUID) -> Set<UUID> {
        let ids = liveSubtree(id), batch = UUID()
        let originals = self, date = Date()
        for i in notes.indices where ids.contains(notes[i].id) {
            notes[i].originalParentPath = notes[i].parentID.map { ReferencePath.title(of: $0, in: originals).joined(separator: " / ") } ?? "知识库根目录"
            notes[i].deletedAt = date; notes[i].deleted = true; notes[i].trashBatchID = batch
        }
        return ids
    }
    @discardableResult mutating func recoverSubtree(_ id: UUID) -> Set<UUID> {
        guard let root = notes.first(where: { $0.id == id && $0.deleted }) else { return [] }
        let descendants = descendants(id)
        let ids = Set(notes.filter { $0.id == id || (root.trashBatchID != nil && $0.deleted && $0.trashBatchID == root.trashBatchID && descendants.contains($0.id)) }.map(\.id))
        for i in notes.indices where ids.contains(notes[i].id) {
            notes[i].deleted = false; notes[i].trashBatchID = nil; notes[i].deletedAt = nil; notes[i].originalParentPath = nil
            if let parent = notes[i].parentID, !ids.contains(parent), !notes.contains(where: { $0.id == parent && !$0.deleted }) {
                notes[i].parentID = nil
            }
        }
        return ids
    }
    var purgedPageIDs: Set<UUID> { Set((purgedPages ?? [:]).values.map(\.id)) }
    @discardableResult mutating func enforcePurges() -> Set<UUID> {
        for note in notes where note.permanentlyDeleted == true {
            mergePurge(PurgedPage(note: note, date: note.deletedAt ?? note.modifiedAt), enforce: false)
        }
        let ids = purgedPageIDs
        guard !ids.isEmpty else { return [] }
        notes.removeAll { ids.contains($0.id) }
        for i in notes.indices where notes[i].parentID.map(ids.contains) == true { notes[i].parentID = nil }
        if !ids.isEmpty, agentReceipts != nil {
            let tokens = ids.map { $0.uuidString.lowercased() }
            for i in agentReceipts!.indices {
                let text = String(data: agentReceipts![i].result, encoding: .utf8)?.lowercased() ?? ""
                if tokens.contains(where: text.contains) {
                    agentReceipts![i].result = Data(); agentReceipts![i].resultPurged = true
                }
            }
        }
        return ids
    }
    mutating func mergePurge(_ tombstone: PurgedPage, enforce: Bool = true) {
        var tombstone = tombstone
        if let existing = purgedPages?[tombstone.id.uuidString] {
            tombstone.version = tombstone.version.joined(existing.version)
            if existing.date > tombstone.date { tombstone.date = existing.date; tombstone.revision = existing.revision }
        }
        if purgedPages == nil { purgedPages = [:] }
        purgedPages?[tombstone.id.uuidString] = tombstone
        if enforce { enforcePurges() }
    }
}

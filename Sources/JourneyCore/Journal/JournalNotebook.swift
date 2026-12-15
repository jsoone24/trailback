import Foundation

/// A bounded value document; operations are atomic and suitable for native undo snapshots.
public struct JournalNotebook: Codable, Equatable, Sendable {
    public private(set) var cells: [JournalCell]
    public var photoIDs: [UUID] { cells.flatMap(\.photoIDs) }
    public var knowledgeIDs: [UUID] { Self.unique(cells.flatMap(\.knowledgeIDs)) }
    public var visitIDs: [UUID] { Self.unique(cells.flatMap(\.visitIDs)) }
    public var routeIDs: [UUID] { Self.unique(cells.flatMap(\.routeIDs)) }

    public init(cells: [JournalCell]) throws { self.cells=cells;try validate() }
    private enum CodingKeys: String,CodingKey {case cells}
    public init(from decoder: any Decoder) throws {
        let values=try decoder.container(keyedBy:CodingKeys.self)
        try self.init(cells:values.decode([JournalCell].self,forKey:.cells))
    }

    static func cellID(seed: String) throws -> UUID {
        let hex = FileDigest.sha256(Data(seed.utf8))
        let value = "\(hex.prefix(8))-\(hex.dropFirst(8).prefix(4))-\(hex.dropFirst(12).prefix(4))-\(hex.dropFirst(16).prefix(4))-\(hex.dropFirst(20).prefix(12))"
        guard let id = UUID(uuidString: value) else { throw JournalError.invalid(String(localized: "사진 묶음 식별자를 만들 수 없습니다.")) }
        return id
    }

    public init(revision: JournalRevision) throws {
        if let cells=revision.cells { try self.init(cells:cells);return }
        // The preview and its commit independently project a legacy revision.
        // Its surviving cells must keep their identities across both reads.
        func projectedID(_ kind: String) throws -> UUID {
            try Self.cellID(seed: "journal-projection-v1:\(revision.id):\(kind)")
        }
        var cells:[JournalCell]=[]
        if !revision.narrative.isEmpty { cells.append(.init(id:try projectedID("note"),kind:.note,text:revision.narrative)) }
        if !revision.photoIDs.isEmpty {cells.append(.init(id:try projectedID("photos"),kind:.photoGroup,title:"사진",photoIDs:revision.photoIDs,coverPhotoID:revision.photoIDs.first,origin:.sourceDraft))}
        if !revision.knowledgeIDs.isEmpty || !revision.visitIDs.isEmpty || !(revision.routeIDs ?? []).isEmpty {
            cells.append(.init(id:try projectedID("sources"),kind:.event,title:"연결한 여행 자료",knowledgeIDs:revision.knowledgeIDs,visitIDs:revision.visitIDs,routeIDs:revision.routeIDs ?? [],origin:.sourceDraft))
        }
        try self.init(cells:cells)
    }

    public func validate(in sources: JournalSources? = nil) throws {
        guard cells.count<=500,cells.reduce(0,{$0+$1.photoIDs.count+$1.knowledgeIDs.count+$1.visitIDs.count+$1.routeIDs.count})<=40_000,
              Set(cells.map(\.id)).count==cells.count,photoIDs.count<=10_000,
              Set(photoIDs).count==photoIDs.count else {throw invalid()}
        var bytes=0
        for cell in cells {
            bytes += cell.title.utf8.count + cell.text.utf8.count
            guard cell.title.utf8.count<=1600,cell.text.utf8.count<=1_048_576,
                  cell.kind != .heading || !cell.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  cell.acceptsPhotos || cell.photoIDs.isEmpty,
                  cell.coverPhotoID.map(cell.photoIDs.contains) ?? true,
                  [cell.knowledgeIDs,cell.visitIDs,cell.routeIDs].allSatisfy({$0.count<=10_000 && Set($0).count==$0.count}) else {throw invalid()}
        }
        guard bytes<=2*1024*1024 else {throw invalid()}
        if let sources {
            guard Set(photoIDs).isSubset(of:Set(sources.photos.map(\.id))),
                  Set(knowledgeIDs).isSubset(of:Set(sources.knowledge.map(\.id))),
                  Set(visitIDs).isSubset(of:Set(sources.visits.map(\.id))),
                  Set(routeIDs).isSubset(of:Set((sources.routes ?? []).map(\.id))) else {throw invalid()}
        }
    }

    public mutating func insert(_ cell: JournalCell, at index: Int) throws {
        guard (0...cells.count).contains(index) else {throw invalid()}
        var next=cells;next.insert(cell,at:index);try replaceAll(next)
    }
    public mutating func update(_ cell: JournalCell) throws {
        guard let index=cells.firstIndex(where:{$0.id==cell.id}) else {throw invalid()}
        var next=cells;var edited=cell;edited.origin = .human;next[index]=edited;try replaceAll(next)
    }
    /// Types in one piece's title and text. Nothing else changes, so only that piece's limits and the
    /// document's text size are checked; the rest was checked when the document was made.
    public mutating func updateText(cellID: UUID, title: String, text: String) throws {
        guard let index=cells.firstIndex(where:{$0.id==cellID}) else {throw invalid()}
        let old=cells[index]
        guard title.utf8.count<=1600,text.utf8.count<=1_048_576,
              old.kind != .heading || !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {throw invalid()}
        let bytes=cells.reduce(0) {$0+$1.title.utf8.count+$1.text.utf8.count}-old.title.utf8.count-old.text.utf8.count+title.utf8.count+text.utf8.count
        guard bytes<=2*1024*1024 else {throw invalid()}
        cells[index].title=title;cells[index].text=text;cells[index].origin = .human
    }
    @discardableResult public mutating func remove(cellID: UUID) throws -> JournalCell {
        guard let index=cells.firstIndex(where:{$0.id==cellID}) else {throw invalid()}
        var next=cells;let removed=next.remove(at:index);try replaceAll(next);return removed
    }
    /// Destination is the final index after removing the cell.
    public mutating func move(cellID: UUID, to index: Int) throws {
        guard let old=cells.firstIndex(where:{$0.id==cellID}),(0..<cells.count).contains(index) else {throw invalid()}
        var next=cells;var cell=next.remove(at:old);cell.origin = .human;next.insert(cell,at:index);try replaceAll(next)
    }
    /// Photo order follows the supplied selection. Insertion index is after removal. Moving photos in or
    /// out of an itinerary block keeps it the itinerary's: its photos still show at their own time.
    public mutating func movePhotos(_ ids: [UUID], to cellID: UUID, at index: Int? = nil) throws {
        let chosen=Set(ids)
        guard !ids.isEmpty,chosen.count==ids.count,chosen.isSubset(of:Set(photoIDs)),
              let target=cells.firstIndex(where:{$0.id==cellID}),cells[target].acceptsPhotos else {throw invalid()}
        let retainedCover=cells[target].coverPhotoID
        var next=cells
        for i in next.indices where !chosen.isDisjoint(with:next[i].photoIDs) {
            next[i].photoIDs.removeAll {chosen.contains($0)};if !next[i].isItineraryPhotos {next[i].origin = .human}
            if let cover=next[i].coverPhotoID,!next[i].photoIDs.contains(cover) {next[i].coverPhotoID=next[i].photoIDs.first}
        }
        let insertion=index ?? next[target].photoIDs.count
        guard (0...next[target].photoIDs.count).contains(insertion) else {throw invalid()}
        next[target].photoIDs.insert(contentsOf:ids,at:insertion);if !next[target].isItineraryPhotos {next[target].origin = .human}
        if let retainedCover,next[target].photoIDs.contains(retainedCover) {next[target].coverPhotoID=retainedCover}
        else if next[target].coverPhotoID==nil {next[target].coverPhotoID=next[target].photoIDs.first}
        try replaceAll(next)
    }
    /// Text/source associations remain with the original cell; new grouping is editorial only.
    public mutating func split(cellID: UUID, before photoID: UUID, title: String = "새 사진 묶음") throws {
        guard let index=cells.firstIndex(where:{$0.id==cellID}),cells[index].kind == .event || cells[index].kind == .photoGroup,
              let split=cells[index].photoIDs.firstIndex(of:photoID),split>0 else {throw invalid()}
        var next=cells;let moved=Array(next[index].photoIDs[split...]);next[index].photoIDs.removeSubrange(split...)
        if let cover=next[index].coverPhotoID,!next[index].photoIDs.contains(cover) {next[index].coverPhotoID=next[index].photoIDs.first}
        next[index].origin = .human
        next.insert(.init(kind:.photoGroup,title:title,photoIDs:moved,coverPhotoID:moved.first),at:index+1);try replaceAll(next)
    }
    public mutating func mergeWithNext(cellID: UUID) throws {
        guard let index=cells.firstIndex(where:{$0.id==cellID}),index+1<cells.count,
              [.event,.photoGroup].contains(cells[index].kind),[.event,.photoGroup].contains(cells[index+1].kind) else {throw invalid()}
        var next=cells;let second=next.remove(at:index+1)
        next[index].text=([next[index].text,second.title,second.text].filter {!$0.isEmpty}).joined(separator:"\n\n")
        next[index].photoIDs += second.photoIDs
        next[index].coverPhotoID=next[index].coverPhotoID ?? second.coverPhotoID ?? next[index].photoIDs.first
        next[index].knowledgeIDs=Self.unique(next[index].knowledgeIDs+second.knowledgeIDs)
        next[index].visitIDs=Self.unique(next[index].visitIDs+second.visitIDs)
        next[index].routeIDs=Self.unique(next[index].routeIDs+second.routeIDs);next[index].origin = .human
        try replaceAll(next)
    }
    private mutating func replaceAll(_ cells: [JournalCell]) throws {let next=try Self(cells:cells);self=next}
    private static func unique(_ ids: [UUID]) -> [UUID] {var seen=Set<UUID>();return ids.filter {seen.insert($0).inserted}}
    private func invalid() -> JournalError { .invalid(String(localized: "글의 제목·본문·대표 사진과 연결한 자료를 확인하세요. 같은 사진은 하나의 묶음에만 배치할 수 있습니다.")) }
}

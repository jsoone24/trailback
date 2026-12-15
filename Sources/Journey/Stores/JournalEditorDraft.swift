import SwiftUI
import JourneyCore

@MainActor @Observable
final class JournalEditorDraft: Identifiable {
    let id = UUID()
    let day: JournalDay
    let sourceWasStale: Bool
    var baseline: JournalRevision
    /// The saved record this spell of writing began from: what 원래대로 복원 offers as ‘이번 편집을 시작하기 전’.
    var sessionStartRevisionID: UUID
    var title: String {didSet {notebookEditGeneration &+= 1}}
    var narrative: String
    var photoIDs: [UUID]
    var knowledgeIDs: [UUID]
    var visitIDs: [UUID]
    var routeIDs: [UUID]
    private(set) var notebook: JournalNotebook?
    private(set) var notebookEditGeneration = 0
    /// Rejected raw field input remains recoverable and blocks saving a different document.
    private(set) var notebookCellEdits: [UUID:JournalCell] = [:]
    var hasInvalidNotebookEdits: Bool {!notebookCellEdits.isEmpty}
    /// The piece just added or clicked on the saved page: its text takes the cursor once it shows.
    var focusCellID: UUID?
    /// Set while another day's record is open instead of this one: an undo or redo of this record's edits
    /// opens it again first, so ⌘Z keeps reaching writing done in another day.
    @ObservationIgnored var reopen: ((JournalEditorDraft) -> Void)?
    var notebookEditingCells: [JournalCell] {notebook?.cells.map {notebookCellEdits[$0.id] ?? $0} ?? []}
    private struct AIInsertion { let before: String; let after: String; let reviewID: UUID }
    private var aiInsertions: [AIInsertion] = []
    var pendingAIReviewIDs: [UUID] { aiInsertions.map(\.reviewID) }
    var canUndoAIInsertion: Bool { aiInsertions.last.map { $0.after == narrative } ?? false }
    var isDirty: Bool {
        title != baseline.title || narrative != baseline.narrative || photoIDs != baseline.photoIDs || knowledgeIDs != baseline.knowledgeIDs || visitIDs != baseline.visitIDs || routeIDs != (baseline.routeIDs ?? []) || notebook?.cells != baseline.cells || hasInvalidNotebookEdits || !aiInsertions.isEmpty
    }
    init(_ workspace: JournalWorkspace) throws {
        day = workspace.day; sourceWasStale = workspace.isSourceStale; baseline = workspace.revision; sessionStartRevisionID = workspace.revision.id
        title = workspace.revision.title; narrative = workspace.revision.narrative; photoIDs = workspace.revision.photoIDs
        knowledgeIDs = workspace.revision.knowledgeIDs; visitIDs = workspace.revision.visitIDs
        routeIDs = workspace.revision.routeIDs ?? []
        notebook = try workspace.revision.cells.map {try JournalNotebook(cells:$0)}
    }
    /// The fields as a save sends them, so what changes while it runs can be told apart.
    struct SentFields: Equatable {
        let title: String, narrative: String, photoIDs: [UUID], knowledgeIDs: [UUID], visitIDs: [UUID], routeIDs: [UUID]
    }
    var sentFields: SentFields {
        .init(title: title, narrative: narrative, photoIDs: photoIDs, knowledgeIDs: knowledgeIDs, visitIDs: visitIDs, routeIDs: routeIDs)
    }
    /// Takes the saved revision as the new baseline. A field changed while the save ran keeps its new
    /// value, so the draft stays unsaved for it instead of losing it.
    func didSave(_ revision: JournalRevision, sent: SentFields? = nil) {
        aiInsertions = []
        baseline = revision
        if sent == nil || title == sent?.title { title = revision.title }
        if sent == nil || narrative == sent?.narrative { narrative = revision.narrative }
        if sent == nil || photoIDs == sent?.photoIDs { photoIDs = revision.photoIDs }
        if sent == nil || knowledgeIDs == sent?.knowledgeIDs { knowledgeIDs = revision.knowledgeIDs }
        if sent == nil || visitIDs == sent?.visitIDs { visitIDs = revision.visitIDs }
        if sent == nil || routeIDs == sent?.routeIDs { routeIDs = revision.routeIDs ?? [] }
        // The actor saves these exact cells; retain their identity and the undo document.
    }
    /// Starts blocks. With `timeline`, the day's photos arrive as one block per group of the day's
    /// story (in time order) instead of one block holding every photo.
    func enableNotebook(timeline: [JournalCell]? = nil) throws {
        guard notebook==nil else {return}
        guard pendingAIReviewIDs.isEmpty else {throw JournalError.invalid(String(localized: "추가한 AI 초안을 먼저 저장한 뒤 기록 편집을 시작하세요."))}
        var cells:[JournalCell]=[]
        if !narrative.isEmpty {cells.append(.init(kind:.note,text:narrative))}
        let grouped = timeline.map { groups in groups.filter { !$0.photoIDs.isEmpty } } ?? []
        if !grouped.isEmpty, Set(grouped.flatMap(\.photoIDs)) == Set(photoIDs) { cells += grouped }
        else if !photoIDs.isEmpty {cells.append(.init(kind:.photoGroup,title:"사진",photoIDs:photoIDs,coverPhotoID:photoIDs.first,origin:.sourceDraft))}
        if !knowledgeIDs.isEmpty || !visitIDs.isEmpty || !routeIDs.isEmpty {
            cells.append(.init(kind:.event,title:"연결한 여행 자료",knowledgeIDs:knowledgeIDs,visitIDs:visitIDs,routeIDs:routeIDs,origin:.sourceDraft))
        }
        notebook=try JournalNotebook(cells:cells)
        notebookEditGeneration &+= 1
    }
    /// Puts the photo blocks back as the app first grouped them, in capture order: the itinerary's photo
    /// blocks are rebuilt from `timeline`, the owner's photo blocks give their photos back (one with writing stays as a
    /// memo), and every memo or place block stays before the photo it was placed before.
    func resetToTimeline(_ timeline: [JournalCell], undoManager: UndoManager?) throws {
        guard let current = notebook else { return }
        let rebuilt = try JournalNotebook.itineraryReset(current.cells, timeline: timeline, photoIDs: photoIDs)
        try editNotebook(undoManager: undoManager, name: String(localized: "사진 묶음 처음대로 되돌리기")) { notebook in notebook = rebuilt }
    }
    /// Follows a newer revision of the same record written outside the editor (photos left or came back to
    /// the trip). An untouched draft simply becomes that revision; edits in progress keep going on it.
    func rebase(on revision: JournalRevision, removing: Set<UUID>, adding: Set<UUID>) {
        guard revision.journalID == day.id, revision.id != baseline.id else { return }
        guard isDirty else {
            baseline = revision; title = revision.title; narrative = revision.narrative; photoIDs = revision.photoIDs
            knowledgeIDs = revision.knowledgeIDs; visitIDs = revision.visitIDs; routeIDs = revision.routeIDs ?? []
            notebook = try? revision.cells.map { try JournalNotebook(cells: $0) }
            notebookEditGeneration &+= 1
            return
        }
        baseline = revision
        let back = adding.intersection(revision.photoIDs).subtracting(photoIDs)
        if var next = try? notebook?.removingPhotos(removing) {
            // Photos given back rejoin the itinerary, which shows them at their own time again.
            if !back.isEmpty {
                let group = JournalCell(kind: .photoGroup, title: "사진", photoIDs: Array(back), coverPhotoID: back.first, origin: .sourceDraft)
                if let joined = try? JournalNotebook(cells: next.cells + [group]) { next = joined }
            }
            notebook = next; photoIDs = next.photoIDs
        } else if notebook == nil {
            photoIDs = photoIDs.filter { !removing.contains($0) } + Array(back)
        }
        notebookEditGeneration &+= 1
    }
    /// Keeps every photo block of the owner's a contiguous run of the day's photos in capture order, as
    /// the record opens and before it is saved: a capture time corrected since can leave a block's photos
    /// apart, and the block comes apart there (its writing stays with its first part). Not an undo step.
    func normalizeRuns(times: [UUID: Date]) {
        guard !hasInvalidNotebookEdits, let current = notebook, current.cells.contains(where: JournalPhotoRuns.isRun),
              let next = try? current.normalizedRuns(times: times), next != current, (try? next.validate(in: baseline.sources)) != nil else { return }
        setNotebook(next, undoManager: nil, name: "")
    }
    func editNotebook(undoManager: UndoManager?, name: String, _ edit: (inout JournalNotebook) throws -> Void) throws {
        guard !hasInvalidNotebookEdits else {throw JournalError.invalid(String(localized: "빨간 테두리의 글을 먼저 고치세요. 입력은 그대로 남아 있습니다."))}
        guard var next=notebook else {throw JournalError.invalid(String(localized: "기록 편집을 먼저 시작하세요."))}
        try edit(&next);try next.validate(in:baseline.sources)
        setNotebook(next,undoManager:undoManager,name:name)
    }
    /// The title or the text of one piece, while it is typed in: its keystrokes make one undo step.
    struct TypingRun: Equatable { enum Field { case title, text }; let cellID: UUID; let field: Field }
    /// The run the last undo step belongs to; the next keystroke in the same field joins that step.
    @ObservationIgnored private var typingRun: TypingRun?
    @ObservationIgnored private weak var typingUndoManager: UndoManager?
    /// Ends the undo step of the field being typed in, as when it loses the cursor.
    func endTyping() { typingRun = nil }
    /// A memo just added, with nothing done since: left without a word it goes again, with its undo step,
    /// so the day keeps its invitation. In a record with nothing else to save (`holdsSaves`), the record is
    /// not saved until that first word.
    @ObservationIgnored private var newNote: (id: UUID, generation: Int, holdsSaves: Bool)?
    func markNewNote(_ id: UUID, holdsSaves: Bool) { newNote = (id, notebookEditGeneration, holdsSaves) }
    var waitsOnNewNote: Bool { newNote.map { $0.holdsSaves && $0.generation == notebookEditGeneration } ?? false }
    func dropNewNoteIfEmpty(undoManager: UndoManager?) {
        guard let note = newNote else { return }
        newNote = nil
        guard note.generation == notebookEditGeneration, var next = notebook,
              let cell = notebookEditingCells.first(where: { $0.id == note.id }), cell.kind == .note,
              cell.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              cell.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let undoManager, undoManager.canUndo, !undoManager.isUndoing, !undoManager.isRedoing, undoManager.undoActionName == String(localized: "글 추가") {
            undoManager.undo()
        } else if (try? next.remove(cellID: note.id)) != nil {
            setNotebook(next, undoManager: nil, name: "")
        }
    }
    func updateNotebookCell(_ cell: JournalCell, undoManager: UndoManager?) throws {
        guard var next=notebook,next.cells.contains(where:{$0.id==cell.id}) else {throw JournalError.invalid(String(localized: "편집할 글을 찾을 수 없습니다."))}
        let typing = Self.typingRun(from: notebookEditingCells.first {$0.id==cell.id}, to: cell)
        do {
            // A keystroke changes one title or text: only that is checked, not the whole record again.
            if typing != nil {try next.updateText(cellID:cell.id,title:cell.title,text:cell.text)}
            else {try next.update(cell);try next.validate(in:baseline.sources)}
            var pending=notebookCellEdits;pending.removeValue(forKey:cell.id)
            setNotebook(next,pending:pending,undoManager:undoManager,name:String(localized: "글 입력"),typing:typing)
        } catch {
            var pending=notebookCellEdits;pending[cell.id]=cell
            if let notebook {setNotebook(notebook,pending:pending,undoManager:undoManager,name:String(localized: "글 입력"),typing:typing)}
            throw error
        }
    }
    /// The field an edit types in: only the title or only the text changed.
    private static func typingRun(from old: JournalCell?, to new: JournalCell) -> TypingRun? {
        guard let old else { return nil }
        var other = old
        if old.text != new.text { other.text = new.text; return other == new ? TypingRun(cellID: new.id, field: .text) : nil }
        if old.title != new.title { other.title = new.title; return other == new ? TypingRun(cellID: new.id, field: .title) : nil }
        return nil
    }
    private func setNotebook(_ next: JournalNotebook, pending: [UUID:JournalCell] = [:], undoManager: UndoManager?, name: String, typing: TypingRun? = nil) {
        guard let before=notebook,before != next || notebookCellEdits != pending else {return}
        let previousPending=notebookCellEdits
        // A keystroke in the field typed in just before joins that undo step, while that step is still the
        // last one: an input method's composition and a sentence come back in one or two ⌘Z. The last step's
        // name tells whether something else was done since.
        let joins = typing != nil && typing == typingRun && undoManager != nil && typingUndoManager === undoManager &&
            undoManager.map { !$0.isUndoing && !$0.isRedoing && $0.canUndo && $0.undoActionName == name } == true
        if !joins {
            undoManager?.registerUndo(withTarget:self) { [weak undoManager] target in
                MainActor.assumeIsolated {target.reopen?(target);target.setNotebook(before,pending:previousPending,undoManager:undoManager,name:name)}
            }
            undoManager?.setActionName(name)
        }
        let replaying = undoManager.map { $0.isUndoing || $0.isRedoing } ?? false
        typingRun = replaying ? nil : typing; typingUndoManager = undoManager
        notebook=next;notebookCellEdits=pending;photoIDs=next.photoIDs;knowledgeIDs=next.knowledgeIDs;visitIDs=next.visitIDs;routeIDs=next.routeIDs
        notebookEditGeneration &+= 1
    }
    func appendAI(_ preview: AIJournalAppendPreview) throws {
        guard notebook==nil else {throw JournalError.invalid(String(localized: "하루 기록의 AI 제안은 별도로 검토해야 합니다. 작성한 메모와 사진 배치를 자동으로 덮어쓰지 않습니다."))}
        guard day.id == preview.journalID, baseline.id == preview.expectedJournalRevisionID else { throw AIJournalError.staleInput }
        guard !pendingAIReviewIDs.contains(preview.reference.humanReviewID) else { return }
        let combined = narrative + (narrative.isEmpty ? "" : "\n\n") + preview.text
        guard pendingAIReviewIDs.count < 8, combined.utf8.count <= 1_048_576 else { throw JournalError.invalid(String(localized: "초안 추가 후 본문이 저장 범위를 넘습니다. 내용을 줄인 뒤 다시 추가하세요.")) }
        aiInsertions.append(AIInsertion(before: narrative, after: combined, reviewID: preview.reference.humanReviewID)); narrative = combined
    }
    func undoLastAIInsertion() {
        guard canUndoAIInsertion, let last = aiInsertions.popLast() else { return }
        narrative = last.before
    }
}

enum JournalText {
    static func day(_ date: Date, zoneID: String) -> String { formatter(zoneID).string(from: date) }
    static func date(_ day: String, zoneID: String) -> Date? { formatter(zoneID).date(from: day) }
    private static func formatter(_ zoneID: String) -> DateFormatter {
        let result = DateFormatter(); result.locale = Locale(identifier: "en_US_POSIX"); result.calendar = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: zoneID); result.dateFormat = "yyyy-MM-dd"; result.isLenient = false; return result
    }
    static func origin(_ value: JournalRevision.Origin) -> String {
        switch value { case .starter: String(localized: "자료를 모아 시작"); case .humanEdit: String(localized: "직접 편집"); case .restore: String(localized: "이전 기록 복원"); case .sourceRefresh: String(localized: "새 자료 반영") }
    }
}

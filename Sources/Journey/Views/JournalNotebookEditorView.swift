import SwiftUI
import JourneyCore

/// 일기 메뉴: the itinerary's writing from the menu bar and the keyboard. 일기 쓰기 adds a memo right after
/// the selected photo's group, in the day that photo belongs to, or at the end of the shown day when no
/// photo of the trip with a time is selected; 새 묶음 asks, in the itinerary, which photos from the
/// selected one on make a new photo block.
struct JournalInsertCommands: Commands {
    let store: ArchiveStore
    static let insert = Notification.Name("journey.itinerary.insertBlock")
    static let split = Notification.Name("journey.itinerary.splitRun")
    var body: some Commands {
        CommandMenu("일기") {
            Button("일기 쓰기") {
                if atSelectedPhoto { NotificationCenter.default.post(name: Self.insert, object: JournalCell.Kind.note.rawValue) }
                else { store.tripMenuRequest = .journalAtDayEnd }
            }
            .keyboardShortcut("t", modifiers: [.command, .option]).disabled(!canWrite)
            Button("선택한 사진에서 새 묶음 시작") { NotificationCenter.default.post(name: Self.split, object: nil) }
                .keyboardShortcut("g", modifiers: [.command, .option]).disabled(!atSelectedPhoto)
        }
    }
    /// The open trip's itinerary takes writing now.
    private var canWrite: Bool {
        guard store.navigation == "trips", !store.journalSavesWait, let workspace = store.tripWorkspace, !workspace.isHistorical else { return false }
        return workspace.revision.trip.id == store.selectedTripID
    }
    /// A photo of the trip with a time is selected: writing goes right after it.
    private var atSelectedPhoto: Bool {
        guard canWrite, let id = store.selectedPhotoID else { return false }
        return store.tripWorkspace?.photos.contains { $0.id == id && $0.time != nil } == true
    }
}

/// What the … menu of an owner's photo block does in the itinerary: merge it with the next run in time,
/// or take it apart.
struct JournalRunActions {
    let canMerge: Bool
    let merge: () -> Void
    let unmake: () -> Void
}

/// One of the owner's blocks, editable where it stands in the trip day's itinerary: a memo, or the
/// title and text of a photo block of the owner's (`run`), whose photos show right under it.
struct JournalNotebookBlock: View {
    @Bindable var draft: JournalEditorDraft
    let store: ArchiveStore
    let cell: JournalCell
    let index: Int
    /// A memo's place among the memos shown with it. Moving and merging step only among those, never
    /// past a photo block.
    var itineraryRun: (index: Int, count: Int)? = nil
    /// A photo block of the owner's: what its … menu does.
    var run: JournalRunActions? = nil
    /// A drop on the block, and what letting go there would do.
    let receive: ([String]) -> Bool
    let dropText: () -> String
    @Environment(\.undoManager) private var undoManager
    var body: some View {
        let id = cell.id
        let slot = itineraryRun ?? (index, draft.notebookEditingCells.count)
        JournalNotebookCellEditor(cell: cell, index: slot.index, count: slot.count, store: store, isRun: run != nil,
            canMerge: run?.canMerge ?? (slot.index < slot.count - 1 && [.event, .photoGroup].contains(cell.kind)),
            invalid: draft.notebookCellEdits[id] != nil,
            autofocus: draft.focusCellID == id, didAutofocus: { draft.focusCellID = nil },
            update: { changed in
                do { try draft.updateNotebookCell(changed, undoManager: undoManager); store.journalError = "" }
                catch { store.journalError = error.localizedDescription }
            },
            endTyping: {
                draft.endTyping()
                // Leaving a field saves what it holds without waiting for the pause.
                if draft.isDirty, !draft.waitsOnNewNote, !draft.hasInvalidNotebookEdits, !store.journalSavesWait, !store.journalSaving, store.journalError.isEmpty,
                   !store.showsJournalCloseConfirmation { store.saveJournalEditor() }
            },
            left: { draft.dropNewNoteIfEmpty(undoManager: undoManager) },
            move: { destination in
                if let run = itineraryRun { edit(String(localized: "순서 바꾸기")) { try $0.moveInItinerary(cellID: id, by: destination - run.index) } }
                else { edit(String(localized: "순서 바꾸기")) { try $0.move(cellID: id, to: destination) } }
            },
            remove: {
                if let run { run.unmake() } else { edit(String(localized: "지우기")) { _ = try $0.remove(cellID: id) } }
            },
            merge: {
                if let run { run.merge() }
                else if itineraryRun != nil { edit(String(localized: "사진 묶음 합치기")) { try $0.mergeInItinerary(cellID: id) } }
                else { edit(String(localized: "사진 묶음 합치기")) { try $0.mergeWithNext(cellID: id) } }
            },
            receive: receive, dropText: dropText)
    }
    private func edit(_ name: String,_ operation: (inout JournalNotebook) throws -> Void) {
        draft.edit(name,store:store,undoManager:undoManager,operation)
    }
}

/// Saves the record being written two seconds after the last change, without locking the window.
private struct JournalAutosave: ViewModifier {
    let draft: JournalEditorDraft
    let store: ArchiveStore
    func body(content: Content) -> some View {
        content
            .task(id:"\(draft.notebookEditGeneration):\(store.journalSavesWait):\(store.journalSaving):\(store.journalError.isEmpty):\(store.showsJournalCloseConfirmation)") {
                guard draft.notebook != nil,draft.isDirty,!draft.waitsOnNewNote,!draft.hasInvalidNotebookEdits,!store.journalSavesWait,store.journalError.isEmpty,
                      !store.showsJournalCloseConfirmation else {return}
                do {try await Task.sleep(for:.seconds(2));try Task.checkCancellation()}catch{return}
                if draft.isDirty,!draft.waitsOnNewNote,!draft.hasInvalidNotebookEdits,!store.journalSavesWait,!store.journalSaving,store.journalError.isEmpty, !store.showsJournalCloseConfirmation {store.saveJournalEditor()}
            }
            .onChange(of:draft.hasInvalidNotebookEdits) {if !draft.hasInvalidNotebookEdits {store.journalError=""}}
    }
}
extension View {
    func journalAutosave(_ draft: JournalEditorDraft, store: ArchiveStore) -> some View { modifier(JournalAutosave(draft: draft, store: store)) }
}

extension JournalEditorDraft {
    /// Applies one undoable block edit; a rejected edit is reported on the journal's error line.
    @discardableResult func edit(_ name: String, store: ArchiveStore, undoManager: UndoManager?, _ operation: (inout JournalNotebook) throws -> Void) -> Bool {
        do {try editNotebook(undoManager:undoManager,name:name,operation);store.journalError="";return true}
        catch {store.journalError=error.localizedDescription;return false}
    }

    enum DragItem { case cell(UUID), photos([UUID]) }
    static func dragItem(_ items: [String]) throws -> DragItem {
        guard items.count==1,let item=items.first,item.utf8.count<=400_000 else {throw JournalError.invalid(String(localized: "이 기록의 사진이나 글을 끌어오세요."))}
        if item.hasPrefix("journey-cell:"),let id=UUID(uuidString:String(item.dropFirst("journey-cell:".count))) {return .cell(id)}
        if item.hasPrefix("journey-photos:") {
            let parts=item.dropFirst("journey-photos:".count).split(separator:",",omittingEmptySubsequences:false)
            let ids=parts.compactMap {UUID(uuidString:String($0))}
            guard !ids.isEmpty,ids.count==parts.count else {throw JournalError.invalid(String(localized: "이 기록에 있는 사진을 선택하세요."))}
            return .photos(ids)
        }
        throw JournalError.invalid(String(localized: "이 기록의 사진이나 글을 끌어오세요."))
    }
    /// A memo dropped on another memo takes its place in the record. A photo block stays where its photos
    /// were taken, so only memos move this way.
    func receive(_ id: UUID, into cellID: UUID, store: ArchiveStore, undoManager: UndoManager?) -> Bool {
        accept(store: store) {
            try editNotebook(undoManager:undoManager,name:String(localized: "끌어서 배치")) {notebook in
                guard let target=notebook.cells.firstIndex(where:{$0.id==cellID}), notebook.cells.contains(where:{$0.id==id && $0.photoIDs.isEmpty}) else {
                    throw JournalError.invalid(String(localized: "사진 묶음은 촬영 순서대로 놓입니다. 글만 끌어 옮길 수 있습니다."))
                }
                try notebook.move(cellID:id,to:target)
            }
        }
    }
    /// A memo dropped on the line in front of the photo `before` (at the day's end without one) moves there.
    func receiveMemo(_ id: UUID, before photoID: UUID?, store: ArchiveStore, undoManager: UndoManager?) -> Bool {
        let times = store.itineraryPhotoTimes
        return accept(store: store) {
            try editNotebook(undoManager:undoManager,name:String(localized: "끌어서 배치")) {notebook in try notebook.moveInItinerary(cellID:id,before:photoID,times:times)}
        }
    }
    private func accept(store: ArchiveStore, _ work: () throws -> Void) -> Bool {
        do {try work();store.journalError="";JournalDragDiagnostics.result(accepted:true);return true}
        catch {store.journalError=error.localizedDescription;JournalDragDiagnostics.result(accepted:false);return false}
    }
}

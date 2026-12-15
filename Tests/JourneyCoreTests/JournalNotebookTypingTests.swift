import Foundation
import Testing
@testable import JourneyCore

/// Typing checks only the piece typed in, and must give what a full update gives.
struct JournalNotebookTypingTests {
    @Test func typingGivesWhatAFullUpdateGives() throws {
        let photo = UUID()
        let group = JournalCell(kind: .photoGroup, title: "항구", photoIDs: [photo], coverPhotoID: photo, origin: .sourceDraft)
        let note = JournalCell(kind: .note, text: "아침")
        let notebook = try JournalNotebook(cells: [group, note])
        var typed = notebook, updated = notebook
        try typed.updateText(cellID: group.id, title: "항구 산책", text: "배를 탔다")
        var changed = group; changed.title = "항구 산책"; changed.text = "배를 탔다"
        try updated.update(changed)
        #expect(typed == updated)
        #expect(typed.cells[0].origin == .human)
    }

    @Test func typingKeepsEachLimit() throws {
        let heading = JournalCell(kind: .heading, title: "섬")
        let note = JournalCell(kind: .note, text: String(repeating: "a", count: 600_000))
        var notebook = try JournalNotebook(cells: [heading, note, JournalCell(kind: .note, text: String(repeating: "b", count: 700_000)),
            JournalCell(kind: .note, text: String(repeating: "c", count: 700_000))])
        let before = notebook
        #expect(throws: JournalError.self) { try notebook.updateText(cellID: heading.id, title: "  ", text: "") }
        #expect(throws: JournalError.self) { try notebook.updateText(cellID: heading.id, title: String(repeating: "가", count: 600), text: "") }
        // The record's text as a whole stays within 2 MB.
        #expect(throws: JournalError.self) { try notebook.updateText(cellID: note.id, title: "", text: String(repeating: "a", count: 700_000)) }
        #expect(throws: JournalError.self) { try notebook.updateText(cellID: UUID(), title: "", text: "") }
        #expect(notebook == before)
    }
}

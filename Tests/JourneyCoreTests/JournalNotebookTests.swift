import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(PDFKit)
import PDFKit
#endif
import Testing
@testable import JourneyCore

struct JournalNotebookTests {
    @Test func movingPhotosPreservesEmptyEventsNotesOrderAndCoversWhileSplitMergeRemainRecoverable() throws {
        let a=UUID(),b=UUID(),c=UUID(),route=UUID()
        let airport=JournalCell(kind:.event,title:"중앙역",text:"직접 쓴 출국 기억",photoIDs:[a,b],coverPhotoID:b,routeIDs:[route])
        let meal=JournalCell(kind:.photoGroup,title:"탑승 전 식사",text:"직접 쓴 식사 기억",photoIDs:[c],coverPhotoID:c)
        var notebook=try JournalNotebook(cells:[airport,meal])
        let original=notebook
        try notebook.movePhotos([c],to:airport.id,at:1)
        #expect(notebook.cells[0].photoIDs==[a,c,b] && notebook.cells[0].coverPhotoID==b)
        #expect(notebook.cells[1].photoIDs.isEmpty && notebook.cells[1].title==meal.title && notebook.cells[1].text==meal.text)
        try notebook.split(cellID:airport.id,before:c,title:"탑승 대기")
        #expect(notebook.cells[0].photoIDs==[a] && notebook.cells[0].coverPhotoID==a)
        #expect(notebook.cells[1].photoIDs==[c,b] && notebook.cells[1].routeIDs.isEmpty)
        try notebook.mergeWithNext(cellID:airport.id)
        #expect(notebook.photoIDs==[a,c,b] && notebook.cells[0].text.contains("직접 쓴 출국 기억") && notebook.cells[0].text.contains("탑승 대기"))
        let note=JournalCell(kind:.note,text:"사이에 남긴 메모")
        try notebook.insert(note,at:1);try notebook.move(cellID:meal.id,to:0)
        #expect(notebook.cells.map(\.id)==[meal.id,airport.id,note.id] && notebook.routeIDs==[route])
        let undone=original
        #expect(undone.cells==[airport,meal] && notebook.cells[0].text==meal.text)
        #expect(try JSONDecoder().decode(JournalNotebook.self,from:JSONEncoder().encode(notebook))==notebook)
    }
    @Test func reorderingTheCoverWithinItsOwnGroupPreservesTheHumanCoverChoice() throws {
        let a=UUID(),b=UUID(),c=UUID(),cell=JournalCell(kind:.photoGroup,photoIDs:[])
        var group=cell;group.photoIDs=[a,b,c];group.coverPhotoID=b
        var notebook=try JournalNotebook(cells:[group])
        try notebook.movePhotos([b],to:group.id,at:2)
        #expect(notebook.photoIDs==[a,c,b] && notebook.cells[0].coverPhotoID==b)
        try notebook.movePhotos([b],to:group.id)
        #expect(notebook.cells[0].coverPhotoID==b)
    }

    @Test func invalidMovesAndMalformedDocumentsCannotPartiallyChangeTheStory() throws {
        let photo=UUID(),group=JournalCell(kind:.photoGroup,photoIDs:[]),note=JournalCell(kind:.note,text:"남길 메모")
        let source=JournalCell(kind:.event,photoIDs:[photo],coverPhotoID:photo)
        var notebook=try JournalNotebook(cells:[source,group,note]);let before=notebook
        #expect(throws:(any Error).self) {try notebook.movePhotos([photo],to:note.id)}
        #expect(throws:(any Error).self) {try notebook.movePhotos([photo,photo],to:group.id)}
        #expect(throws:(any Error).self) {try notebook.movePhotos([UUID()],to:group.id)}
        #expect(throws:(any Error).self) {try notebook.movePhotos([photo],to:group.id,at:2)}
        #expect(throws:(any Error).self) {try notebook.insert(source,at:0)}
        #expect(notebook==before)
        #expect(throws:(any Error).self) {try JournalNotebook(cells:[.init(kind:.note,photoIDs:[photo])])}
        #expect(throws:(any Error).self) {try JournalNotebook(cells:[.init(kind:.photoGroup,photoIDs:[photo],coverPhotoID:UUID())])}
        let encoded=try JSONEncoder().encode(JournalNotebook(cells:[source]))
        var object=try #require(JSONSerialization.jsonObject(with:encoded) as? [String:Any])
        let cells=try #require(object["cells"] as? [[String:Any]]);object["cells"]=cells+cells
        #expect(throws:(any Error).self) {try JSONDecoder().decode(JournalNotebook.self,from:JSONSerialization.data(withJSONObject:object))}
    }

    private func setup(_ f: ArchiveFixture) async throws -> (LibrarySession,JournalWorkspace) {
        _ = try f.photo("Airport.jpg");_ = try f.photo("Meal.jpg");_ = try f.photo("Gate.jpg")
        let library=try LibrarySession.create(at:f.library,title:"Generated notebook")
        _ = try await library.reference(folder:f.source)
        let photos=try await library.snapshot().photos
        let trip=try await library.saveTrip(title:"Generated trip",start:TripTests.start,end:TripTests.start.addingTimeInterval(86400),timeZoneID:"UTC",photoIDs:photos.map(\.id),evidenceSourceIDs:[])
        return (library,try await library.startJournalDay(tripID:trip.trip.id,day:"2026-06-14"))
    }

    @Test func notebookSavesAndReopensWithoutChangingCaptureGPSOrFrozenEvidenceAndLegacyRecordsStillDecode() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,initial)=try await setup(f)
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let photosBefore=try db.rows("SELECT * FROM photos ORDER BY rowid")
        let bytesBefore=try FileDigest.sha256(of:f.source.appendingPathComponent("Airport.jpg"))
        let initialData=try JSONEncoder().encode(initial.revision)
        #expect(try JSONDecoder().decode(JournalRevision.self,from:initialData).cells==nil)
        let photos=initial.revision.photoIDs;#expect(photos.count==3)
        var notebook=try JournalNotebook(cells:[.init(kind:.heading,title:"중앙역"),
            .init(kind:.event,title:"출국 전",photoIDs:Array(photos.prefix(2))),.init(kind:.photoGroup,title:"탑승 전 식사",photoIDs:[photos[2]])])
        let first=notebook.cells[1].id;try notebook.movePhotos([photos[2]],to:first)
        try notebook.insert(.init(kind:.note,text:"개인 메모 그대로"),at:2)
        let saved=try await library.saveJournalNotebook(journalID:initial.day.id,expectedRevisionID:initial.revision.id,title:"내 여행기",notebook:notebook)
        let reopened=try LibrarySession.open(at:f.library)
        let workspace=try await reopened.journalWorkspace(journalID:initial.day.id)
        #expect(workspace.revision.id==saved.id && workspace.revision.cells==notebook.cells)
        #expect(saved.sources==initial.revision.sources && saved.sourceSignature==initial.revision.sourceSignature)
        #expect(saved.photoIDs==notebook.photoIDs && saved.narrative==initial.revision.narrative)
        #expect(try db.rows("SELECT * FROM photos ORDER BY rowid")==photosBefore)
        #expect(try FileDigest.sha256(of:f.source.appendingPathComponent("Airport.jpg"))==bytesBefore)
        #expect(try await reopened.temporalSnapshot().locationRevisions.isEmpty)
        // Legacy title-only edits preserve cells; flat curation cannot silently overwrite them.
        let renamed=try await reopened.saveJournalDay(journalID:initial.day.id,expectedRevisionID:saved.id,title:"바뀐 제목",narrative:saved.narrative,
            photoIDs:saved.photoIDs,knowledgeIDs:saved.knowledgeIDs,visitIDs:saved.visitIDs)
        #expect(renamed.cells==saved.cells)
        await #expect(throws:(any Error).self) {try await reopened.saveJournalDay(journalID:initial.day.id,expectedRevisionID:renamed.id,title:"잘못된 평면 편집",narrative:"덮어쓸 글",photoIDs:[],knowledgeIDs:[],visitIDs:[])}
    }

    @Test func conflictsForeignReferencesFailedWritesRefreshAndRestorePreserveHumanCellDecisions() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,initial)=try await setup(f)
        var notebook=try JournalNotebook(revision:initial.revision)
        try notebook.insert(.init(kind:.note,text:"다른 자료가 바뀌어도 남길 글"),at:0)
        let saved=try await library.saveJournalNotebook(journalID:initial.day.id,expectedRevisionID:initial.revision.id,title:"Saved",notebook:notebook)
        let other=try LibrarySession.open(at:f.library)
        await #expect(throws:(any Error).self) {try await other.saveJournalNotebook(journalID:initial.day.id,expectedRevisionID:initial.revision.id,title:"Stale",notebook:notebook)}
        let foreign=try JournalNotebook(cells:[.init(kind:.photoGroup,photoIDs:[UUID()])])
        await #expect(throws:(any Error).self) {try await library.saveJournalNotebook(journalID:initial.day.id,expectedRevisionID:saved.id,title:"Foreign",notebook:foreign)}
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let before=try db.rows("SELECT * FROM entities ORDER BY rowid")
        try db.execute("CREATE TRIGGER generated_notebook_failure BEFORE INSERT ON entities WHEN NEW.kind='journalRevision' BEGIN SELECT RAISE(ABORT,'generated notebook write failure'); END")
        await #expect(throws:(any Error).self) {try await library.saveJournalNotebook(journalID:initial.day.id,expectedRevisionID:saved.id,title:"Failure",notebook:notebook)}
        #expect(try db.rows("SELECT * FROM entities ORDER BY rowid")==before)
        try db.execute("DROP TRIGGER generated_notebook_failure")
        let photo=try #require(saved.photoIDs.first)
        _ = try await library.correctClock(photoIDs:[photo],parameters:.init(offsetSeconds:120),reason:"Generated changed source")
        let refresh=try await library.previewJournalSourceRefresh(journalID:initial.day.id)
        let refreshed=try await library.refreshJournalSources(journalID:initial.day.id,expectedRevisionID:saved.id,expectedSourceSignature:refresh.sourceSignature)
        #expect(refreshed.cells==saved.cells && refreshed.narrative==saved.narrative)
        let legacy=try await library.restoreJournalRevision(revisionID:initial.revision.id,expectedRevisionID:refreshed.id)
        #expect(legacy.cells==nil)
        let restored=try await library.restoreJournalRevision(revisionID:saved.id,expectedRevisionID:legacy.id)
        #expect(restored.cells==saved.cells && restored.sources==saved.sources)
    }

#if canImport(PDFKit)
    @Test func exportPrintsPhotoBlocksInCaptureOrderWithTheMemoBeforeItsPhotoAndSearchFindsHumanNotes() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,initial)=try await setup(f)
        let ids=initial.revision.photoIDs
        let notebook=try JournalNotebook(cells:[.init(kind:.event,title:"첫 장소 제목검증",photoIDs:[ids[2]]),
            .init(kind:.note,text:"사진 사이에 넣은 메모검증"),.init(kind:.event,title:"마지막 장소 제목검증",photoIDs:[ids[0],ids[1]])])
        let saved=try await library.saveJournalNotebook(journalID:initial.day.id,expectedRevisionID:initial.revision.id,title:"편집한 여행기",notebook:notebook)
        let book=try await library.prepareBook(tripID:initial.day.tripID,journalIDs:[initial.day.id],title:"편집 순서 검증",layout:.journal,includesMap:false)
        let result=try await library.renderBook(book,fontDirectory:BookExportTests().fonts)
        // Every photo block is a run of the day in capture order: the block saved first in the record prints
        // after the one whose photos were taken earlier, and the memo stays in front of the photo it preceded.
        #expect(result.assets.map(\.photoID)==[ids[0],ids[1],ids[2]])
        let text=try #require(PDFDocument(data:result.data)?.string)
        let first=try #require(text.range(of:"첫 장소 제목검증")),memo=try #require(text.range(of:"사진 사이에 넣은 메모검증")),last=try #require(text.range(of:"마지막 장소 제목검증"))
        #expect(memo.lowerBound<last.lowerBound && last.lowerBound<first.lowerBound)
        #expect(try await library.journalSnapshot().matching("메모검증").first?.revision.id==saved.id)
        #expect(try await library.journalSnapshot().matching("마지막 장소").count==1)
    }
#endif
#if canImport(PDFKit)
    @Test func exportPrintsAMarkdownMemoAsTextAndItsPastedImage() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,initial)=try await setup(f)
        let pixels=try #require(CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),
            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let png=NSMutableData()
        let destination=try #require(CGImageDestinationCreateWithData(png as CFMutableData,"public.png" as CFString,1,nil))
        CGImageDestinationAddImage(destination,pixels,nil);#expect(CGImageDestinationFinalize(destination))
        let stored=try library.storeJournalAttachment(png as Data,fileExtension:"png")
        let missing="\(UUID().uuidString).png"
        let memo="# 공항 메모\n- [x] **짐** 찾기\n[탑승권](journey-attachment:\(missing.dropLast(3))pdf)\n" +
            JournalAttachment.markdown(id:stored,name:"게이트.png") + "\n" + JournalAttachment.markdown(id:missing,name:"사라진 사진.png")
        let notebook=try JournalNotebook(cells:[.init(kind:.note,text:memo)])
        _=try await library.saveJournalNotebook(journalID:initial.day.id,expectedRevisionID:initial.revision.id,title:"메모 출력",notebook:notebook)
        let book=try await library.prepareBook(tripID:initial.day.tripID,journalIDs:[initial.day.id],title:"메모 출력 검증",layout:.journal,includesMap:false)
        let text=try #require(PDFDocument(data:try await library.renderBook(book,fontDirectory:BookExportTests().fonts).data)?.string)
        #expect(text.contains("공항 메모") && text.contains("☑ 짐 찾기") && text.contains("탑승권"))
        #expect(!text.contains("journey-attachment") && !text.contains("**") && !text.contains("# 공항"))
        #expect(text.contains("사라진 사진.png") && !text.contains("게이트.png"))
    }
#endif
    @Test func notebookMemoryForAIAssistanceUsesCurrentCellsAndNeverHiddenLegacyText() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,initial)=try await setup(f)
        let legacy=try await library.saveJournalDay(journalID:initial.day.id,expectedRevisionID:initial.revision.id,title:"Legacy",narrative:"예전에 쓴 뒤 교체한 본문",
            photoIDs:initial.revision.photoIDs,knowledgeIDs:[],visitIDs:[])
        let notebook=try JournalNotebook(cells:[.init(kind:.heading,title:"수정한 장소 제목"),.init(kind:.note,text:"지금 화면에 보이는 수정한 기억")])
        let saved=try await library.saveJournalNotebook(journalID:initial.day.id,expectedRevisionID:legacy.id,title:"Current",notebook:notebook)
        #expect(saved.narrative==legacy.narrative && !saved.storyText.contains(legacy.narrative))
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let before=try db.rows("SELECT * FROM entities ORDER BY rowid")
        let input=try await library.prepareAIJournalInput(journalID:initial.day.id,question:"현재 기억 검토")
        #expect(input.context.memory?.excerpt=="수정한 장소 제목\n\n지금 화면에 보이는 수정한 기억")
        #expect(input.context.memory?.excerpt.contains(legacy.narrative)==false)
        let withoutMemory=try await library.prepareAIJournalInput(journalID:initial.day.id,question:"자료만 검토",includeNarrative:false)
        #expect(withoutMemory.context.memory==nil && !withoutMemory.context.includesNarrative)
        #expect(try db.rows("SELECT * FROM entities ORDER BY rowid")==before)
    }
}

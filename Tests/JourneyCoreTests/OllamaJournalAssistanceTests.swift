import Foundation
import Testing
@testable import JourneyCore

struct OllamaJournalAssistanceTests {
    func input() async throws -> AIJournalInput {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, source, photo, visit, day) = try await JournalTests().setup(fixture)
        let journal = try await library.startJournalDay(tripID: trip, day: day)
        _ = try await library.saveJournalDay(journalID: journal.day.id, expectedRevisionID: journal.revision.id, title: "합성 하루", narrative: "직접 쓴 합성 기억입니다. 이곳의 조용한 분위기가 기억납니다.",
            photoIDs: [photo], knowledgeIDs: [source], visitIDs: [visit])
        return try await library.prepareAIJournalInput(journalID: journal.day.id, question: "기억을 떠올릴 질문과 짧은 초안")
    }
    func content(_ input: AIJournalInput) -> [String: Any] {
        ["paragraphs": [["text": "직접 남긴 기억에는 조용한 분위기가 담겨 있다.", "citations": [["kind": "memory", "id": input.context.journalRevisionID.uuidString]]]],
         "questions": ["그때 가장 먼저 눈에 들어온 것은 무엇인가요?"], "limitations": ["개인 감정과 실제 방문은 제공한 기록 밖에서 확인하지 않았습니다."]]
    }
    @Test func exactTextOnlyLocalJournalPayloadHasSeparateFeatureAndManifest() async throws {
        let input = try await input(), report = OllamaPhotoAnalysisTests().report(name: "gemma4:12b")
        let prepared = try OllamaJournalAssistance.prepare(input: input, report: report, endpoint: URL(string: "http://127.0.0.1:11434")!)
        #expect(prepared.request.feature == .journal && prepared.request.model == "gemma4:12b")
        #expect(prepared.inputFingerprint == input.fingerprint && prepared.request.contextSHA256 == AIContentDigest.sha256(prepared.body))
        let object = try #require(JSONSerialization.jsonObject(with: prepared.body) as? [String: Any]), messages = try #require(object["messages"] as? [[String: Any]])
        #expect(object["tools"] == nil && object["stream"] as? Bool == false && object["think"] as? Bool == false)
        #expect(messages.allSatisfy { $0["images"] == nil })
        #expect(messages.last?["content"] as? String == String(decoding: try input.context.canonicalData(), as: UTF8.self))
        #expect(throws: (any Error).self) { try OllamaJournalAssistance.prepare(input: input, report: report, endpoint: URL(string: "https://example.org")!) }
        #expect(throws: (any Error).self) { try OllamaJournalAssistance.prepare(input: input, report: OllamaPhotoAnalysisTests().report(remote: true), endpoint: URL(string: "http://localhost:11434")!) }
    }
    @Test func paragraphsUseTypedKnownCitationsAndCannotSmuggleWritesOrInternalIDsIntoProse() async throws {
        let input = try await input(), helper = OllamaPhotoAnalysisTests()
        let result = try OllamaJournalAssistance.decode(helper.envelope(content: content(input)), expectedModel: helper.report().model.name, context: input.context)
        #expect(result.paragraphs.first?.citations.first?.kind == .memory)
        #expect(result.draftText == "직접 남긴 기억에는 조용한 분위기가 담겨 있다.")
        var changes: [[String: Any]] = []
        var unknown = content(input); unknown["visited"] = true; changes.append(unknown)
        for citation in [["kind": "memory", "id": UUID().uuidString], ["kind": "research", "id": input.context.journalRevisionID.uuidString]] {
            var bad = content(input); bad["paragraphs"] = [["text": "잘못된 인용", "citations": [citation]]]; changes.append(bad)
        }
        var writes = content(input); writes["paragraphs"] = [["text": "임의 방문", "citations": [["kind": "memory", "id": input.context.journalRevisionID.uuidString]], "latitude": 37]]; changes.append(writes)
        var proseID = content(input); proseID["questions"] = [input.context.journalRevisionID.uuidString]; changes.append(proseID)
        var noCitation = content(input); noCitation["paragraphs"] = [["text": "근거 없는 감정", "citations": []]]; changes.append(noCitation)
        for bad in changes {
            #expect(throws: (any Error).self) { try OllamaJournalAssistance.decode(helper.envelope(content: bad), expectedModel: helper.report().model.name, context: input.context) }
        }
        #expect(throws: (any Error).self) { try OllamaJournalAssistance.decode(helper.envelope(content: content(input), reason: "length"), expectedModel: helper.report().model.name, context: input.context) }
    }
    @Test func anEmptyJournalCanOnlyReturnQuestionsAndLimitations() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, _) = try await ItineraryTests().setup(fixture)
        let journal = try await library.startJournalDay(tripID: trip.trip.id, day: "2027-05-01")
        let input = try await library.prepareAIJournalInput(journalID: journal.day.id, question: "기억 질문"), helper = OllamaPhotoAnalysisTests()
        let empty: [String: Any] = ["paragraphs": [], "questions": ["기억나는 사진이나 메모가 있나요?"], "limitations": ["제공된 하루 내용이 없습니다."]]
        #expect(try OllamaJournalAssistance.decode(helper.envelope(content: empty), expectedModel: helper.report().model.name, context: input.context).draftText.isEmpty)
        let invented: [String: Any] = ["paragraphs": [["text": "즐거운 여행이었다.", "citations": [["kind": "memory", "id": journal.revision.id.uuidString]]]], "questions": [], "limitations": ["자료 없음"]]
        #expect(throws: (any Error).self) { try OllamaJournalAssistance.decode(helper.envelope(content: invented), expectedModel: helper.report().model.name, context: input.context) }
    }
}

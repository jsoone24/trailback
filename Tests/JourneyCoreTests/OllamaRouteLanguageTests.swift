import Foundation
import Testing
@testable import JourneyCore

struct OllamaRouteLanguageTests {
    @Test func twoPointCorrectionDispatchesAndCannotPromoteTheStartToATransfer() throws {
        let start = UUID(), end = UUID(), time = Date(timeIntervalSince1970: 1_700_000_000)
        let instruction = "끝 지점까지 걸었어. 공원을 지나지 않았어."
        let context = try AIRouteLanguageContext(version: "recall-route-language-input-v1", tripID: UUID(), tripRevisionID: UUID(),
            analysisID: UUID(), analysisSignature: "fixture", movementID: UUID(), fullInputDigest: "fixture", originalPointCount: 2,
            points: [.init(id: start, index: 0, time: time, coordinate: .init(latitude: 10.0600, longitude: 20.0600), label: nil, localTime: "12:00"),
                     .init(id: end, index: 1, time: time.addingTimeInterval(1200), coordinate: .init(latitude: 10.0505, longitude: 20.0560), label: nil, localTime: "12:20")],
            currentStages: [.init(endObservationID: end, mode: .unknown)], instruction: instruction, sourceDigests: [:], timeZoneID: "Etc/GMT+5")
        let input = try AIRouteLanguageInput(context: context)
        let prepared = try OllamaRouteLanguage.prepare(input: input, report: OllamaPhotoAnalysisTests().report(name: "gemma4:12b"),
            endpoint: #require(URL(string: "http://127.0.0.1:11434")))
        // Exercise the actual dispatch admission parser without starting a request.
        let call = try OllamaPreparedCall(request: prepared.request, body: prepared.body)
        call.cancel()

        func response(transfers: [[String: String]], conditions: [String]) throws -> Data {
            let body = try JSONSerialization.data(withJSONObject: ["transfers": transfers, "finalMode": TravelMode.walking.rawValue,
                                                                    "unresolvedConditions": conditions])
            return try JSONSerialization.data(withJSONObject: ["model": "gemma4:12b", "done": true, "done_reason": "stop",
                "message": ["role": "assistant", "content": String(decoding: body, as: UTF8.self)], "eval_count": 50, "prompt_eval_count": 200])
        }
        let valid = try OllamaRouteLanguage.decode(response(transfers: [], conditions: ["공원을 지나지 않았어"]),
                                                   expectedModel: "gemma4:12b", context: context)
        #expect(valid.stages == [.init(endObservationID: end, mode: .walking)])
        #expect(valid.questions.first?.contains("공원을 지나지 않았어") == true)
        #expect(valid.explanation.contains("아직 바뀌지 않았습니다"))
        #expect(throws: AIJournalError.self) {
            try OllamaRouteLanguage.decode(response(transfers: [["endObservationID": start.uuidString, "mode": TravelMode.unknown.rawValue]], conditions: []),
                                           expectedModel: "gemma4:12b", context: context)
        }
        #expect(throws: AIJournalError.self) {
            try OllamaRouteLanguage.decode(response(transfers: [], conditions: ["지하철역을 찾지 못했어"]),
                                           expectedModel: "gemma4:12b", context: context)
        }
    }
}

import Foundation
import Testing
@testable import JourneyCore

/// The fast trip revision reader gives what `JSONDecoder` gives, or declines so that it decodes the row.
struct FastTripJSONTests {
    private static let id = "4E7294B4-74E1-4320-8FEF-09E0E3784BB1"
    private func agrees(_ text: String, answers: Bool) throws {
        let row = Data(text.utf8)
        let slow = try JSONDecoder().decode(TripRevision.self, from: row)
        let fast = TripRevision.fastDecode(row)
        #expect((fast != nil) == answers)
        if let fast { #expect(fast == slow) }
    }
    @Test func plainRowsAreReadTheSameWay() throws {
        let trip = #"{"id":"\#(Self.id)","title":"서울","start":780000000,"end":780086400,"timeZoneID":"Asia/Seoul","photoIDs":["\#(Self.id)","\#(Self.id.lowercased())"],"evidenceSourceIDs":[]}"#
        try agrees(#"{"id":"\#(Self.id)","trip":\#(trip),"createdAt":780000000.5}"#, answers: true)
        try agrees(#"{"id":"\#(Self.id)","trip":\#(trip),"createdAt":780000000,"supersedesID":"\#(Self.id)","removedAt":780000001}"#, answers: true)
    }
    @Test func aUUIDInAnotherSpellingGoesThroughUUIDInit() throws {
        let compact = Self.id.replacingOccurrences(of: "-", with: "")
        let trip = #"{"id":"\#(Self.id)","title":"t","start":1,"end":2,"timeZoneID":"UTC","photoIDs":["\#(compact)"],"evidenceSourceIDs":[]}"#
        let row = #"{"id":"\#(Self.id)","trip":\#(trip),"createdAt":3}"#
        #expect((try? JSONDecoder().decode(TripRevision.self, from: Data(row.utf8))) == nil)
        #expect(TripRevision.fastDecode(Data(row.utf8)) == nil)
    }
}

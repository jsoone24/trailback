import Foundation
import Testing
@testable import JourneyCore

/// The fast journal revision reader gives what `JSONDecoder` gives (compared by the sorted-key JSON each encodes to), or declines.
struct FastJournalJSONTests {
    private static let id = "4E7294B4-74E1-4320-8FEF-09E0E3784BB1"
    private static let moment = #"{"photoID":"\#(id)","time":780000000,"coordinate":{"latitude":35.68,"longitude":139.76},"locationBasis":"embedded"}"#
    private static func cell(_ extra: String = "") -> String {
        #"{"id":"\#(id)","kind":"event","title":"t","text":"x","photoIDs":["\#(id)"],"knowledgeIDs":[],"visitIDs":[],"routeIDs":[],"origin":"human"\#(extra)}"#
    }
    private static func revision(cells: String, origin: String = "starter") -> String {
        #"{"id":"\#(id)","journalID":"\#(id)","title":"t","narrative":"","photoIDs":["\#(id)"],"knowledgeIDs":[],"visitIDs":[],"routeIDs":[],"sources":{"version":"v2","tripRevisionID":"\#(id)","tripTitle":"t","photos":[\#(moment)],"knowledge":[],"visits":[]},"cells":\#(cells),"origin":"\#(origin)","createdAt":780000000}"#
    }
    private func agrees(_ text: String, answers: Bool) throws {
        let row = Data(text.utf8), encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let slow = try JSONDecoder().decode(JournalRevision.self, from: row)
        let fast = JournalRevision.fastDecode(row)
        #expect((fast != nil) == answers)
        if let fast { #expect(try encoder.encode(fast) == encoder.encode(slow)) }
    }
    @Test func plainRowsAreReadTheSameWay() throws {
        try agrees(Self.revision(cells: "[\(Self.cell())]"), answers: true)
        try agrees(Self.revision(cells: "null"), answers: true)
        try agrees(Self.revision(cells: "[\(Self.cell(#","ownerRun":true,"coverPhotoID":"\#(Self.id)""#))]"), answers: true)
    }
    @Test func aCellWithAMapPlacementIsDecodedBesideTheFastOnes() throws {
        try agrees(Self.revision(cells: "[\(Self.cell()),\(Self.cell(#","mapPlacement":{"spread":{}}"#))]"), answers: true)
    }
    @Test func anUnknownOriginIsLeftToJSONDecoderAndFails() {
        let row = Data(Self.revision(cells: "null", origin: "other").utf8)
        #expect(JournalRevision.fastDecode(row) == nil)
        #expect((try? JSONDecoder().decode(JournalRevision.self, from: row)) == nil)
    }
}

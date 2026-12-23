import Foundation
import Testing
@testable import JourneyCore

/// The fast readers for a saved analysis (`TripAnalysis`, `MovementCandidate`, `TripPhotoMoment`) give what `JSONDecoder` gives.
struct FastAnalysisJSONTests {
    private static let id = "4E7294B4-74E1-4320-8FEF-09E0E3784BB1"
    private static let movement = #"{"id":"\#(id)","sourceID":"\#(id)","start":780000000,"end":780003600,"pointIDs":["\#(id)"],"kind":"Movement candidate","modeAlternatives":["Walking","Rail / transit"],"method":"speed"}"#
    private static let moment = #"{"photoID":"\#(id)","time":780000000.5,"coordinate":{"latitude":35.68,"longitude":139.76},"locationBasis":"embedded"}"#

    private func agrees<T: FastRowDecodable & Equatable>(_ type: T.Type, _ text: String, answers: Bool) throws {
        let row = Data(text.utf8)
        let slow = try JSONDecoder().decode(T.self, from: row)
        let fast = T.fastDecode(row)
        #expect((fast != nil) == answers)
        if let fast { #expect(fast == slow) }
    }

    @Test func plainRowsAreReadTheSameWay() throws {
        try agrees(MovementCandidate.self, Self.movement, answers: true)
        try agrees(MovementCandidate.self, Self.movement.replacingOccurrences(of: #""kind""#, with: #""minimumDistanceMeters":12.5,"kind""#), answers: true)
        try agrees(TripPhotoMoment.self, Self.moment, answers: true)
        try agrees(TripPhotoMoment.self, Self.moment.replacingOccurrences(of: #""time":780000000.5,"#, with: ""), answers: true)
        try agrees(TripPhotoMoment.self, Self.moment.replacingOccurrences(of: #""locationBasis":"embedded""#, with: #""locationBasis":"unknown","manualAnchor":null"#), answers: true)
    }

    @Test func aMomentWithAnAnchorOrAnOutOfRangePositionIsLeftToJSONDecoder() throws {
        try agrees(TripPhotoMoment.self, Self.moment.replacingOccurrences(of: #""locationBasis":"embedded""#, with: #""locationBasis":"humanAnchor","manualAnchor":{"placeName":"A","reason":"r"}"#), answers: false)
        try agrees(TripPhotoMoment.self, Self.moment.replacingOccurrences(of: "35.68", with: "95"), answers: false)
    }

    @Test func anAnalysisMixesFastElementsWithDecodedOnes() throws {
        let anchored = Self.moment.replacingOccurrences(of: #""locationBasis":"embedded""#, with: #""locationBasis":"humanAnchor","manualAnchor":{"placeName":"A","reason":"r"}"#)
        let row = #"{"id":"\#(Self.id)","tripRevisionID":"\#(Self.id)","inputSignature":"s","generatedAt":780000000,"algorithm":"a","visits":[],"movements":[\#(Self.movement)],"photos":[\#(Self.moment),\#(anchored)],"warnings":["w"],"ruleVersion":3}"#
        try agrees(TripAnalysis.self, row, answers: true)
        let unreadable = row.replacingOccurrences(of: "Walking", with: "Teleport")
        #expect(TripAnalysis.fastDecode(Data(unreadable.utf8)) == nil)
        #expect((try? JSONDecoder().decode(TripAnalysis.self, from: Data(unreadable.utf8))) == nil)
    }
}

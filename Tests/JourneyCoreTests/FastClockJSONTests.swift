import Foundation
import Testing
@testable import JourneyCore

/// The fast clock revision reader gives what `JSONDecoder` gives, or declines so that it decodes the row.
struct FastClockJSONTests {
    private static let id = "4E7294B4-74E1-4320-8FEF-09E0E3784BB1"
    private static func row(parameters: String, extra: String = "") -> String {
        #"{"id":"\#(id)","photoID":"\#(id)","parameters":\#(parameters),"createdAt":780000000.5,"reason":"r"\#(extra)}"#
    }
    private func agrees(_ text: String, answers: Bool) throws {
        let row = Data(text.utf8)
        let slow = try JSONDecoder().decode(ClockRevision.self, from: row)
        let fast = ClockRevision.fastDecode(row)
        #expect((fast != nil) == answers)
        if let fast { #expect(fast == slow) }
    }
    @Test func plainRowsAreReadTheSameWay() throws {
        try agrees(Self.row(parameters: #"{"repeatedTime":"earlier","offsetSeconds":0,"driftPPM":0}"#), answers: true)
        try agrees(Self.row(parameters: #"{"timeZoneID":"Asia/Seoul","repeatedTime":"later","offsetSeconds":-3600.5,"driftPPM":1.5,"anchor":780000000,"recordedTimeSetAside":true}"#), answers: true)
        try agrees(Self.row(parameters: "null", extra: #","supersedesID":"\#(Self.id)""#), answers: true)
    }
    @Test func rowsTheInitWouldNormaliseAreLeftToJSONDecoder() throws {
        try agrees(Self.row(parameters: #"{"timeZoneID":"","repeatedTime":"earlier","offsetSeconds":0,"driftPPM":0}"#), answers: false)
        try agrees(Self.row(parameters: #"{"repeatedTime":"earlier","offsetSeconds":0,"driftPPM":0,"recordedTimeSetAside":false}"#), answers: false)
        try agrees(Self.row(parameters: "null", extra: #","rawCompanion":{"tripID":"\#(Self.id)","referenceID":"\#(Self.id)","rawDigest":"a","referenceDigest":"b","referencePath":"c","offset":"d","wallTime":"e"}"#), answers: false)
    }
}

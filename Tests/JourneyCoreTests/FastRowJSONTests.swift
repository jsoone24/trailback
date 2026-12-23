import Foundation
import Testing
@testable import JourneyCore

/// The fast row readers (`FastRowDecodable`) give the value `JSONDecoder` gives, or decline so that it decodes the row.
struct FastRowJSONTests {
    private static let uuid = "4E7294B4-74E1-4320-8FEF-09E0E3784BB1"
    private static let metadata = #"{"gpsTimestamp":"","capturedAt":"2025:11:02 08:00:00","orientation":1,"timezoneOffset":"+09:00","latitude":35.68,"height":193,"longitude":139.76,"width":258}"#
    private static func record(_ extra: String = "", metadata: String = metadata, issue: String? = nil) -> String {
        #"{"id":"\#(uuid)","relativePath":"IMG_0000.jpg","fingerprint":{"bytes":16793,"modified":721692800.5},"#
            + (issue.map { #""previewIssue":"\#($0)","# } ?? "") + extra
            + #""contentDigest":"4c51","metadata":\#(metadata),"sourceID":"\#(uuid)"}"#
    }

    private func agrees<T: FastRowDecodable & Equatable>(_ type: T.Type, _ text: String, answers: Bool, _ comment: Comment? = nil) {
        let row = Data(text.utf8)
        let slow = try? JSONDecoder().decode(T.self, from: row)
        let fast = T.fastDecode(row)
        #expect((fast != nil) == answers, comment)
        if let fast { #expect(slow == fast, comment) }
    }

    @Test func aPlainPhotoRowIsReadTheSameWay() {
        agrees(PhotoRecord.self, Self.record(), answers: true)
        agrees(PhotoRecord.self, Self.record(#""unknownKey":{"a":[1,2,{"b":null}],"c":"x"},"#), answers: true, "unknown keys are passed over")
        agrees(PhotoRecord.self, " " + Self.record() + "\n", answers: true, "space around the row")
    }

    @Test func nullAndMissingOptionalsAreNil() {
        let bare = #"{"width":1,"height":2,"orientation":1}"#
        agrees(PhotoMetadata.self, bare, answers: true)
        agrees(PhotoMetadata.self, #"{"width":1,"height":2,"orientation":1,"capturedAt":null,"camera":null,"latitude":null,"horizontalPositioningErrorMeters":null}"#, answers: true)
        agrees(PhotoMetadata.self, #"{"width":1,"height":2,"orientation":1,"horizontalPositioningErrorMeters":3.5,"lens":"x","gpsTimestamp":"2025:11:02 08:00:00"}"#, answers: true)
    }

    @Test func aNoFixPositionAndTheOldPreviewTextGoThroughTheSameInit() {
        let noFix = #"{"width":1,"height":1,"orientation":1,"latitude":0,"longitude":0}"#
        agrees(PhotoRecord.self, Self.record(metadata: noFix, issue: PhotoRecord.legacyPreviewUnavailable), answers: true)
        let row = Data(Self.record(metadata: noFix, issue: PhotoRecord.legacyPreviewUnavailable).utf8)
        let record = PhotoRecord.fastDecode(row)
        #expect(record?.metadata.latitude == nil)
        #expect(record?.previewIssue == PhotoRecord.previewUnavailable)
    }

    @Test func aRowThatIsNotPlainFallsBackToJSONDecoder() {
        // missing required key, value of another kind, escape, repeated key, trailing text, bad number forms, invalid UTF-8
        agrees(PhotoMetadata.self, #"{"width":1,"orientation":1}"#, answers: false, "missing height")
        agrees(PhotoMetadata.self, #"{"width":"1","height":2,"orientation":1}"#, answers: false)
        agrees(PhotoMetadata.self, #"{"width":1.0,"height":2,"orientation":1}"#, answers: false)
        agrees(PhotoMetadata.self, #"{"width":1e2,"height":2,"orientation":1}"#, answers: false)
        agrees(PhotoMetadata.self, #"{"width":01,"height":2,"orientation":1}"#, answers: false)
        agrees(PhotoMetadata.self, #"{"width":9223372036854775808,"height":2,"orientation":1}"#, answers: false)
        agrees(PhotoMetadata.self, #"{"width":1,"width":2,"height":2,"orientation":1}"#, answers: false, "repeated key")
        // An escape is read by hand when it is a plain one (what Foundation writes: "\/", "\"", "\u00e9", a surrogate pair), else left to JSONDecoder.
        agrees(PhotoMetadata.self, #"{"width":1,"height":2,"orientation":1,"camera":"a\"b"}"#, answers: true, "escaped quote")
        agrees(PhotoMetadata.self, #"{"width":1,"height":2,"orientation":1,"camera":"Asia\/Tokyo \\ \n\t"}"#, answers: true, "escaped slash")
        agrees(PhotoMetadata.self, #"{"width":1,"height":2,"orientation":1,"camera":"caf\u00e9 \ud83d\ude00 \u0041"}"#, answers: true, "unicode escapes")
        agrees(PhotoMetadata.self, #"{"width":1,"height":2,"orientation":1,"camera":"lone \ud83d"}"#, answers: false, "lone surrogate")
        agrees(PhotoMetadata.self, #"{"width":1,"height":2,"orientation":1,"camera":"bad \x"}"#, answers: false, "unknown escape")
        agrees(PhotoMetadata.self, #"{"width":1,"height":2,"orientation":1,"latitude":1e999}"#, answers: false, "not finite")
        agrees(PhotoMetadata.self, #"{"width":1,"height":2,"orientation":1,"latitude":"35"}"#, answers: false)
        agrees(PhotoMetadata.self, #"{"width":1,"height":2,"orientation":1}x"#, answers: false, "trailing text")
        agrees(PhotoMetadata.self, #"{"width":1,"height":2,"orientation":1,}"#, answers: false, "trailing comma")
        agrees(PhotoMetadata.self, "", answers: false)
        agrees(PhotoMetadata.self, "[]", answers: false)
        agrees(PhotoRecord.self, Self.record().replacingOccurrences(of: Self.uuid, with: "not-a-uuid"), answers: false)
        let invalid = Data(#"{"camera":""#.utf8) + Data([0xFF]) + Data(#"","width":1,"height":1,"orientation":1}"#.utf8)
        #expect(PhotoMetadata.fastDecode(invalid) == nil)
    }

    @Test func numbersAreReadTheSameWay() {
        for text in ["0.1", "35.68", "1e-7", "1E5", "1.5e+3", "-0.0", "123456789.123456789", "3.141592653589793", "5e-324", "1.7976931348623157e308", "721692800.123456"] {
            agrees(FileFingerprint.self, #"{"bytes":1,"modified":\#(text)}"#, answers: true, "\(text)")
        }
    }

    @Test func aSceneRowIsReadTheSameWay() {
        let full = #"{"photoID":"\#(Self.uuid)","setting":"street","model":"qwen2.5vl:3b","readAt":780000000,"input":"q","answer":"{}","confidence":0.8,"version":2}"#
        agrees(PhotoScene.self, full, answers: true)
        agrees(PhotoScene.self, #"{"photoID":"\#(Self.uuid)","setting":"","model":"local","readAt":780000000.25}"#, answers: true, "an older row has no input, answer, confidence, version")
        agrees(PhotoScene.self, #"{"photoID":"\#(Self.uuid)","setting":"x","model":"m","readAt":1,"version":null,"confidence":null}"#, answers: true)
        agrees(PhotoScene.self, #"{"photoID":"\#(Self.uuid)","model":"m","readAt":1}"#, answers: false, "missing setting")
    }

    @Test func theDatabasePathUsesTheFastReaderAndKeepsTheOrderAndTheFailures() throws {
        let rows = [Self.record(), "{", Self.record(), #"{"width":1}"#].map { Data($0.utf8) }
        let each = Database.decodeEachRow(rows, as: PhotoRecord.self)
        #expect(each.map { $0 != nil } == [true, false, true, false])
        #expect(each[0] == each[2])
        #expect(throws: (any Error).self) { try Database.decodeRows(rows, as: PhotoRecord.self) }
    }
}

struct FastPlaceNamesJSONTests {
    @Test func placeNameSetsReadEqualToJSONDecoder() throws {
        var names: [String: OfflinePlaceNameSet.Entry] = [:]
        for i in 0..<60 {
            names["35.\(100 + i),139.\(700 + i)"] = .init(name: i % 5 == 0 ? "서울 \"중구\"/Tokyo" : "시부야 \(i)", settlement: i % 3 == 0 ? nil : "도쿄",
                storeBuildID: "build-\(i % 2)", names: i % 4 == 0 ? nil : OfflineNames(name: "渋谷", ko: "시부야", en: i % 2 == 0 ? nil : "Shibuya", other: i % 7 == 0 ? ["ja": "渋谷区", "fr": "Shibuya"] : nil),
                settlementNames: i % 6 == 0 ? OfflineNames(en: "Tokyo") : nil)
        }
        let set = OfflinePlaceNameSet(tripID: UUID(), storeBuildID: "build-1", names: names)
        for pretty in [false, true] {
            let encoder = JSONEncoder()
            if pretty { encoder.outputFormatting = [.prettyPrinted, .sortedKeys] }
            let row = try encoder.encode(set)
            let fast = OfflinePlaceNameSet.fastDecode(row)
            #expect(fast == set)
            #expect(fast == (try JSONDecoder().decode(OfflinePlaceNameSet.self, from: row)))
        }
        // An unfamiliar row goes to JSONDecoder.
        #expect(OfflinePlaceNameSet.fastDecode(Data("{\"id\":1}".utf8)) == nil)
    }
}

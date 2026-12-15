import Foundation
import Testing
@testable import JourneyCore

struct GPXObservationScopeTests {
    @Test func vendorFieldsAndPlannedRoutesCannotSupplyObservedPositionsOrTimes() throws {
        let bytes = Data("""
        <g:gpx xmlns:g="http://www.topografix.com/GPX/1/1" xmlns:v="urn:camera">
          <g:extensions><v:trkpt lat="4" lon="1"><v:time>2026-01-04T00:00:00Z</v:time></v:trkpt></g:extensions>
          <g:rte><g:rtept lat="3" lon="2"><g:time>2026-01-04T01:00:00Z</g:time></g:rtept></g:rte>
          <g:trk><g:trkseg>
            <g:trkpt lat="2" lon="0"><g:time>2026-01-04T02:00:00Z</g:time><g:extensions><v:time>2026-01-05T02:00:00Z</v:time></g:extensions></g:trkpt>
            <g:trkpt lat="2" lon="1"><v:time>2026-01-04T02:30:00Z</v:time></g:trkpt>
            <g:trkpt lat="2" lon="2"><g:time>2026-01-04T02:00:00Z</g:time><g:time>2026-01-04T03:00:00Z</g:time></g:trkpt>
          </g:trkseg><g:trkseg><g:trkpt lat="3" lon="3"><g:time><![CDATA[2026-01-04T04:00:00Z]]></g:time></g:trkpt></g:trkseg></g:trk>
        </g:gpx>
        """.utf8)
        let v = try EvidenceImporter.parse(bytes,kind:.gpx,title:"합성 트랙")
        #expect(v.rawData == bytes)
        #expect(v.points.map(\.segmentID) == ["gpx-segment-1","gpx-segment-2"])
        #expect(v.points.map(\.timestamp) == ["2026-01-04T02:00:00Z","2026-01-04T04:00:00Z"].compactMap(EvidenceTime.parse))
        #expect(v.source.warnings.count == 2)
    }
}

import Foundation
import Testing
@testable import JourneyCore

struct PhotoClockReferenceIndexTests {
    private func photo(_ n:Int,time:String? = "2026:06:14 09:00:00",offset:String? = "+09:00",camera:String = "Fujifilm X-T5") -> PhotoRecord {
        PhotoRecord(id:UUID(uuidString:String(format:"00000000-0000-0000-0000-%012d",n))!,sourceID:UUID(),relativePath:"Generated/IMG_\(n).jpg",
            fingerprint:FileFingerprint(bytes:100,modified:Date(timeIntervalSince1970:0)),
            metadata:PhotoMetadata(capturedAt:time,timezoneOffset:offset,camera:camera,lens:nil,width:10,height:10,orientation:1,latitude:nil,longitude:nil),previewIssue:nil,contentDigest:nil)
    }
    @Test func completeBoundedPagesRemainSearchableWithoutInferringFromNames() throws {
        let photos = (1...365).map { photo($0) }
        let original = photos
        let index = try PhotoClockReferenceIndex(photos:photos,clockRevisions:[],excludingPhotoID:photos[0].id,timeZoneID:"Asia/Seoul")
        #expect(index.count == 364)
        var ids:[UUID] = []
        for offset in stride(from:0,to:index.count,by:20) {
            let page = try index.search(query:"",offset:offset,limit:20)
            #expect(page.totalMatches == 364 && page.matches.count <= 20)
            ids += page.matches.map(\.id)
        }
        #expect(ids.count == 364 && Set(ids).count == 364 && !ids.contains(photos[0].id))
        #expect(try index.search(query:"img_365",offset:0,limit:20).matches.map(\.id) == [photos.last!.id])
        #expect(try index.search(query:"fuji 2026-06-14",offset:0,limit:20).totalMatches == 364)
        #expect(try index.search(query:"!!!!",offset:0,limit:20).totalMatches == 0)
        #expect(try index.search(query:"no such camera",offset:0,limit:20).matches.isEmpty)
        #expect(try index.search(query:"",offset:10000,limit:20).matches.isEmpty)
        let selected = Set([photos[1].id,photos.last!.id])
        #expect(try index.search(query:"",offset:1,limit:1,restrictingTo:selected).matches.map(\.id) == [photos.last!.id])
        #expect(try index.search(query:"",restrictingTo:selected).totalMatches == 2)
        #expect(try index.search(query:"",restrictingTo:[]).totalMatches == 0)
        #expect(index.photoIDs == Set(ids))
        #expect(photos == original)
        #expect(throws:(any Error).self) { try index.search(query:"",offset:-1,limit:20) }
        #expect(throws:(any Error).self) { try index.search(query:"",offset:0,limit:51) }
        #expect(throws:(any Error).self) { try PhotoClockReferenceIndex(photos:photos,clockRevisions:[],excludingPhotoID:photos[0].id,timeZoneID:"Not/AZone") }
    }
    @Test func onlyCurrentResolvableClocksAppearAndHumanTimesRemainLabeled() throws {
        let missing = photo(1,time:nil), unknownZone = photo(2,offset:nil), known = photo(3), dst = photo(4,time:"2026:03:08 02:30:00",offset:nil), target = photo(5)
        let instant = ISO8601DateFormatter().date(from:"2026-06-14T00:00:00Z")!
        func revision(_ p:PhotoRecord,_ parameters:ClockParameters?) -> ClockRevision {
            ClockRevision(id:UUID(),photoID:p.id,parameters:parameters,createdAt:instant,reason:"Authored reference clock",supersedesID:nil)
        }
        let human = revision(missing,ClockParameters(timeZoneID:"America/New_York",reportedCaptureTime:instant))
        let old = revision(known,ClockParameters(offsetSeconds:600)), latest = revision(known,ClockParameters(offsetSeconds:120))
        let invalidDST = revision(dst,ClockParameters(timeZoneID:"America/New_York"))
        let photos = [target,known,unknownZone,dst,missing]
        let index = try PhotoClockReferenceIndex(photos:photos,clockRevisions:[human,old,latest,invalidDST],excludingPhotoID:target.id,timeZoneID:"America/New_York")
        let page = try index.search(query:"")
        #expect(page.totalMatches == 2)
        let a = try #require(page.matches.first { $0.id == missing.id }), b = try #require(page.matches.first { $0.id == known.id })
        #expect(a.basis == .humanReported && a.correctedTime == instant && a.clockRevisionID == human.id)
        #expect(b.basis == .corrected && b.correctedTime == instant.addingTimeInterval(120) && b.clockRevisionID == latest.id)
        #expect(try index.search(query:"2026-06-13").totalMatches == 2)
        #expect(try index.search(query:"2026-06-14").matches.map(\.id) == [known.id])
        let reset = revision(known,nil)
        let resetIndex = try PhotoClockReferenceIndex(photos:photos,clockRevisions:[human,old,latest,invalidDST,reset],excludingPhotoID:target.id,timeZoneID:"UTC")
        let restored = try #require(try resetIndex.search(query:"IMG_3").matches.first)
        #expect(restored.basis == .embedded && restored.correctedTime == instant && restored.clockRevisionID == reset.id)
        let invalid = try PhotoClockReferenceIndex(photos:[known],clockRevisions:[revision(known,ClockParameters(offsetSeconds:1e30))],excludingPhotoID:target.id,timeZoneID:"UTC")
        #expect(invalid.count == 0)
        let namedDate = photo(20260614,time:nil)
        #expect(try PhotoClockReferenceIndex(photos:[namedDate],clockRevisions:[],excludingPhotoID:target.id,timeZoneID:"UTC").count == 0)
        let accented = photo(7,camera:"Café Camera")
        #expect(try PhotoClockReferenceIndex(photos:[accented],clockRevisions:[],excludingPhotoID:target.id,timeZoneID:"UTC").search(query:"cafe").totalMatches == 1)
    }

    @Test func absoluteAndDisplayZoneDateBoundsAreBothRequired() throws {
        let source = photo(1,time:nil), target = photo(2)
        // The lower bound is absolute; do not assume that a proleptic UTC constant
        // is also Foundation's historical Gregorian year1 start in every timezone.
        for (instant,zone,utcCount) in [(Date(timeIntervalSince1970:-62135596801),"America/New_York",0),(Date(timeIntervalSince1970:253402300799),"Asia/Seoul",1)] {
            let revision = ClockRevision(id:UUID(),photoID:source.id,parameters:ClockParameters(timeZoneID:"UTC",reportedCaptureTime:instant),createdAt:Date(),reason:"Generated Gregorian boundary",supersedesID:nil)
            #expect(try PhotoClockReferenceIndex(photos:[source],clockRevisions:[revision],excludingPhotoID:target.id,timeZoneID:"UTC").count == utcCount)
            #expect(try PhotoClockReferenceIndex(photos:[source],clockRevisions:[revision],excludingPhotoID:target.id,timeZoneID:zone).count == 0)
        }
    }

}

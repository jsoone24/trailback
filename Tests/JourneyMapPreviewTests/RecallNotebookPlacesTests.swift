import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

struct RecallNotebookPlacesTests {
    @Test func editedTitlesMembershipAndOrderFollowLatestDayWithoutRelocatingPhotos() throws {
        let trip = UUID(), other = UUID(), a = UUID(), b = UUID(), c = UUID(), moved = UUID(), changed = UUID()
        let now = Date(timeIntervalSince1970: 0)
        func day(_ id: UUID, _ day: String) -> JournalDay { .init(id:UUID(), tripID:id,day:day,timeZoneID:"UTC",createdAt:now) }
        let first = day(trip,"day1"), second = day(trip,"day2"), foreign = day(other,"day1")
        func revision(_ d: JournalDay, _ cells: [JournalCell]) -> JournalRevision {
            .init(id:UUID(),journalID:d.id,title:"Day",narrative:"",photoIDs:[],knowledgeIDs:[],visitIDs:[],routeIDs:nil,
                  sources:.init(version:"fixture",tripRevisionID:UUID(),tripTitle:"test",photos:[],knowledge:[],visits:[],routes:nil),
                  sourceSignature:nil,aiReferences:nil,cells:cells,origin:.humanEdit,createdAt:now,supersedesID:nil,restoredFromID:nil)
        }
        let before = revision(first,[.init(kind:.photoGroup,title:"Old",photoIDs:[a,moved])])
        let edit = revision(first,[.init(kind:.heading,title:"공항"),.init(kind:.event,title:"탑승 전 식사",photoIDs:[c,b,a,changed],coverPhotoID:b)])
        let next = revision(second,[.init(kind:.event,title:"다음 날",photoIDs:[moved])])
        let alien = revision(foreign,[.init(kind:.event,title:"다른 여행",photoIDs:[a])])
        let index = RecallNotebookPlaces(.init(days:[foreign,first,second],revisions:[alien,before,next,edit]))
        let hit = try #require(index.matching([a,b],trip:trip,days:["day1"]).first)
        #expect(hit.title == "탑승 전 식사" && hit.chapter == "공항" && hit.photos == [c,b,a,changed] && hit.cover == b)
        #expect(index.matching([moved],trip:trip,days:["day1"]).isEmpty)
        #expect(index.matching([moved],trip:trip,days:["day2"]).map(\.title) == ["다음 날"])
        let pos = try GeoCoordinate(latitude:5,longitude:7)
        let records = [a,b,c,changed].map { id in TripPhotoMoment(photoID:id,time:now,coordinate:id == c ? nil : pos, locationBasis:id == c ? .unknown : .embedded,clockRevisionID:nil,locationRevisionID:nil) }
        let pins = RecallNotebookMapPoint.points(hit.photos,current:Dictionary(uniqueKeysWithValues:records.map { ($0.id,$0) }),changed:[changed])
        #expect(pins.count == 1 && pins[0].number == 2 && pins[0].photos == [b,a])
    }
}

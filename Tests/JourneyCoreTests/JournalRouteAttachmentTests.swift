import Foundation
import Testing
@testable import JourneyCore

struct JournalRouteAttachmentTests {
    @Test func onlyExactPhotographicInputsOfSupportedGeometryAreOfferedAcrossModes() throws {
        let t = Date(timeIntervalSince1970: 50_000), coordinate = try GeoCoordinate(latitude: 45, longitude: 120)
        func photo() -> TripPhotoMoment {
            .init(photoID: UUID(), time: t, coordinate: coordinate, locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
        }
        let input = photo(), sameTime = photo()
        func observation(_ photo: TripPhotoMoment, time: Date, accuracy: Double) -> TrackObservation {
            .init(sourceID: UUID(), segmentID: "test", timestamp: time, coordinate: coordinate, accuracyMeters: accuracy,
                  origin: .photoGPS, sourcePath: "photos/\(photo.id)/embeddedGPS")
        }
        let point = observation(input, time: t, accuracy: 3)
        let poor = observation(sameTime, time: t, accuracy: 350), wrongTime = observation(sameTime, time: t.addingTimeInterval(15), accuracy: 2)
        func route(_ kind: JournalRouteSource.Kind, _ mode: String, _ ids: [UUID], unknown: Bool = false, fallback: Bool = false) -> JournalRouteSource {
            .init(kind: kind, proposalID: UUID(), reviewID: UUID(), analysisID: UUID(), title: mode, start: t, end: t.addingTimeInterval(100),
                  parts: [.init(mode: mode, geometry: [coordinate, try! GeoCoordinate(latitude:45,longitude:120.01)],
                                state: unknown ? .unknown : .inferred, notes: fallback ? [FlightGeometry.Kind.greatCircleFallback.rawValue] : [])],
                  sourceDigests: [:], observationIDs: ids, attribution: "Synthetic", licenseURL: nil, reason: "", notes: [])
        }
        let modes = [route(.road,"walking",[point.id]),route(.road,"driving",[point.id]),route(.transit,"rail",[point.id]),
                     route(.transportNetwork,"rail",[point.id]),route(.flight,"flight",[point.id])]
        let rejected = [route(.road,"walking",[poor.id,wrongTime.id]),route(.flight,"flight",[point.id],fallback:true),
                        route(.transit,"rail",[point.id],unknown:true),route(.pinnedConstraint,"walking",[point.id])]
        let cell = JournalCell(kind:.photoGroup,title:"First",photoIDs:[input.id])
        let other = JournalCell(kind:.photoGroup,title:"Same time",photoIDs:[sameTime.id])
        func sources(_ routes:[JournalRouteSource]) -> JournalSources {
            .init(version:"test",tripRevisionID:UUID(),tripTitle:"Example",photos:[input,sameTime],knowledge:[],visits:[],routes:routes)
        }
        let revision = JournalRevision(id:UUID(),journalID:UUID(),title:"Day",narrative:"",photoIDs:[input.id,sameTime.id],knowledgeIDs:[],
            visitIDs:[],routeIDs:[],sources:sources([]),sourceSignature:nil,aiReferences:nil,cells:[cell,other],origin:.humanEdit,createdAt:t,supersedesID:nil,restoredFromID:nil)
        let groups = try JournalRouteAttachmentGroup.candidates(revision:revision,fresh:sources(modes + rejected),observations:[point,poor,wrongTime])
        #expect(Set(groups.map(\.id)) == Set(modes.map(\.id)))
        #expect(groups.allSatisfy { $0.basis == .routeObservation && $0.targets.count == 1 && $0.targets[0].id.cellID == cell.id && $0.targets[0].matchingPhotoCount == 1 })
    }
}

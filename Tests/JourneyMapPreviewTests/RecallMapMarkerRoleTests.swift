import Testing
@testable import Journey

/// A photo icon on the trip map steps back or drags only in the state that uses it.
struct RecallMapMarkerRoleTests {
    @Test func theDayMapIconStaysTheSameViewAndDragsOnlyWhileMoving() {
        // Outside 옮기기 the day map's icon is the same view it becomes when it steps back; the whole-trip map's is plain.
        #expect(RecallTripMapView.markerRole(overview: false, placing: .none) == .dayMap(faded: false))
        #expect(RecallTripMapView.markerRole(overview: true, placing: .none) == .plain)
        // 옮기기 상태: the moved icons drag; the others step back as the same icon, so nothing is remade.
        #expect(RecallTripMapView.markerRole(overview: false, placing: .movable(animated: true)) == .movable(animated: true))
        #expect(RecallTripMapView.markerRole(overview: false, placing: .movable(animated: false)) == .movable(animated: false))
        #expect(RecallTripMapView.markerRole(overview: false, placing: .faded) == .dayMap(faded: true))
    }
}

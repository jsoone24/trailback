import Foundation
import MapKit
import SwiftUI
import JourneyCore

/// Where the owner left one trip: the day that was open and how its maps were framed.
struct RecallTripView: Codable, Equatable {
    /// A map camera as plain numbers.
    struct Camera: Codable, Equatable {
        var latitude: Double
        var longitude: Double
        var distance: Double
        var heading: Double
        var pitch: Double

        init?(_ camera: MapCamera) {
            let center = camera.centerCoordinate
            guard center.latitude.isFinite, center.longitude.isFinite, abs(center.latitude) <= 90, abs(center.longitude) <= 180,
                  camera.distance.isFinite, camera.distance > 0 else { return nil }
            latitude = center.latitude; longitude = center.longitude; distance = camera.distance
            heading = camera.heading.isFinite ? camera.heading : 0
            pitch = camera.pitch.isFinite ? camera.pitch : 0
        }

        var mapCamera: MapCamera {
            MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                      distance: distance, heading: heading, pitch: pitch)
        }
    }

    var dayID: String?
    /// The day's calendar date, which also names it while the trip opens and its days are still plain dates.
    var dayDate: String?
    /// The day map's camera on `dayID`, once the owner moved it there.
    var dayCamera: Camera?
    /// The whole-trip map's camera, once the owner moved it.
    var overviewCamera: Camera?

    /// The remembered day among the trip's days now, or nil when the trip no longer has it.
    func day(in days: [TripRecallDay]) -> TripRecallDay? {
        if let dayID, let day = days.first(where: { $0.id == dayID }) { return day }
        if let dayDate { return days.first { $0.displayDate == dayDate } }
        return nil
    }
}

/// Each trip's `RecallTripView`, for the trips opened most recently. This is view state: it lives in
/// the app's defaults, never in the library. Cameras are written a moment after the map settles, so a
/// gesture never writes while it lasts.
@MainActor final class RecallTripViews {
    static let defaultsKey = "recall.workspace.trips"
    /// The day of each trip, as kept before cameras were remembered. Read once, then removed.
    static let legacyDaysKey = "recall.workspace.days"

    private struct Entry: Codable { let tripID: String; var view: RecallTripView }
    /// Least recent first.
    private var entries: [Entry]
    private let defaults: UserDefaults
    private let limit: Int
    private let saveDelay: Duration
    private var pendingSave: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, limit: Int = 20, saveDelay: Duration = .milliseconds(600)) {
        self.defaults = defaults; self.limit = max(1, limit); self.saveDelay = saveDelay
        if let data = defaults.data(forKey: Self.defaultsKey), data.count <= 262_144,
           let stored = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = Array(stored.suffix(self.limit))
        } else if let legacy = defaults.string(forKey: Self.legacyDaysKey),
                  let days = try? JSONDecoder().decode([String: String].self, from: Data(legacy.utf8)) {
            entries = days.sorted { $0.key < $1.key }.suffix(self.limit).map { trip, day in
                Entry(tripID: trip, view: RecallTripView(dayID: day, dayDate: day.hasPrefix("travel:") ? nil : day))
            }
            defaults.removeObject(forKey: Self.legacyDaysKey)
            write()
        } else {
            entries = []
        }
    }

    var count: Int { entries.count }

    func view(of tripID: UUID) -> RecallTripView? {
        entries.last { $0.tripID == tripID.uuidString }?.view
    }

    /// The day the trip was left on, when the trip still has it.
    func day(of tripID: UUID, in days: [TripRecallDay]) -> TripRecallDay? {
        view(of: tripID)?.day(in: days)
    }

    /// The camera to reopen a map with: the whole-trip map's (`dayID` nil), or the day map's when it was
    /// left on that day. Nil means the map frames its scope as usual.
    func camera(tripID: UUID, dayID: String?) -> MapCamera? {
        guard let view = view(of: tripID) else { return nil }
        guard let dayID else { return view.overviewCamera?.mapCamera }
        return view.dayID == dayID ? view.dayCamera?.mapCamera : nil
    }

    /// The owner chose a day, or the day map shows one. Another day than before lets go of the day map's
    /// camera: a new day is framed whole. The same date under a new id (the trip finished opening, or its
    /// days were worked out again) is the same day, and keeps its camera under the new id.
    func select(_ day: TripRecallDay, tripID: UUID) {
        let current = view(of: tripID)
        guard current?.dayID != day.id || current?.dayDate != day.displayDate else { return }
        update(tripID) { view in
            if view.dayID != day.id, view.dayDate != day.displayDate { view.dayCamera = nil }
            view.dayID = day.id; view.dayDate = day.displayDate
        }
        write()
    }

    /// The camera a map settled on (nil: the map framed its whole scope again). A day map's camera counts
    /// only for the day the trip is on, so a late report from the day just left changes nothing.
    func keep(_ camera: MapCamera?, tripID: UUID, dayID: String?) {
        let stored = camera.flatMap(RecallTripView.Camera.init)
        // A camera that cannot be kept is not a request to forget the one kept.
        if camera != nil, stored == nil { return }
        let current = view(of: tripID)
        if let dayID {
            if let current, current.dayID != nil, current.dayID != dayID { return }
            guard current?.dayCamera != stored || current?.dayID == nil else { return }
            if current == nil, stored == nil { return }
            update(tripID) { view in view.dayID = view.dayID ?? dayID; view.dayCamera = stored }
        } else {
            guard current?.overviewCamera != stored else { return }
            update(tripID) { view in view.overviewCamera = stored }
        }
        scheduleWrite()
    }

    /// Writes what is still waiting, as the app quits.
    func flush() {
        guard pendingSave != nil else { return }
        write()
    }

    private func update(_ tripID: UUID, _ change: (inout RecallTripView) -> Void) {
        let key = tripID.uuidString
        var view = entries.last { $0.tripID == key }?.view ?? RecallTripView()
        change(&view)
        entries.removeAll { $0.tripID == key }
        entries.append(Entry(tripID: key, view: view))
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
    }

    private func scheduleWrite() {
        pendingSave?.cancel()
        let delay = saveDelay
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.write()
        }
    }

    private func write() {
        pendingSave?.cancel(); pendingSave = nil
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

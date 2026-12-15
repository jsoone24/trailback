import AppKit
import MapKit
import SwiftUI
import JourneyCore

/// The trip map's place search: what is typed, what was found, the place chosen and its marker.
/// Searching runs off the main actor (`PlaceSearch`), a moment after the last key, and a newer query
/// cancels the one before.
@MainActor @Observable
final class RecallMapSearchModel {
    var text = ""
    private(set) var results: [PlaceSearchResult] = []
    private(set) var notes: Set<PlaceSearchNote> = []
    private(set) var isSearching = false
    /// A source slower than the search's patience (the place store, while macOS asks about its drive)
    /// is still out: the list says so in one line, and its places join the list when they come.
    private(set) var isLoading = false
    /// The query the list shows an answer for, and the query whose last source has answered.
    private(set) var shown: String?
    private(set) var answered: String?
    var highlighted: Int?
    /// ↑ or ↓ moved the highlight in the list shown for the current text.
    @ObservationIgnored private var movedByKey = false
    /// Return pressed before the current text had its answer: the answer's top place is chosen when it comes.
    @ObservationIgnored private var pending: (text: String, choose: (PlaceSearchResult) -> Void)?
    /// The place chosen, shown with a marker until the search is cleared, and how many of the trip's
    /// photos are near it. The map reads only these, so typing never draws the map again.
    private(set) var chosen: PlaceSearchResult?
    private(set) var chosenPhotoCount = 0
    /// How many of the trip's photos are near each result, for the list's 이 근처 사진 보기.
    private(set) var photoCounts: [String: Int] = [:]
    /// The list under the field: open while typing, closed once a place is chosen.
    var listIsOpen = false
    /// Something is being typed in the field: from its first key until the field gives up the keyboard.
    /// Return and Esc are then the field's (`RecallMapPlacingPanel` lets its 완료 go of them).
    var isEditing = false
    /// Raised to put the cursor in the field (⌘F).
    private(set) var focusRequest = 0
    /// The trip's own names and photo spots, made once per trip and map generation.
    @ObservationIgnored private(set) var trip = RecallMapSearchTrip.empty
    @ObservationIgnored private var work: Task<Void, Never>?
    /// The place store's name list, made with the store by the build tool; the app only reads it.
    static let index = PlaceSearchIndex()
    static let debounce = Duration.milliseconds(150)

    func focus() {
        focusRequest &+= 1
        if !results.isEmpty { listIsOpen = true }
    }

    func useTrip(key: String, make: () -> RecallMapSearchTrip) {
        guard trip.key != key else { return }
        trip = make()
    }

    /// Searches for `text` as it is now; an empty or one-letter text only closes the list.
    func run(_ search: PlaceSearch, context: PlaceSearchContext) {
        work?.cancel()
        movedByKey = false
        if pending?.text != text { pending = nil }
        let query = PlaceSearchQuery(text, context: context)
        guard query.isSearchable else {
            results = []; notes = []; isSearching = false; isLoading = false; shown = nil; answered = nil; highlighted = nil
            listIsOpen = false
            return
        }
        listIsOpen = true; isSearching = true; isLoading = false
        work = Task { [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled else { return }
            // This run's own answer: the same text searched again (typed away and back) is answered again.
            var settled = false
            do {
                for try await response in search.updates(for: query) {
                    guard let self, !Task.isCancelled else { return }
                    // A place picked with ↑ ↓ in the first answer stays picked in the final one.
                    let picked = self.movedByKey && self.shown == query.text ? self.highlighted.flatMap { self.results.indices.contains($0) ? self.results[$0].id : nil } : nil
                    self.results = response.results
                    self.photoCounts = Dictionary(response.results.map { ($0.id, self.trip.nearbyPhotos($0.place).count) }, uniquingKeysWith: { a, _ in a })
                    self.notes = response.notes
                    self.shown = query.text
                    self.highlighted = picked.flatMap { id in response.results.firstIndex { $0.id == id } } ?? (response.results.isEmpty ? nil : 0)
                    self.isLoading = response.isLoading
                    // Settled is answered: a late source's places still join the list as they come.
                    if response.isSettled, !settled { settled = true; self.finish(query.text) }
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.isLoading = false
                self.finish(query.text)
            }
        }
    }

    private func finish(_ text: String) {
        isSearching = false; answered = text
        guard let pending, pending.text == text else { return }
        self.pending = nil
        if let first = results.first, shown == text { pending.choose(first) }
    }

    /// Return: the highlighted place, once the list answers what is typed now; typed ahead of the
    /// answer, the answer's top place when it comes.
    func submit(_ choose: @escaping (PlaceSearchResult) -> Void) {
        guard PlaceSearchQuery(text).isSearchable else { return }
        if shown == text, answered == text || movedByKey {
            pending = nil
            if let highlighted, results.indices.contains(highlighted) { choose(results[highlighted]) }
        } else {
            pending = (text, choose)
        }
    }

    func move(_ step: Int) {
        guard !results.isEmpty else { return }
        if shown == text { movedByKey = true }
        listIsOpen = true
        highlighted = max(0, min(results.count - 1, (highlighted ?? (step > 0 ? -1 : results.count)) + step))
    }

    func choose(_ result: PlaceSearchResult) {
        chosen = result; chosenPhotoCount = trip.nearbyPhotos(result.place).count; listIsOpen = false
    }

    /// Esc, the field's clear button or another trip: the text, the list and the marker go.
    func clear() {
        work?.cancel(); work = nil; pending = nil; movedByKey = false
        text = ""; results = []; photoCounts = [:]; notes = []; shown = nil; answered = nil; highlighted = nil; chosen = nil; chosenPhotoCount = 0
        listIsOpen = false; isSearching = false; isLoading = false
    }
    var isEmpty: Bool { text.isEmpty && chosen == nil }

    func nearbyPhotoCount(_ result: PlaceSearchResult) -> Int { photoCounts[result.id] ?? trip.nearbyPhotos(result.place).count }
}

/// What a search knows of the open trip: its own places, and where its photos stand.
struct RecallMapSearchTrip {
    struct Photo { let id: UUID; let coordinate: GeoCoordinate; let time: Date? }
    let key: String
    let places: [PlaceSearchCandidate]
    let photos: [Photo]
    /// At most a few hundred of the photo spots, for "near the trip".
    let samplePoints: [GeoCoordinate]

    static let empty = RecallMapSearchTrip(key: "", places: [], photos: [], samplePoints: [])

    /// The trip's landmark visits, the places its photos are connected to, and the names its photo
    /// spots were given (one place per name within about a kilometre).
    @MainActor static func make(key: String, store: ArchiveStore, workspace: TripWorkspace, pins: [RecallMapPlacePin]) -> RecallMapSearchTrip {
        let photos: [Photo] = workspace.photos.compactMap { moment in
            guard let coordinate = store.shownCoordinate(of: moment), !coordinate.isNullIsland else { return nil }
            return Photo(id: moment.photoID, coordinate: coordinate, time: moment.time)
        }
        var places: [PlaceSearchCandidate] = []
        if let visits = store.recallLandmarkVisits, visits.tripID == workspace.revision.trip.id {
            for visit in visits.visits {
                guard let coordinate = visit.coordinate else { continue }
                let names = [visit.names.ko, visit.names.en, visit.names.name].compactMap { $0 }
                places.append(PlaceSearchCandidate(id: "visit:\(visit.id)", names: names.isEmpty ? [visit.shownTitle] : names, title: visit.shownTitle,
                    kind: .visit, placeClass: visit.placeClass, coordinate: coordinate, importance: 60, photoIDs: visit.memberPhotoIDs,
                    placeNames: visit.names))
            }
        }
        for pin in pins {
            let ids = pin.visits.flatMap { $0.photoGroup.photos.map(\.id) }
            places.append(PlaceSearchCandidate(id: "pin:\(pin.title):\(pin.coordinate.latitude),\(pin.coordinate.longitude)", names: [pin.title],
                title: pin.title, kind: .tripPlace, coordinate: pin.coordinate, importance: 50, photoIDs: ids))
        }
        // Named spots: the photos of one name within about a kilometre are one place.
        var spots: [String: [Photo]] = [:]
        var names: [String: String] = [:]
        for photo in photos {
            guard let name = store.areaNames.name(at: photo.coordinate), !name.isEmpty else { continue }
            let key = "\(name)|\(Int((photo.coordinate.latitude * 100).rounded())):\(Int((photo.coordinate.longitude * 100).rounded()))"
            spots[key, default: []].append(photo); names[key] = name
        }
        for (key, members) in spots.sorted(by: { $0.key < $1.key }) {
            guard let name = names[key] else { continue }
            let latitudes = members.map(\.coordinate.latitude), longitudes = members.map(\.coordinate.longitude)
            guard let centre = try? GeoCoordinate(latitude: latitudes.reduce(0, +) / Double(members.count),
                                                  longitude: longitudes.reduce(0, +) / Double(members.count)) else { continue }
            let bounds = PlaceSearchBounds(south: latitudes.min()!, west: longitudes.min()!, north: latitudes.max()!, east: longitudes.max()!)
            // The store's names of the spot go with it; they give no original beside a name Apple gave.
            places.append(PlaceSearchCandidate(id: "spot:\(key)", names: [name], title: name, kind: .photoSpot, coordinate: centre,
                bounds: bounds.radiusMetres > 30 ? bounds : nil, importance: 40, photoIDs: members.map(\.id),
                placeNames: store.areaNames.offline[RecallAreaNames.key(members[0].coordinate)]?.names))
        }
        let stride = max(1, photos.count / 300)
        let sample = Swift.stride(from: 0, to: photos.count, by: stride).map { photos[$0].coordinate }
        return RecallMapSearchTrip(key: key, places: places, photos: photos, samplePoints: sample)
    }

    /// The trip's photos taken in or near the place, and those it stands for, in time order.
    func nearbyPhotos(_ place: PlaceSearchCandidate) -> [UUID] {
        let own = Set(place.photoIDs)
        return photos.filter { own.contains($0.id) || place.isNear($0.coordinate) }
            .sorted { ($0.time ?? .distantFuture, $0.id.uuidString) < ($1.time ?? .distantFuture, $1.id.uuidString) }
            .map(\.id)
    }
}

extension ArchiveStore {
    /// The trip screen's one place search (`PlaceSearch`), for the map's search field, a moved photo's
    /// new spot and a 위치's name alike: the place store, then the trip's own places (and `extra`), then
    /// Apple while this trip may send to it, around `region`.
    func placeSearch(tripPlaces: [PlaceSearchCandidate], extra: [PlaceSearchCandidate] = [], region: MKCoordinateRegion?) -> PlaceSearch {
        let apple: (any PlaceSearchSource)? = appleLookupsPermitted ? AppleMapSearchSource(region: region) : nil
        return PlaceSearch(sources: [OfflinePlaceSearchSource(index: RecallMapSearchModel.index), PlaceSearchListSource(tripPlaces + extra)],
                           fallback: apple)
    }
}

/// Apple Maps as the search's last source: asked only while the trip may send to Apple, and only when
/// the place store and the trip found little. It sends the typed text and the visible area.
struct AppleMapSearchSource: PlaceSearchSource {
    let latitude: Double?, longitude: Double?, latitudeDelta: Double?, longitudeDelta: Double?
    init(region: MKCoordinateRegion?) {
        latitude = region?.center.latitude; longitude = region?.center.longitude
        latitudeDelta = region?.span.latitudeDelta; longitudeDelta = region?.span.longitudeDelta
    }
    func candidates(for query: PlaceSearchQuery) async throws -> PlaceSearchBatch {
        try await lookup(query.text)
    }
    @MainActor private func lookup(_ text: String) async throws -> PlaceSearchBatch {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.resultTypes = [.pointOfInterest, .address]
        if let latitude, let longitude, let latitudeDelta, let longitudeDelta {
            request.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                                                span: MKCoordinateSpan(latitudeDelta: latitudeDelta, longitudeDelta: longitudeDelta))
        }
        let search = MKLocalSearch(request: request)
        let response = try await withTaskCancellationHandler {
            try await search.start()
        } onCancel: { [search = UncheckedSearch(search)] in
            Task { @MainActor in search.value.cancel() }
        }
        let candidates: [PlaceSearchCandidate] = response.mapItems.prefix(10).compactMap { item in
            let point: CLLocationCoordinate2D
            if #available(macOS 26, *) { point = item.location.coordinate } else { point = item.placemark.coordinate }
            guard let name = item.name, let coordinate = try? GeoCoordinate(latitude: point.latitude, longitude: point.longitude) else { return nil }
            // Apple may have matched it by an address or another language: it is kept, behind a name that matches.
            return PlaceSearchCandidate(id: "apple:\(String(format: "%.5f,%.5f", point.latitude, point.longitude)):\(name)",
                names: [name], title: name, kind: .apple, coordinate: coordinate, importance: 30, answersQuery: true)
        }
        return PlaceSearchBatch(candidates: candidates)
    }
}
private struct UncheckedSearch: @unchecked Sendable { let value: MKLocalSearch; init(_ value: MKLocalSearch) { self.value = value } }

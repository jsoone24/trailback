import Foundation
import JourneyCore

/// Index the latest editorial order, never an older version or another trip sharing the same photo.
struct RecallNotebookPlaces {
    struct Entry: Identifiable {
        struct ID: Hashable, Identifiable { let trip, journal, revision, cell: UUID; var id: Self { self } }
        let id: ID
        let day, chapter, title: String
        let photos: [UUID]
        let cover: UUID?
    }
    private var entries: [Entry.ID: Entry] = [:]
    private var byPhoto: [UUID: [Entry.ID]] = [:]
    private var ordered: [UUID: [Entry.ID]] = [:]
    init(_ snapshot: JournalSnapshot? = nil) {
        guard let snapshot else { return }
        let latest = Dictionary(snapshot.revisions.map { ($0.journalID, $0) }, uniquingKeysWith: { _, new in new })
        for day in snapshot.days.sorted(by: { ($0.chronologicalStart,$0.day) < ($1.chronologicalStart,$1.day) }) {
            guard let revision = latest[day.id] else { continue }
            var chapter = ""
            for cell in revision.cells ?? [] {
                if cell.kind == .heading { chapter = cell.title; continue }
                guard !cell.photoIDs.isEmpty else { continue }
                let id = Entry.ID(trip: day.tripID, journal: day.id, revision: revision.id, cell: cell.id)
                let entry = Entry(id: id, day: day.day, chapter: chapter, title: cell.title.isEmpty ? String(localized: "사진 묶음") : cell.displayTitle, photos: cell.photoIDs, cover: cell.coverPhotoID)
                entries[id] = entry; ordered[day.tripID, default: []].append(id)
                for photo in cell.photoIDs { byPhoto[photo, default: []].append(id) }
            }
        }
    }
    subscript(_ id: Entry.ID) -> Entry? { entries[id] }
    func matching(_ photos: [UUID], trip: UUID, days: Set<String>) -> [Entry] {
        let matches = Set(photos.flatMap { byPhoto[$0] ?? [] })
        return (ordered[trip] ?? []).compactMap { id in
            guard matches.contains(id), let entry = entries[id], days.contains(entry.day) else { return nil }
            return entry
        }
    }
    func entries(trip: UUID, days: Set<String>) -> [Entry] {
        (ordered[trip] ?? []).compactMap { entries[$0] }.filter { days.contains($0.day) }
    }
}

/// One pin per exact coordinate. The number is the first photo's position in the saved row.
struct RecallNotebookMapPoint: Identifiable {
    let id: UUID
    let number: Int
    let coordinate: GeoCoordinate
    var photos: [UUID]
    static func points(_ ids: [UUID], current: [UUID: TripPhotoMoment], changed: Set<UUID>) -> [Self] {
        struct Key: Hashable { let lat, lon: Double }
        var index: [Key: Int] = [:], result: [Self] = []
        for (i, id) in ids.enumerated() {
            guard !changed.contains(id), let moment = current[id], moment.locationBasis != .unknown, let c = moment.coordinate else { continue }
            let key = Key(lat: c.latitude, lon: c.longitude == 180 ? -180 : c.longitude)
            if let n = index[key] { result[n].photos.append(id) }
            else { index[key] = result.count; result.append(Self(id: id, number: i+1, coordinate: c, photos: [id])) }
        }
        return result
    }
}

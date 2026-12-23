import Foundation

/// The airports a trip's photos were taken at, as the itinerary names its groups by them (`RecallAirportChapter`),
/// worked out the same on every screen (the Mac app's `ArchiveStore.prepareRecallChronology`).
public struct RecallTripAirports: Equatable, Sendable {
    /// Photo → the airport chapter it is in.
    public let chapters: [UUID: RecallAirportChapter]
    /// Photo → the airport its own position names.
    public let located: [UUID: AirportPlace]
    /// Photo → the airport chapter it lies between the captures of (`bracketedPhotoIDs`).
    public let brackets: [UUID: RecallAirportChapter]

    public init(chapters: [UUID: RecallAirportChapter], located: [UUID: AirportPlace]) {
        self.chapters = chapters; self.located = located
        var visited = Set<UUID>(), brackets: [UUID: RecallAirportChapter] = [:]
        for chapter in chapters.values where visited.insert(chapter.id).inserted {
            for id in chapter.bracketedPhotoIDs { brackets[id] = chapter }
        }
        self.brackets = brackets
    }

    /// As a screen keeps them already worked out, brackets included.
    public init(chapters: [UUID: RecallAirportChapter], located: [UUID: AirportPlace], brackets: [UUID: RecallAirportChapter]) {
        self.chapters = chapters; self.located = located; self.brackets = brackets
    }

    public static let none = RecallTripAirports(chapters: [:], located: [:])

    /// The chapters and located airports of `workspace`'s photos. A photo whose position repeats across an
    /// airport's clock comparison (`AirportPhotoClockComparison.repeatedPosition`) is no evidence of either,
    /// nor is one changed since it was read (`excluded`).
    public static func make(workspace: TripWorkspace, days: [TripRecallDay], catalog: AirportCatalog,
                            comparisons: [AirportPhotoClockComparison], metadata: [UUID: PhotoMetadata],
                            excluded: Set<UUID>) throws -> Self {
        var uncertain = excluded
        for comparison in comparisons {
            for side in [AirportPhotoClockComparison.Boundary.departure, .arrival] {
                if let run = comparison.repeatedPosition(at: side, metadata: metadata, excluding: excluded) {
                    uncertain.formUnion(run.photos.map(\.id))
                }
            }
        }
        // The original pins and times stay intact. These repetitions cannot establish
        // an airport chapter or an airport location for neighboring GPS-less photos.
        let chapters = try RecallAirportChapter.index(photos: workspace.photos, days: days, catalog: catalog, excluding: uncertain)
        // A name only, from the same positions the chapters trust: a repeated position is no evidence of either.
        return Self(chapters: chapters, located: try RecallAirportChapter.locatedAirports(photos: workspace.photos, catalog: catalog, excluding: uncertain))
    }

    /// The airport a group of photos is at, for the itinerary (`RecallDayTimelineView.airport(for:)`): the
    /// chapter all of them are in, else the one their positions name. `moved` are photos the app stands
    /// elsewhere (moved, or off the route), which are not where their recorded position says.
    public func airport(of event: RecallEvent, moved: Set<UUID>) -> AirportPlace? {
        Self.airport(of: event, chapters: chapters, located: located, moved: moved)
    }

    /// `airport(of:moved:)` over a trip's `chapters` and `located` airports as a screen keeps them.
    public static func airport(of event: RecallEvent, chapters: [UUID: RecallAirportChapter], located: [UUID: AirportPlace],
                               moved: Set<UUID>) -> AirportPlace? {
        // Photos of a move's context (a mode the owner saved, say) are at their airport as nearby photos are.
        guard case .photos(let photos, let episode) = event.content,
              episode?.kind == .nearbyPhotos || (episode?.kind == .context && episode?.context?.basis.isMovement == true),
              let first = photos.first else { return nil }
        if let chapter = chapters[first.id], photos.allSatisfy({ chapters[$0.id]?.id == chapter.id }) { return chapter.airport }
        return RecallAirportChapter.airport(of: photos, kind: episode?.kind, located: located, moved: moved)
    }
}

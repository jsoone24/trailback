import Foundation
import JourneyCore

/// Everything a trip map lays out for one camera away from the main actor: the photo groups and the
/// direction arrows. They are laid out in one pass and shown in one update of the map, instead of two
/// updates at two different moments.
struct RecallMapMarksRequest: Equatable, Sendable {
    /// The camera the marks are for; nil before any camera is known.
    var projection: RecallMapProjection?
    var cluster: RecallMapClusterRequest?
    var direction: RecallMapDirectionRequest?

    /// One part's outcome: not asked for again, nothing to show, or the marks to show.
    enum Part<Value: Sendable>: Sendable {
        case unchanged
        case failed
        case laidOut(Value)
    }
    struct Marks: Sendable {
        var photos: Part<(groups: [RecallPhotoCluster], membership: [UUID: String], cells: RecallMapClusterRequest.Cells)> = .unchanged
        var arrows: Part<[RecallMapDirectionRequest.Arrow]> = .unchanged
    }

    /// Lays out only the parts that differ from `shown`, the request the map's marks were last made
    /// for: a new line arriving does not regroup the photos, and a pan that keeps the arrows' request
    /// does not lay the arrows out again. Arrows keep their ids and places within a zoom step, so an
    /// arrow that stays on the map keeps its overlay. A cancelled layout throws; a part that cannot be
    /// laid out is reported as failed and the others still arrive.
    ///
    /// The photos come first: the arrows keep clear of them, of `photos` (where the groups on the map
    /// stand) when the groups are not laid out again, so new groups lay the arrows out again too.
    func layOut(after shown: Self, cells: RecallMapClusterRequest.Cells, photos: [GeoCoordinate] = []) throws -> Marks {
        var marks = Marks()
        var photos = photos
        if cluster != shown.cluster {
            marks.photos = try Self.part {
                guard let cluster else { return ([], [:], RecallMapClusterRequest.Cells()) }
                let made = try cluster.groups(previous: cells)
                var membership: [UUID: String] = [:]
                for group in made.groups { for photo in group.photos { membership[photo.id] = group.id } }
                return (made.groups, membership, made.cells)
            }
            switch marks.photos {
            case .laidOut(let made): photos = made.groups.map(\.coordinate)
            case .failed: photos = []
            case .unchanged: break
            }
        }
        let regrouped = cluster != shown.cluster && (direction?.photoClearance ?? 0) > 0
        if direction != shown.direction || regrouped {
            marks.arrows = try Self.part { [photos] in try direction?.arrows(avoiding: photos) ?? [] }
        }
        return marks
    }

    private static func part<Value>(_ make: () throws -> Value) throws -> Part<Value> {
        do {
            let value = try make()
            try Task.checkCancellation()
            return .laidOut(value)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .failed
        }
    }
}

/// The marks request a trip map's latest drawing asked for, and the one layout that follows it.
///
/// The map used to ask through `task(id:)`, which is an `onChange` underneath. When the request
/// changes twice in one frame (a new day arrives, then its fit moves the camera; the first layout
/// pass learns the map's size), SwiftUI drops the second change ("tried to update multiple times per
/// frame") and no task starts for it; if the running layout had already finished, the map kept the
/// old marks until the camera moved. Every drawing therefore hands its request to `ask`, which
/// starts the layout itself whenever the request differs from the one last asked for. A plain
/// object: asking while drawing redraws nothing.
@MainActor final class RecallMapMarksAsk {
    /// The request the latest drawing asked for; nil while nothing is to be laid out.
    private(set) var latest: RecallMapMarksRequest?
    /// The one layout running, or the last one that ran.
    private(set) var running: Task<Void, Never>?

    /// Notes what a drawing asks for. The same request again changes nothing, so redrawing does not
    /// restart a layout; another one cancels the layout running and starts one for it, so only one
    /// layout runs at a time; nil cancels the layout and starts none.
    func ask(_ request: RecallMapMarksRequest?, layOut: @escaping @MainActor (RecallMapMarksRequest) async -> Void) {
        guard request != latest else { return }
        latest = request
        running?.cancel()
        guard request != nil else { running = nil; return }
        running = Task { [weak self] in await self?.run(layOut) }
    }

    /// The map has gone: its layout stops, and the next ask starts one again.
    func stop() {
        latest = nil
        running?.cancel()
        running = nil
    }

    /// Lays out `latest`, and again if it changed while that layout ran; stops once the last request
    /// laid out is still the latest, or when cancelled by a newer ask. What this run has laid out is
    /// its own: a new ask starts a new run that lays its request out, even one an earlier run
    /// finished, since the map may have cleared those marks meanwhile (another day shown and back).
    /// `layOut` itself skips a request the map's marks are already for.
    private func run(_ layOut: @MainActor (RecallMapMarksRequest) async -> Void) async {
        var done: RecallMapMarksRequest?
        while !Task.isCancelled, let next = latest, next != done {
            await layOut(next)
            guard !Task.isCancelled else { return }
            done = next
        }
    }
}

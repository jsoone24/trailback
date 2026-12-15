import Foundation

/// Holds verified timetable inputs only for one synchronous read transaction.
/// Saving and later trials still verify the retained source bytes independently.
final class RecallRailTrialTransitInputs {
    private var catalog: TransitRouteSnapshot?
    private var feeds: [UUID: GTFSFeed] = [:]
    private var failures: [UUID: any Error] = [:]
    private var retainedRows = 0

    func snapshot(load: () throws -> TransitRouteSnapshot) rethrows -> TransitRouteSnapshot {
        if let catalog { return catalog }
        let state = try load()
        catalog = state
        return state
    }

    func feed(for id: UUID, load: () throws -> GTFSFeed) throws -> GTFSFeed {
        try Task.checkCancellation()
        if let feed = feeds[id] { return feed }
        if let error = failures[id] { throw error }
        do {
            let feed = try load()
            try Task.checkCancellation()
            // Leave oversized feeds on the ordinary verification path rather
            // than retaining every parsed feed in a large library at once.
            if feeds.count < 4 {
                let rows = feed.stops.count + feed.trips.count + feed.routes.count + feed.calendars.count + feed.transfers.count
                    + feed.calls.values.reduce(0) { $0 + $1.count }
                    + feed.shapes.values.reduce(0) { $0 + $1.count }
                    + feed.exceptions.values.reduce(0) { $0 + $1.count }
                if rows <= 500_000 - retainedRows {
                    feeds[id] = feed
                    retainedRows += rows
                }
            }
            return feed
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            failures[id] = error
            throw error
        }
    }
}

import Foundation
import JourneyCore

/// What `TripTravelChronology.build` reads from a workspace: the same input gives the same chronology.
struct RecallChronologyInput: Equatable {
    let trip: TravelTrip
    let observations: [TrackObservation]
    let photos: [TripPhotoMoment]
    let inferred: [TripTravelChronology.InferredPlace]
    init(_ workspace: TripWorkspace, inferred: [TripTravelChronology.InferredPlace] = []) {
        trip = workspace.revision.trip; observations = workspace.observations; photos = workspace.photos; self.inferred = inferred
    }
}

/// One chronology build and who is waiting for it.
@MainActor final class RecallChronologyBuild {
    let input: RecallChronologyInput
    let task: Task<TripTravelChronology, any Error>
    fileprivate var waiters = Set<UUID>()
    fileprivate var succeeded = false
    init(input: RecallChronologyInput, task: Task<TripTravelChronology, any Error>) { self.input = input; self.task = task }
}

extension ArchiveStore {
    /// The chronology of this workspace's evidence: the build already running or done for the same
    /// evidence, or a new one (the previous one, for other evidence, is stopped).
    func recallChronologyTask(for workspace: TripWorkspace) -> Task<TripTravelChronology, any Error> {
        recallChronologyBuild(for: workspace).task
    }
    /// Where the open trip's moments stand without a measured position, for the zone their local time is
    /// in: photos the app placed (not those on a flight line), photos the owner pinned, a ticket's airports.
    func recallInferredPlaces(_ workspace: TripWorkspace) -> [TripTravelChronology.InferredPlace] {
        guard placementsReadTripID == workspace.revision.trip.id else { return [] }
        var places: [TripTravelChronology.InferredPlace] = []
        let flown = flightPathPhotoIDs
        for photo in workspace.photos {
            guard let time = photo.time else { continue }
            if let placed = photoEstimates[photo.id], !flown.contains(photo.id), !placed.isNullIsland {
                places.append(.init(id: photo.id, time: time, coordinate: placed))
            } else if photo.locationBasis == .humanAnchor, let pinned = photo.coordinate, !pinned.isNullIsland {
                places.append(.init(id: photo.id, time: time, coordinate: pinned))
            }
        }
        for flight in ticketFlights {
            places.append(.init(id: flight.ticket.readingID(0), time: flight.tookOff, coordinate: flight.ticket.origin))
            places.append(.init(id: flight.ticket.readingID(1), time: flight.landed, coordinate: flight.ticket.destination))
        }
        return places.sorted { $0.time != $1.time ? $0.time < $1.time : $0.id.uuidString < $1.id.uuidString }
    }
    private func recallChronologyBuild(for workspace: TripWorkspace) -> RecallChronologyBuild {
        let inferred = recallInferredPlaces(workspace)
        let input = RecallChronologyInput(workspace, inferred: inferred)
        if let build = recallChronologyBuild, build.input == input { return build }
        recallChronologyBuild?.task.cancel()
        let builder = recallChronologyBuilder
        let build = RecallChronologyBuild(input: input, task: Task.detached(priority: .userInitiated) { try builder(workspace, inferred) })
        recallChronologyBuild = build
        return build
    }
    /// Waits for the chronology of this workspace's evidence. When the waiting task is cancelled and no
    /// one else waits, the build stops: at once if its trip is no longer the one on screen, otherwise
    /// unless another waiter (a map change asks again right away) joins shortly after. A build that
    /// failed is let go, so the same evidence is worked out again next time.
    private func awaitRecallChronology(for workspace: TripWorkspace) async throws -> TripTravelChronology {
        let build = recallChronologyBuild(for: workspace), waiter = UUID()
        build.waiters.insert(waiter)
        do {
            let result = try await withTaskCancellationHandler {
                try await build.task.value
            } onCancel: {
                Task { @MainActor [weak self] in self?.stopWaitingForRecallChronology(build, waiter: waiter) }
            }
            build.succeeded = true
            stopWaitingForRecallChronology(build, waiter: waiter)
            return result
        } catch {
            build.waiters.remove(waiter)
            if recallChronologyBuild === build { recallChronologyBuild = nil }
            throw error
        }
    }
    private func showsRecallChronologyInput(_ input: RecallChronologyInput) -> Bool {
        tripWorkspace.map { RecallChronologyInput($0, inferred: recallInferredPlaces($0)) } == input
    }
    private func stopWaitingForRecallChronology(_ build: RecallChronologyBuild, waiter: UUID) {
        guard build.waiters.remove(waiter) != nil, build.waiters.isEmpty, recallChronologyBuild === build, !build.succeeded else { return }
        guard showsRecallChronologyInput(build.input) else { build.task.cancel(); recallChronologyBuild = nil; return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, self.recallChronologyBuild === build, build.waiters.isEmpty, !build.succeeded else { return }
            build.task.cancel(); self.recallChronologyBuild = nil
        }
    }
    /// The finished chronology kept for the same evidence belongs to the trip on screen only.
    func releaseRecallChronologyIfNotShown() {
        guard let build = recallChronologyBuild, build.waiters.isEmpty, !showsRecallChronologyInput(build.input) else { return }
        build.task.cancel(); recallChronologyBuild = nil
    }
    /// The zones a trip's first and last dates are read in: where the open trip's first day began and
    /// where its last day ended, once its days are worked out. Nil otherwise: the trip's own zone reads both.
    func periodZones(for trip: TravelTrip) -> (start: String, end: String)? {
        guard let workspace = tripWorkspace, workspace.revision.trip.id == trip.id, workspace.revision.trip.id == selectedTripID,
              let chronology = shownRecallChronology(for: workspace) else { return nil }
        return (chronology.days.first?.timeZoneID(fallback: trip.timeZoneID) ?? trip.timeZoneID,
                chronology.days.last?.timeZoneID(at: trip.end, fallback: trip.timeZoneID) ?? trip.timeZoneID)
    }
    /// Which kept chronology a workspace's days are read from: the one worked out for this very revision
    /// and analysis, or, while the same trip's next revision or analysis is worked out (a photo taken out
    /// or put back, a new analysis), the previous one, so the screen keeps its days instead of opening the
    /// trip again. Not for another trip, a past analysis looked back at, or a trip whose period or zone changed.
    enum RecallChronologyMatch: Equatable { case current, previous, none }
    /// `keptHistorical`: the kept one was worked out for a past analysis looked back at; never shown for another.
    nonisolated static func recallChronologyMatch(keptRevision: UUID?, keptAnalysis: UUID?, keptTrip: TravelTrip?,
                                                  keptHistorical: Bool = false, for workspace: TripWorkspace) -> RecallChronologyMatch {
        if keptRevision == workspace.revision.id, keptAnalysis == workspace.analysis?.id { return .current }
        let trip = workspace.revision.trip
        guard !workspace.isHistorical, !keptHistorical, let keptTrip, keptRevision != nil, keptTrip.id == trip.id, keptTrip.start == trip.start,
              keptTrip.end == trip.end, keptTrip.timeZoneID == trip.timeZoneID else { return .none }
        return .previous
    }
    private func recallChronologyMatch(for workspace: TripWorkspace) -> RecallChronologyMatch {
        Self.recallChronologyMatch(keptRevision: recallChronologyTripRevisionID, keptAnalysis: recallChronologyAnalysisID,
                                   keptTrip: recallChronologyTrip, keptHistorical: recallChronologyWasHistorical, for: workspace)
    }
    /// The chronology the screen reads this workspace's days from (`recallChronologyMatch`).
    func shownRecallChronology(for workspace: TripWorkspace) -> TripTravelChronology? {
        recallChronologyMatch(for: workspace) == .none ? nil : recallChronology
    }
    /// The days are worked out for exactly this revision and analysis (or could not be). Work that changes
    /// what is saved from the days waits for this; what is only shown reads `hasResolvedRecallDates`.
    func recallChronologyIsCurrent(for workspace: TripWorkspace) -> Bool {
        recallChronologyMatch(for: workspace) == .current && (recallChronology != nil || !recallChronologyError.isEmpty)
    }
    /// The trip screen can show this workspace's days: its own, or the same trip's previous ones meanwhile.
    func hasResolvedRecallDates(for workspace: TripWorkspace) -> Bool {
        recallChronologyIsCurrent(for: workspace) || shownRecallChronology(for: workspace) != nil
    }

    func recallDays(for workspace: TripWorkspace) throws -> [TripRecallDay] {
        if let shown = shownRecallChronology(for: workspace) { return shown.days }
        return try TripRecallDay.days(for: workspace.revision.trip)
    }
    func recallDisplayZone(at time: Date, in workspace: TripWorkspace) -> String {
        let fallback = workspace.revision.trip.timeZoneID
        guard let day = shownRecallChronology(for: workspace)?.days.first(where: { $0.contains(time) }) else { return fallback }
        return day.timeZoneID(at: time, fallback: fallback)
    }
    /// What the kept chronology and the air legs beside it were worked out from; the map's airport stops
    /// are shown only while it is this workspace's.
    func recallChronologyKey(for workspace: TripWorkspace) -> String {
        "\(workspace.revision.id):\(workspace.analysis?.id.uuidString ?? "none"):\(tripWorkspaceGeneration)"
            + ":\(recallInferredPlaces(workspace).hashValue)"
    }
    func prepareRecallChronology(_ workspace: TripWorkspace) async {
        let key = recallChronologyKey(for: workspace)
        guard recallChronologyKey != key || !recallChronologyIsCurrent(for: workspace) else { return }
        let request = UUID()
        recallChronologyRequest = request
        recallChronologyKey = key
        // What is shown stays until the new answer replaces it, so the itinerary is not redrawn twice.
        if !recallAirLegError.isEmpty { recallAirLegError = "" }
        do {
            let result = try await awaitRecallChronology(for: workspace)
            try Task.checkCancellation()
            guard recallChronologyKey == key, recallChronologyRequest == request, tripWorkspace?.revision.id == workspace.revision.id else { return }
            if recallChronology != result { recallChronology = result }
            if !recallChronologyError.isEmpty { recallChronologyError = "" }
            if recallChronologyTripRevisionID != workspace.revision.id { recallChronologyTripRevisionID = workspace.revision.id }
            if recallChronologyAnalysisID != workspace.analysis?.id { recallChronologyAnalysisID = workspace.analysis?.id }
            if recallChronologyTrip != workspace.revision.trip { recallChronologyTrip = workspace.revision.trip }
            if recallChronologyWasHistorical != workspace.isHistorical { recallChronologyWasHistorical = workspace.isHistorical }
        } catch is CancellationError {
            if recallChronologyKey == key, recallChronologyRequest == request { recallChronologyKey = "" }
        } catch {
            guard recallChronologyKey == key, recallChronologyRequest == request else { return }
            recallChronology = nil; recallChronologyError = error.localizedDescription
            recallChronologyTripRevisionID = workspace.revision.id; recallChronologyAnalysisID = workspace.analysis?.id
            recallChronologyTrip = workspace.revision.trip; recallChronologyWasHistorical = workspace.isHistorical
        }
        guard !Task.isCancelled, recallChronologyKey == key, recallChronologyRequest == request else { return }
        do {
            let changed = snapshot?.changedPhotoIDs ?? []
            let reviews = snapshot?.trips.reviews ?? [], partitions = recallRoutePartitions.map(\.revision)
            let catalog = await tripAirportCatalog(workspace)
            let worker = Task.detached(priority: .utility) {
                // The two read the same workspace and nothing of each other: both at once.
                async let conflicts = RecallAirClockConflict.detect(in: workspace)
                let legs = try RecallAirLegCandidate.scan(workspace: workspace, catalog: catalog.get(), reviews: reviews, partitions: partitions, excludingChangedPhotos: changed)
                return try await (legs, conflicts)
            }
            let candidates = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            try Task.checkCancellation()
            if recallChronologyKey == key, recallChronologyRequest == request { recallAirLegs = candidates.0.legs; recallAirportClockComparisons = candidates.0.clockComparisons; recallAirClockConflicts = candidates.1 }
        } catch is CancellationError {} catch {
            if recallChronologyKey == key, recallChronologyRequest == request { recallAirLegError = error.localizedDescription }
        }
        guard !Task.isCancelled, recallChronologyKey == key, recallChronologyRequest == request else { return }
        if !workspace.isHistorical, let days = try? recallDays(for: workspace) {
            let excluded = snapshot?.changedPhotoIDs ?? []
            let comparisons = recallAirportClockComparisons
            let inputs = photos
            let catalog = await tripAirportCatalog(workspace)
            let worker = Task.detached(priority: .utility) {
                let relevant = Set(comparisons.flatMap { ($0.first.photos + $0.second.photos).map(\.id) })
                let metadata = Dictionary(inputs.lazy.filter { relevant.contains($0.id) }.map { ($0.id, $0.metadata) },
                                          uniquingKeysWith: { first, _ in first })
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
                let chapters = try RecallAirportChapter.index(photos: workspace.photos, days: days,
                    catalog: catalog.get(), excluding: uncertain)
                // A name only, from the same positions the chapters trust: a repeated position is no evidence of either.
                return (chapters, try RecallAirportChapter.locatedAirports(photos: workspace.photos, catalog: catalog.get(), excluding: uncertain))
            }
            let chapters = try? await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled, recallChronologyKey == key, recallChronologyRequest == request else { return }
            let next = chapters?.0 ?? [:], located = chapters?.1 ?? [:]
            if recallAirportChapters != next { recallAirportChapters = next }
            if recallLocatedAirports != located { recallLocatedAirports = located }
        }
    }
}

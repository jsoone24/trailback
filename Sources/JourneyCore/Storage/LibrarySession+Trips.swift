import Foundation

extension LibrarySession {
    /// `history` false reads each trip's newest revision only (what `trips` is made of); older revisions are read when asked for
    /// (`tripSnapshot()`), by the few readers of a trip's earlier versions.
    func tripSnapshot(history: Bool = true) throws -> TripSnapshot {
        var trace = SnapshotStepTrace("trips")
        let revisions = history ? try database.entities("tripRevision", as: TripRevision.self) : try database.latestTripRevisionRecords()
        trace.step("revisions \(revisions.count)")
        let analyses = lightSnapshots ? [] : try database.entities("tripAnalysis", as: TripAnalysis.self)
        trace.step("analyses \(analyses.count)")
        let reviews = try database.entities("tripReview", as: TripReviewRevision.self)
        trace.step("reviews \(reviews.count)")
        return TripSnapshot(revisions: revisions, analyses: analyses, reviews: reviews)
    }
    /// Names the library state as this connection sees it: it differs after any write, a rollback or another connection's commit.
    public func changeToken() throws -> String { String(describing: try database.cacheStamp()) }
    /// Every revision of every trip, for the readers of a trip's earlier versions when the library was opened without them.
    public func tripRevisionHistory() throws -> TripSnapshot { try tripSnapshot() }
    /// The trips as `tripSnapshot().trips` has them, without reading older revisions or any analysis.
    func currentTrips() throws -> [TripRevision] { try database.latestTripRevisions() }
    /// The newest revision of one trip, as `tripSnapshot().trips` has it.
    func currentTrip(id: UUID) throws -> TripRevision? { try database.latestTripRevision(tripID: id) }
    func tripReviews() throws -> [TripReviewRevision] { try database.entities("tripReview", as: TripReviewRevision.self) }
    /// The candidate reviews only, for `review(for:analysisID:)`; its revisions and analyses are empty.
    func tripReviewSnapshot() throws -> TripSnapshot { TripSnapshot(revisions: [], analyses: [], reviews: try tripReviews()) }

    /// The modes the owner says were not used on a trip; empty when nothing was saved for it.
    public func tripUnusedModes(tripID: UUID) throws -> Set<TravelMode> {
        Set(try tripTravelFacts(tripID: tripID)?.unusedModes ?? [])
    }
    func tripTravelFacts(tripID: UUID) throws -> TripTravelFacts? {
        if let rows = database.rowsOfTrip(kind: "tripTravelFacts", tripID: tripID, newestOnly: true) {
            return try database.decodeAll(rows, as: TripTravelFacts.self).last { $0.tripID == tripID }
        }
        return try database.entities("tripTravelFacts", as: TripTravelFacts.self).last { $0.tripID == tripID }
    }

    /// Saves the modes not used on one day of a trip as a new record that keeps the trip's own and the
    /// other days'; nil when they are already in force. The trip's revision and analysis are not touched.
    /// With `days` (the itinerary's days now), every kept day takes its span from the day of its id, so
    /// moves follow each day's choice by the day the itinerary shows.
    @discardableResult public func saveDayUnusedModes(tripID: UUID, day: TripRecallDay, modes: Set<TravelMode>,
                                                      days current: [TripRecallDay] = []) throws -> TripTravelFacts? {
        guard modes.isSubset(of: TripTravelFacts.choices) else { throw LibraryError.temporal(String(localized: "이날 타지 않은 이동 수단을 다시 선택하세요.")) }
        guard try (currentTrip(id: tripID) != nil) else { throw LibraryError.temporal(String(localized: "보관함에서 여행을 찾을 수 없습니다.")) }
        let previous = try tripTravelFacts(tripID: tripID)
        var days = (previous?.days ?? []).filter { $0.dayID != day.id }
        if !modes.isEmpty {
            days.append(.init(dayID: day.id, start: day.interval.start, end: day.interval.end, unusedModes: TripTravelFacts.choices.filter(modes.contains)))
        }
        return try saveDays(TripTravelFacts.Day.aligned(days, to: current), tripID: tripID, previous: previous)
    }

    /// Rules one mode out of a day, or takes it back, on top of what is saved for that day now: two
    /// choices made before the first one's save is read back both stay.
    @discardableResult public func saveDayUnusedMode(_ mode: TravelMode, unused: Bool, tripID: UUID, day: TripRecallDay,
                                                     days current: [TripRecallDay] = []) throws -> TripTravelFacts? {
        var modes = Set(try tripTravelFacts(tripID: tripID)?.days?.first { $0.dayID == day.id }?.unusedModes ?? [])
        if unused { modes.insert(mode) } else { modes.remove(mode) }
        return try saveDayUnusedModes(tripID: tripID, day: day, modes: modes, days: current)
    }

    /// Gives each day's ruled-out modes the span of the day of its id in `days` (the itinerary's days
    /// now); nil when every span is already that. The modes are not changed.
    @discardableResult public func alignDayUnusedModes(tripID: UUID, days current: [TripRecallDay]) throws -> TripTravelFacts? {
        guard let previous = try tripTravelFacts(tripID: tripID), let days = previous.days else { return nil }
        return try saveDays(TripTravelFacts.Day.aligned(days, to: current), tripID: tripID, previous: previous)
    }

    private func saveDays(_ days: [TripTravelFacts.Day], tripID: UUID, previous: TripTravelFacts?) throws -> TripTravelFacts? {
        guard days != (previous?.days ?? []) else { return nil }
        var facts = TripTravelFacts(id: UUID(), tripID: tripID, unusedModes: previous?.unusedModes ?? [], createdAt: Date(), supersedesID: previous?.id)
        facts.days = days.isEmpty ? nil : days
        try database.insert(facts, id: facts.id, kind: "tripTravelFacts")
        return facts
    }

    /// Saves the modes not used on a trip as a new record; nil when they are already in force.
    /// The trip's revision and analysis are not touched.
    @discardableResult public func saveTripUnusedModes(tripID: UUID, modes: Set<TravelMode>) throws -> TripTravelFacts? {
        guard modes.isSubset(of: TripTravelFacts.choices) else { throw LibraryError.temporal(String(localized: "이 여행에서 타지 않은 이동 수단을 다시 선택하세요.")) }
        guard try (currentTrip(id: tripID) != nil) else { throw LibraryError.temporal(String(localized: "보관함에서 여행을 찾을 수 없습니다.")) }
        let previous = try database.lastEntity("tripTravelFacts", tripID: tripID, as: TripTravelFacts.self)
        guard Set(previous?.unusedModes ?? []) != modes else { return nil }
        var facts = TripTravelFacts(id: UUID(), tripID: tripID, unusedModes: TripTravelFacts.choices.filter(modes.contains),
            createdAt: Date(), supersedesID: previous?.id)
        facts.days = previous?.days
        try database.insert(facts, id: facts.id, kind: "tripTravelFacts")
        return facts
    }

    @discardableResult public func saveTrip(id: UUID? = nil, title: String, start: Date, end: Date, timeZoneID: String, photoIDs: [UUID], evidenceSourceIDs: [UUID]) throws -> TripRevision {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 200, start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite,
              end >= start, TimeZone(identifier: timeZoneID) != nil else { throw LibraryError.temporal(String(localized: "여행 이름을 입력하고 시작·종료 시각과 표시할 시간대를 확인하세요.")) }
        let current = try id.flatMap { try currentTrip(id: $0) }
        guard id == nil || current != nil else { throw LibraryError.temporal(String(localized: "보관함에서 여행을 찾을 수 없습니다.")) }
        let photos = Set(try database.photos().map(\.id))
        let sources = Set(try evidenceSourceRecords().map(\.id))
        guard Set(photoIDs).isSubset(of: photos), Set(evidenceSourceIDs).isSubset(of: sources) else { throw LibraryError.temporal(String(localized: "이 보관함에 있는 사진과 위치 자료를 선택하세요.")) }
        let trip = TravelTrip(id: current?.trip.id ?? UUID(), title: title, start: start, end: end, timeZoneID: timeZoneID,
            photoIDs: Set(photoIDs).sorted { $0.uuidString < $1.uuidString }, evidenceSourceIDs: Set(evidenceSourceIDs).sorted { $0.uuidString < $1.uuidString })
        let revision = TripRevision(id: UUID(), trip: trip, createdAt: Date(), supersedesID: current?.id)
        try database.insert(revision, id: revision.id, kind: "tripRevision")
        return revision
    }

    public func tripWorkspace(tripID: UUID, analysisID: UUID? = nil) throws -> TripWorkspace {
        // Every step of a calculation asks for it; it is read again only once the library changed.
        try remembered(\.workspace, key: .init(tripID: tripID, analysisID: analysisID), ignoringReadings: true, same: ==) {
            try readTripWorkspace(tripID: tripID, analysisID: analysisID)
        }
    }

    /// `overlapping` false works the trip's photo bundle out where `currentTripSourceIDs` asks for it, as
    /// before; true works it out on a helper thread while the session reads the rest (the same values,
    /// the same errors in the same order). `width` 1 builds the photo moments and their neighbours one
    /// photo at a time, as before; above it a large trip builds them in parts of `perPart` photos on
    /// that many threads (the same values in the same order, the same first error).
    func readTripWorkspace(tripID: UUID, analysisID: UUID?, overlapping: Bool = RoutingTuning.workers > 1,
                           width: Int = RoutingTuning.workers, perPart: Int = 64) throws -> TripWorkspace {
        // Only the newest revision and the analysis in use are read, never the older ones.
        guard let revision = try currentTrip(id: tripID) else { throw LibraryError.temporal(String(localized: "보관함에서 여행을 찾을 수 없습니다.")) }
        // A trip's workspace reads the points of its own sources only; an older analysis may rest on others, so it reads them all.
        var trace = SnapshotStepTrace("workspace")
        let temporal = analysisID == nil ? try temporalSnapshot(tripSources: Set(revision.trip.evidenceSourceIDs)) : try temporalSnapshot(includePhotoGPS: true)
        trace.step("temporal")
        if let analysisID {
            guard let analysis = try database.tripAnalysis(id: analysisID),
                  let saved = try database.tripRevision(id: analysis.tripRevisionID), saved.trip.id == tripID else { throw LibraryError.temporal(String(localized: "이 여행에 저장된 분석을 찾을 수 없습니다.")) }
            let ids = Set(analysis.observationIDs ?? (analysis.visits.flatMap(\.pointIDs) + analysis.movements.flatMap(\.pointIDs)))
            try verifyTripPhotoGPSSources(Set(saved.trip.evidenceSourceIDs), temporal: temporal)
            var historical = makeTripWorkspace(revision: saved, analysis: analysis, stale: false, observations: temporal.points.filter { ids.contains($0.id) }, moments: analysis.photos, intervals: analysis.providerIntervals ?? [], historical: true,
                width: width, perPart: perPart)
            historical.unusedModes = try tripUnusedModes(tripID: tripID)
            historical.dayUnusedModes = try tripTravelFacts(tripID: tripID)?.days ?? []
            return historical
        }
        let trip = revision.trip
        let allPhotos = try keptPhotos()
        trace.step("kept photos \(allPhotos.count)")
        let memberPhotos = Set(trip.photoIDs)
        // Which photo source is the trip's own needs the bundle its photos make now, worked out from values
        // already read. With `overlapping` it is worked out on a helper thread while the session reads the
        // place stops, photo moments, analysis and travel facts below, none of which depend on it; the
        // sources are settled before anything uses them. A task already cancelled works it out here, as
        // before, so it stops where it did; a cancel arriving meanwhile is met after it, as it could be before.
        let plan = try tripSourcePlan(trip: trip, temporal: temporal)
        trace.step("source plan")
        let expected = ParallelWork.started(width: overlapping && plan.decided == nil && !Task.isCancelled ? 2 : 1) {
            plan.expected(trip: trip, photos: allPhotos, temporal: temporal)
        }
        func settledSources() throws -> Set<UUID> {
            let found = expected.join()
            if RoutingTuning.verifies, overlapping {
                // Worked out again in the task, a cancel since stops it; the helper thread never saw one.
                let plain = plan.expected(trip: trip, photos: allPhotos, temporal: temporal)
                if case .failure(let error) = plain, error is CancellationError {} else {
                    precondition(TripSourcePlan.same(found, plain), "trip photo bundle worked out ahead differs")
                }
            }
            return try finishTripSourceIDs(plan, expected: found, temporal: temporal)
        }
        // The owner's 위치 are places the route passes through, like a photo the owner placed.
        let placeStops: [TripPlaceStop]
        let moments: [TripPhotoMoment], analysisMoments: [TripPhotoMoment]
        let analysis: TripAnalysis?
        // Read here, thrown where they were read before: after every step that could throw first.
        let unusedModes: Result<Set<TravelMode>, Error>, travelFacts: Result<TripTravelFacts?, Error>
        do {
            placeStops = try tripPlaceStops(tripID: tripID).filter { $0.time >= trip.start && $0.time <= trip.end }
            trace.step("place stops")
            (moments, analysisMoments) = try Self.tripPhotoMoments(allPhotos.filter { memberPhotos.contains($0.id) }, trip: trip,
                temporal: temporal, width: width, perPart: perPart)
            trace.step("photo moments")
            analysis = try keptLatestTripAnalysis(revisionIDs: try database.tripRevisionIDs(tripID: tripID))
            trace.step("saved analysis")
            unusedModes = Result { try tripUnusedModes(tripID: tripID) }
            travelFacts = Result { try tripTravelFacts(tripID: tripID) }
        } catch {
            // The sources were settled before these reads: an error of theirs is the one thrown.
            _ = try settledSources()
            throw error
        }
        trace.step("place stops, moments, analysis")
        let memberSources = try settledSources()
        trace.step("settled sources")
        let recorded = temporal.points.filter { memberSources.contains($0.sourceID) && $0.timestamp >= trip.start && $0.timestamp <= trip.end }
        let observations = recorded + TripPlaceStop.routeObservations(placeStops, among: recorded)
        let intervals = temporal.intervals.filter { memberSources.contains($0.sourceID) && $0.end >= trip.start && $0.start <= trip.end }
        let pairs = try ReviewedShutterPair.identify(trip: trip, photos: allPhotos, moments: analysisMoments,
            clocks: temporal.clockRevisions, points: recorded)
        let coincident = try CoincidentPhotoWaypoint.identify(photos: allPhotos, moments: analysisMoments, points: recorded)
        trace.step("pairs, coincident")
        // The signature and the workspace read only what they were given and neither needs the other's result, so they are worked
        // out side by side; a failing signature is thrown after the workspace is made, as it was thrown before it was made
        // (making the workspace throws nothing).
        let coincidentForSignature = analysis?.coincidentPhotoWaypoints == nil ? nil : coincident
        let signatureWork = ParallelWork.started(width: overlapping && !Task.isCancelled ? 2 : 1) {
            Result { try TripAnalyzer.signature(revision: revision, points: observations, photos: analysisMoments, intervals: intervals, shutterPairs: pairs,
                coincident: coincidentForSignature) }
        }
        var workspace = makeTripWorkspace(revision: revision, analysis: analysis, stale: false, observations: observations, moments: moments, intervals: intervals, historical: false,
            width: width, perPart: perPart)
        trace.step("make workspace")
        let signature = try signatureWork.join().get()
        workspace.isAnalysisStale = analysis.map { $0.inputSignature != signature } ?? false
        trace.step("signature")
        workspace.coincidentPhotoWaypoints = coincident
        workspace.placeStops = placeStops
        workspace.unusedModes = try unusedModes.get()
        workspace.dayUnusedModes = try travelFacts.get()?.days ?? []
        workspace.reviewedShutterPairs = pairs
        if temporal.locationRevisions.contains(where: { $0.placeAssociationOnly == true }) { workspace.analysisPhotos = analysisMoments }
        return workspace
    }

    /// The moments of a trip's photos (`photos` in library order): the moments shown, and the moments the
    /// analysis routes on. Each photo's is worked out from its own record and the snapshot alone, so a
    /// large trip is worked out in parts on `width` threads and put back in order; the error thrown is
    /// the first photo's in order, as the one-at-a-time loop threw it. The caller's cancellation is not
    /// looked at, as it was not before. The self-check works them out one at a time again and compares.
    static func tripPhotoMoments(_ photos: [PhotoRecord], trip: TravelTrip, temporal: TemporalSnapshot,
                                 width: Int, perPart: Int) throws -> (shown: [TripPhotoMoment], analysis: [TripPhotoMoment]) {
        func build(_ photos: ArraySlice<PhotoRecord>) throws -> (shown: [TripPhotoMoment], analysis: [TripPhotoMoment]) {
            var moments: [TripPhotoMoment] = [], analysisMoments: [TripPhotoMoment] = []
            for photo in photos {
                let time = try CameraClock.resolve(photo.metadata, parameters: temporal.clockParameters(for: photo.id)).corrected
                if let time, time < trip.start || time > trip.end { continue }
                let location = temporal.locationRevision(for: photo.id)
                let clockID = temporal.clockRevision(for: photo.id)?.id
                let routeLocation = location?.placeAssociationOnly == true ? temporal.routingLocationRevision(for: photo.id) : location
                let stale = routeLocation?.manualAnchor == nil && routeLocation?.estimate != nil && routeLocation?.clockRevisionID != clockID
                let reviewed = stale ? nil : routeLocation?.estimate
                let manual = routeLocation?.manualAnchor
                let embedded: GeoCoordinate?
                if let latitude = photo.metadata.latitude, let longitude = photo.metadata.longitude {
                    embedded = try? GeoCoordinate(latitude: latitude, longitude: longitude)
                } else { embedded = nil }
                let moment = TripPhotoMoment(photoID: photo.id, time: time, coordinate: manual?.coordinate ?? reviewed?.coordinate ?? embedded,
                    locationBasis: manual?.coordinate != nil ? (manual?.isEstimate == true ? .reviewedEstimate : .humanAnchor) : (reviewed != nil ? .reviewedEstimate : (embedded != nil ? .embedded : (manual != nil ? .humanAnchor : .unknown))),
                    clockRevisionID: clockID, locationRevisionID: routeLocation?.id, manualAnchor: manual)
                analysisMoments.append(moment)
                if location?.placeAssociationOnly == true {
                    moments.append(TripPhotoMoment(photoID: photo.id, time: time, coordinate: moment.coordinate,
                        locationBasis: moment.coordinate == nil && location?.manualAnchor != nil ? .humanAnchor : moment.locationBasis,
                        clockRevisionID: clockID, locationRevisionID: location?.id, manualAnchor: location?.manualAnchor))
                } else { moments.append(moment) }
            }
            return (moments, analysisMoments)
        }
        let parts = Database.decodingParts(photos.count, perPart: perPart)
        guard width > 1, parts.count > 1 else { return try build(photos[...]) }
        let inParts: [(shown: [TripPhotoMoment], analysis: [TripPhotoMoment])]
        do { inParts = try ParallelWork.orderedMap(parts, width: width, observesTask: false) { try build(photos[$0]) } }
        catch {
            if RoutingTuning.verifies {
                // Nothing here reads anything but its arguments, so the plain order meets the same error.
                let plain = Result { try build(photos[...]) }
                if case .failure(let first) = plain { precondition(String(describing: first) == String(describing: error), "trip photo moments in parts fail differently") }
                else { preconditionFailure("trip photo moments in parts fail where one at a time does not") }
            }
            throw error
        }
        let built = (shown: inParts.flatMap(\.shown), analysis: inParts.flatMap(\.analysis))
        if RoutingTuning.verifies {
            let plain = try build(photos[...])
            precondition(plain.shown == built.shown && plain.analysis == built.analysis, "trip photo moments in parts differ from one at a time")
        }
        return built
    }

    /// The recorded positions within 500 m and ten minutes of each placed photo, by photo id. Each photo
    /// asks the index alone, so a large trip asks in parts on `width` threads; the answers are put into
    /// the dictionary in the order of `moments`, as the one-at-a-time loop put them. The self-check asks
    /// one at a time again and compares.
    static func photoNeighborIDs(_ moments: [TripPhotoMoment], index: ObservationIndex, width: Int, perPart: Int) -> [UUID: [UUID]] {
        func near(_ moment: TripPhotoMoment) -> [UUID]? {
            guard let coordinate = moment.coordinate, let time = moment.time else { return nil }
            return index.near(coordinate, radiusMeters: 500, during: DateInterval(start: time.addingTimeInterval(-600), duration: 1200)).map(\.id)
        }
        func oneByOne() -> [UUID: [UUID]] {
            var neighbors: [UUID: [UUID]] = [:]
            for moment in moments {
                if let found = near(moment) { neighbors[moment.id] = found }
            }
            return neighbors
        }
        let parts = Database.decodingParts(moments.count, perPart: perPart)
        guard width > 1, parts.count > 1,
              // Nothing here throws and the caller's cancellation is not looked at, so the map always finishes.
              let inParts = try? ParallelWork.orderedMap(parts, width: width, observesTask: false, { moments[$0].map(near) })
        else { return oneByOne() }
        var neighbors: [UUID: [UUID]] = [:]
        for (moment, found) in zip(moments, inParts.joined()) {
            if let found { neighbors[moment.id] = found }
        }
        if RoutingTuning.verifies { precondition(neighbors == oneByOne(), "photo neighbours asked in parts differ from one at a time") }
        return neighbors
    }

    private func makeTripWorkspace(revision: TripRevision, analysis: TripAnalysis?, stale: Bool, observations: [TrackObservation], moments: [TripPhotoMoment], intervals: [SemanticInterval], historical: Bool,
                                   width: Int, perPart: Int) -> TripWorkspace {
        let neighbors = Self.photoNeighborIDs(moments, index: ObservationIndex(points: observations), width: width, perPart: perPart)
        return TripWorkspace(revision: revision, analysis: analysis, isAnalysisStale: stale, observations: observations, photos: moments, photoNeighborIDs: neighbors, intervals: intervals, isHistorical: historical)
    }

    @discardableResult public func analyzeTrip(tripID: UUID, includePhotoGPS: Bool = false) throws -> TripAnalysis {
        try analyzeTrip(tripID: tripID, photoEvidence: includePhotoGPS ? .exifGPS : .keepLinkedSources)
    }

    @discardableResult public func analyzeTrip(tripID: UUID, photoEvidence: TripPhotoEvidenceMode,
        preservingUnchangedRoadsOutside day: TripRecallDay? = nil, groupCoincidentPhotos: Bool = false,
        recalculatingPhoto photoID: UUID?, carryingUnchangedRoads: Bool = false) throws -> TripAnalysis {
        try analyzeTrip(tripID: tripID, photoEvidence: photoEvidence, preservingUnchangedRoadsOutside: day,
            groupCoincidentPhotos: groupCoincidentPhotos, recalculatingPhotos: photoID.map { [$0] } ?? [],
            carryingUnchangedRoads: carryingUnchangedRoads)
    }

    /// With `photoIDs`, only the moves into and out of those photos are worked out again; every other
    /// unchanged road is kept. A day scope with them would drop the rest of that day's roads, so the two are refused together.
    /// `earlier`, with `carryingUnchangedRoads`: an analysis of the trip before the current one (photos put
    /// back by undo). A move the current analysis lacks and that one has as it is gets its roads from there,
    /// as they were drawn: journey slices too, which a pass over some days does not plan again.
    @discardableResult public func analyzeTrip(tripID: UUID, photoEvidence: TripPhotoEvidenceMode,
        preservingUnchangedRoadsOutside day: TripRecallDay? = nil, groupCoincidentPhotos: Bool = false,
        recalculatingPhotos photoIDs: Set<UUID> = [], carryingUnchangedRoads: Bool = false,
        restoringRoadsFrom earlier: UUID? = nil) throws -> TripAnalysis {
        let previous: TripAnalysis?, result: TripAnalysis
        // Working the whole trip out again relinks its photo locations and carries the owner's choices over.
        // An analysis that keeps every unchanged road (a photo taken out or put back) is not such a rewrite.
        if day == nil, photoIDs.isEmpty, !carryingUnchangedRoads { snapshotBeforeAutomaticRewrite("trip analysis") }
        try database.execute("BEGIN IMMEDIATE")
        do {
            if !photoIDs.isEmpty {
                guard day == nil, photoEvidence == .exifGPSAndCorrections,
                      let tripPhotos = try currentTrip(id: tripID)?.trip.photoIDs, photoIDs.isSubset(of: tripPhotos)
                else { throw AIPhotoError.invalidContext }
            }
            if photoEvidence != .keepLinkedSources {
                try linkTripPhotoGPS(tripID:tripID,includeHumanPlaces:photoEvidence == .exifGPSAndHumanPlaces || photoEvidence == .exifGPSAndCorrections,
                    includeReviewedEstimates:photoEvidence == .exifGPSAndCorrections)
            }
            let workspace = try tripWorkspace(tripID: tripID)
            let previouslyEnabled = workspace.analysis?.coincidentPhotoWaypoints != nil
            let upgrade = groupCoincidentPhotos && !previouslyEnabled && !workspace.coincidentPhotoWaypoints.isEmpty
            // An analysis made by older chain rules is made again, though its inputs are the same.
            let current = (workspace.analysis?.ruleVersion ?? 0) >= TripAnalyzer.ruleVersion
            if let existing = workspace.analysis, !workspace.isAnalysisStale, !upgrade, current { try database.execute("COMMIT"); return existing }
            let analysis = try TripAnalyzer.analyze(revision: workspace.revision, points: workspace.observations,
                photos: workspace.analysisPhotos ?? workspace.photos, intervals: workspace.intervals, shutterPairs: workspace.reviewedShutterPairs,
                coincident: previouslyEnabled || upgrade ? workspace.coincidentPhotoWaypoints : nil)
            try database.insert(analysis, id: analysis.id, kind: "tripAnalysis")
            // Moves that only the analysis before the previous one had as they are now (a photo put back):
            // their roads and the owner's choices come from that one.
            var restoredFrom: (TripAnalysis, Set<UUID>)?
            // A change that moves no route point (an estimated time for a photo without GPS) keeps every road.
            if (day != nil || !photoIDs.isEmpty || carryingUnchangedRoads), let previous = workspace.analysis {
                let kept = try carryUnchangedRecallRoads(workspace: workspace, previous: previous, analysis: analysis, outside: day, excludingPhotos: photoIDs)
                if carryingUnchangedRoads, day == nil, photoIDs.isEmpty, let earlier, earlier != previous.id,
                   let older = try database.tripAnalysis(id: earlier) {
                    try carryUnchangedRecallRoads(workspace: workspace, previous: older, analysis: analysis, outside: nil,
                        excludingPhotos: [], skipping: kept)
                    restoredFrom = (older, kept)
                }
            }
            // What the owner saved for a move stays with the same move of the new analysis.
            if let previous = workspace.analysis {
                try carryOwnerRouteChoices(tripID: tripID, previous: previous, analysis: analysis)
                // Only for moves the previous analysis did not have as they are: a choice taken back there stays taken back.
                if let (older, kept) = restoredFrom {
                    try carryOwnerRouteChoices(tripID: tripID, previous: older, analysis: analysis, skipping: kept)
                }
                try carryRecallRailLines(tripID: tripID, previous: previous, analysis: analysis)
            }
            try database.execute("COMMIT")
            previous = workspace.analysis; result = analysis
        } catch { try? database.execute("ROLLBACK"); throw error }
        // The stages the owner saved for a move follow it too. Each is saved in its own transaction
        // after the analysis; one that cannot be carried stays with the old analysis.
        if let previous {
            do { try carryRecallRoutePartitions(tripID: tripID, previous: previous, analysis: result) }
            catch is CancellationError { throw CancellationError() }
            catch { /* the new analysis stands; the stages stay in the old one's history */ }
        }
        return result
    }

    @discardableResult public func reviewTripCandidate(tripID: UUID, analysisID: UUID, candidateID: UUID,
        decision: TripReviewRevision.Decision, title: String, mode: TravelMode = .unknown, reason: String) throws -> TripReviewRevision {
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, analysis.id == analysisID, !workspace.isAnalysisStale else {
            throw LibraryError.temporal(String(localized: "여행 자료가 변경됐습니다. 여행을 다시 분석한 뒤 현재 경로 후보를 검토하세요."))
        }
        guard analysis.visits.contains(where: { $0.id == candidateID }) || analysis.movements.contains(where: { $0.id == candidateID }) || analysis.providerIntervals?.contains(where: { $0.id == candidateID }) == true,
              !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 500, reason.count <= 4000 else {
            throw LibraryError.temporal(String(localized: "현재 후보를 선택하고 판단 근거를 4,000자 이내로 적으세요."))
        }
        let previous = try tripReviewSnapshot().review(for: candidateID, analysisID: analysisID)
        let revision = TripReviewRevision(id: UUID(), analysisID: analysisID, candidateID: candidateID, decision: decision, title: title,
            mode: mode, reason: reason, createdAt: Date(), supersedesID: previous?.id)
        try database.insert(revision, id: revision.id, kind: "tripReview")
        return revision
    }

    /// The owner's decision on a move of `analysisID`, made while the trip may have moved on: taking a photo
    /// out or putting one back saves a new revision (its analysis goes stale until worked out again) and
    /// works out a new analysis, which takes the owner's choices along (`carryOwnerRouteChoices`). The
    /// decision is kept on the analysis it was made on; when a newer analysis already stands, it is written
    /// on the same move there too (`RecallMovementMatch`), as carrying would have. Returns the move in the
    /// analysis in use now: nil while none stands yet (the one to come carries the decision) or when the
    /// move did not survive the change.
    @discardableResult public func reviewTripMove(tripID: UUID, analysisID: UUID, movementID: UUID,
        decision: TripReviewRevision.Decision, title: String, mode: TravelMode = .unknown, reason: String) throws -> UUID? {
        let current = try tripWorkspace(tripID: tripID)
        if let analysis = current.analysis, analysis.id == analysisID, !current.isAnalysisStale {
            try reviewTripCandidate(tripID: tripID, analysisID: analysisID, candidateID: movementID, decision: decision, title: title,
                mode: mode, reason: reason)
            return movementID
        }
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 500, reason.count <= 4000 else {
            throw LibraryError.temporal(String(localized: "현재 후보를 선택하고 판단 근거를 4,000자 이내로 적으세요."))
        }
        guard let earlier = try database.tripAnalysis(id: analysisID), earlier.movements.contains(where: { $0.id == movementID }),
              let saved = try database.tripRevision(id: earlier.tripRevisionID), saved.trip.id == tripID else {
            throw LibraryError.temporal(String(localized: "이 이동을 이 여행의 분석에서 찾을 수 없습니다."))
        }
        let reviews = try tripReviewSnapshot()
        let kept = TripReviewRevision(id: UUID(), analysisID: analysisID, candidateID: movementID, decision: decision, title: title,
            mode: mode, reason: reason, createdAt: Date(), supersedesID: reviews.review(for: movementID, analysisID: analysisID)?.id)
        try database.insert(kept, id: kept.id, kind: "tripReview")
        guard let analysis = current.analysis, !current.isAnalysisStale,
              let now = try movement(movementID, of: earlier, in: current) else { return nil }
        let carried = TripReviewRevision(id: UUID(), analysisID: analysis.id, candidateID: now, decision: decision, title: title,
            mode: mode, reason: reason, createdAt: kept.createdAt, supersedesID: reviews.review(for: now, analysisID: analysis.id)?.id)
        try database.insert(carried, id: carried.id, kind: "tripReview")
        return now
    }

    /// The move of `analysisID` in the analysis the trip uses now: itself on that analysis, otherwise the
    /// same move worked out again (or the move it became part of). Nil while the trip's analysis is stale.
    /// The owner's last decision on the earlier move is written on it when that analysis does not have it
    /// yet (a decision made while the analysis was being worked out, after it had taken the earlier ones).
    @discardableResult public func carryTripMoveReview(tripID: UUID, analysisID: UUID, movementID: UUID) throws -> UUID? {
        let current = try tripWorkspace(tripID: tripID)
        guard let earlier = try database.tripAnalysis(id: analysisID),
              let now = try movement(movementID, of: earlier, in: current), let analysis = current.analysis else { return nil }
        guard analysis.id != analysisID else { return now }
        let reviews = try tripReviewSnapshot()
        if let last = reviews.review(for: movementID, analysisID: analysisID) {
            let there = reviews.review(for: now, analysisID: analysis.id)
            if there.map({ $0.createdAt < last.createdAt }) ?? true {
                let carried = TripReviewRevision(id: UUID(), analysisID: analysis.id, candidateID: now, decision: last.decision,
                    title: last.title, mode: last.mode, reason: last.reason, createdAt: last.createdAt, supersedesID: there?.id)
                try database.insert(carried, id: carried.id, kind: "tripReview")
            }
        }
        return now
    }

    /// The move of `analysisID` in the analysis the trip uses now, as `carryTripMoveReview` finds it, without
    /// writing anything: what the itinerary keeps selected, and where a choice made on the earlier move is
    /// saved once the trip has been worked out again. Nil while the trip's analysis is stale, or when the move
    /// did not survive the change.
    public func currentTripMovement(tripID: UUID, analysisID: UUID, movementID: UUID) throws -> UUID? {
        guard let earlier = try database.tripAnalysis(id: analysisID) else { return nil }
        return try movement(movementID, of: earlier, in: tripWorkspace(tripID: tripID))
    }

    private func movement(_ movementID: UUID, of earlier: TripAnalysis, in current: TripWorkspace) throws -> UUID? {
        guard let analysis = current.analysis, !current.isAnalysisStale else { return nil }
        if analysis.id == earlier.id { return analysis.movements.contains { $0.id == movementID } ? movementID : nil }
        guard let historical = try? tripWorkspace(tripID: current.revision.trip.id, analysisID: earlier.id) else { return nil }
        let old = RecallMovementMatch.spans(earlier, observations: historical.observations)
        let new = RecallMovementMatch.spans(analysis, observations: current.observations)
        let pairs = RecallMovementMatch.pairs(old: old, new: new)
        return pairs[movementID] ?? RecallMovementMatch.joined(old: old, new: new, paired: pairs)[movementID]
    }
}

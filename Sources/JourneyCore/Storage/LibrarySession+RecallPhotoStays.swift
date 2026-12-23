import Foundation

extension LibrarySession {
    /// An owner's block with a photo farther than this from its middle is a stretch of the journey, not
    /// one place, whatever its shape: its photos are never drawn at one centre.
    static let ownerStayMeters = 1_000.0

    /// The trip's photo stays (`RecallPhotoStays`), by observation: photos taken at one place, which
    /// the map shows as one and the routes leave from and reach at one centre. The owner's photo blocks
    /// are taken as they are, unless the owner chose to see a block's photos spread out on the map.
    /// A photo recorded off a stay that clearly shows the stay's place (`PhotoSamePlace`, by the kept
    /// visual features and the local model's kept answers) is its noise too, only while 사진 장면 읽기
    /// is on (`usesPhotoContent`): off, the stays are those of position alone. `borderline` collects the
    /// pairs the features left open.
    /// `readings`: the model's same-place answers to use (all those kept, when nil).
    func recallPhotoStays(workspace: TripWorkspace, readings: [String: PhotoSamePlace.Reading]? = nil,
        borderline: ((UUID, UUID, Double?) -> Void)? = nil) throws -> [RecallPhotoStays.Stay] {
        // The map is rebuilt every few seconds while roads are matched, and nothing the stays are made of
        // changes then (a road proposal is no part of it): the default reading is kept while the library,
        // the setting and the kept features stay as they were.
        guard readings == nil, borderline == nil, !workspace.isHistorical else { return try readRecallPhotoStays(workspace: workspace, readings: readings, borderline: borderline) }
        var keyTrace = SnapshotStepTrace("stays key")
        let uses = usesPhotoContent()
        keyTrace.step("setting")
        let workspaceKey = RoutingMemo.WorkspaceIdentity(workspace)
        keyTrace.step("workspace key")
        let key = RoutingMemo.StaysKey(workspace: workspaceKey, usesContent: uses,
            features: uses ? SharedPhotoFeatureStore.key(of: SharedPhotoFeatureStore.cacheURL(library: url)) : nil)
        keyTrace.step("feature key")
        return try remembered(\.stays, key: key, same: ==) { try readRecallPhotoStays(workspace: workspace, readings: nil, borderline: nil) }
    }

    private func readRecallPhotoStays(workspace: TripWorkspace, readings: [String: PhotoSamePlace.Reading]?,
        borderline: ((UUID, UUID, Double?) -> Void)?) throws -> [RecallPhotoStays.Stay] {
        var trace = SnapshotStepTrace("stays")
        let state = try journalsOfTrip(workspace.revision.trip.id)
        trace.step("journals")
        let cells = state.days.filter { $0.tripID == workspace.revision.trip.id }.flatMap { state.revision(for: $0.id)?.cells ?? [] }
        let photoIDs = Set(workspace.observations.compactMap(\.recallPhotoID))
        let judge = usesPhotoContent()
            ? samePlaceStayJudge(photoIDs: photoIDs, readings: try readings ?? samePlaceReadings(), borderline: borderline) : nil
        trace.step("same-place judge")
        // Inside or outside, as the local model read each photo: going into a building after a pause is a visit of its own.
        let settings = usesPhotoContent() ? try photoScenes(ids: photoIDs).compactMapValues(RecallPhotoStays.Setting.init(scene:)) : [:]
        trace.step("scenes")
        let trusted = try trustedRecordedPhotoIDs(tripID: workspace.revision.trip.id)
        trace.step("trusted photos")
        let stays = Self.recallPhotoStays(observations: workspace.observations, cells: cells,
            trustedPhotoIDs: trusted, settings: settings, looksLikeStay: judge)
        trace.step("stays \(stays.count)")
        return stays
    }

    /// The stays of `observations`, with the owner's photo blocks among `cells`. A photo whose place the
    /// owner set (a pin, a reviewed place, or a recorded position trusted as it is, `trustedPhotoIDs`)
    /// stands where the owner put it: it is never in a stay, so no route skips it or starts off it.
    /// `looksLikeStay` judges by photo ids (`RecallPhotoStays.stays`).
    /// `settings`: inside or outside by photo id, as the local model read the photos.
    static func recallPhotoStays(observations: [TrackObservation], cells: [JournalCell], trustedPhotoIDs: Set<UUID>,
        settings: [UUID: RecallPhotoStays.Setting] = [:], looksLikeStay: ((UUID, [UUID]) -> Bool)? = nil) -> [RecallPhotoStays.Stay] {
        let located = observations.filter { $0.origin != .timelineDerived && $0.recallPhotoID != nil && !$0.coordinate.isNullIsland }
        let ownerPlaced = trustedPhotoIDs.union(located.compactMap {
            $0.origin == .humanPhotoPlace || $0.origin == .reviewedPhotoLocation ? $0.recallPhotoID : nil
        })
        var byPhoto: [UUID: [UUID]] = [:]
        for observation in located { if let photo = observation.recallPhotoID { byPhoto[photo, default: []].append(observation.id) } }
        let byID = Dictionary(located.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var runs: [(cellID: UUID, photoIDs: [UUID])] = [], spread = Set<UUID>(), chosen: [UUID: GeoCoordinate] = [:]
        for cell in cells where JournalPhotoRuns.isRun(cell) {
            let ids = cell.photoIDs.filter { !ownerPlaced.contains($0) }.flatMap { byPhoto[$0] ?? [] }
            switch cell.mapPlacement {
            case .spread?: spread.formUnion(ids); continue
            // Where the owner said the block was taken, any spread: a photo of the block with a position.
            // A photo without one, or one since gone to another block, leaves the choice to the app.
            case .at(let photo)? where cell.photoIDs.contains(photo) && byPhoto[photo] != nil:
                if let place = byPhoto[photo]?.first.flatMap({ byID[$0]?.coordinate }), !ids.isEmpty { chosen[cell.id] = place; runs.append((cell.id, ids)) }
                continue
            default:
                // A block whose photos keep to one place (`RecallPhotoBundleShape`) is a stay; a block
                // walked along an open place is a stretch of the journey, each photo where it was taken.
                let points = ids.compactMap { byID[$0] }.map {
                    RecallPhotoBundleShape.Point(id: $0.id, time: $0.timestamp, coordinate: $0.coordinate, accuracyMeters: $0.accuracyMeters)
                }
                guard let centre = RecallPhotoBundleShape.centre(points),
                      points.allSatisfy({ GeoMath.distance(centre.coordinate, $0.coordinate) <= Self.ownerStayMeters }),
                      RecallPhotoBundleShape.shape(points) == .collapsed else { continue }
                runs.append((cell.id, ids))
            }
        }
        let samples = located.filter { !spread.contains($0.id) && $0.recallPhotoID.map { !ownerPlaced.contains($0) } == true }.map {
            // Only a recorded or owner-set position with a usable error is firm; a guessed or rough one only joins.
            RecallPhotoStays.Sample(id: $0.id, time: $0.timestamp, coordinate: $0.coordinate, accuracyMeters: $0.accuracyMeters, reader: $0.segmentID,
                firm: $0.origin != .automaticPhotoPlace && !$0.isStandingRough && ($0.accuracyMeters ?? 0) <= PhotoFixFusion.coarseAccuracyMeters,
                setting: $0.recallPhotoID.flatMap { settings[$0] })
        }
        let photoOf = Dictionary(located.compactMap { o in o.recallPhotoID.map { (o.id, $0) } }, uniquingKeysWith: { first, _ in first })
        let judge = looksLikeStay.map { judge in { (sample: UUID, stay: [UUID]) -> Bool in
            guard let photo = photoOf[sample] else { return false }
            return judge(photo, stay.compactMap { photoOf[$0] })
        } }
        return RecallPhotoStays.stays(samples, ownerRuns: runs, looksLikeStay: judge).map { stay in
            guard let cell = stay.ownerCellID, let place = chosen[cell] else { return stay }
            return RecallPhotoStays.Stay(photoIDs: stay.photoIDs, centre: place, centrePhotoID: stay.centrePhotoID, start: stay.start, end: stay.end,
                snapped: stay.snapped, ownerCellID: cell, placedByOwner: true)
        }
    }
}

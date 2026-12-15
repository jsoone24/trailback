import Foundation

/// One photo the app moved on its own in an analysis: where it said it was, and where the readings
/// around it place it, by which rule.
public struct AutomaticPhotoCorrection: Equatable, Sendable {
    public let photoID: UUID
    public let time: Date
    public let recorded: GeoCoordinate
    public let correction: PhotoFixFusion.Correction
}

/// An automatic location revision: the app moved a photo whose recorded position the other
/// readings contradict, and routes on the new position as an inferred one. It is kept apart from
/// the owner's decisions (`PhotoPlacementChoice`, pins, reviewed estimates), which always win: a
/// photo the owner trusts is never moved, and the next analysis withdraws the revision. Nothing
/// is written to the original file. Each change is a new record, so the history stays.
public struct AutomaticPhotoPlacementRevision: Codable, Identifiable, Equatable, Sendable {
    /// v2: a reading that goes far aside and back within minutes is set aside too, and says so.
    public static let method = "photo-fix-fusion-v2"
    public let id: UUID
    public let tripID: UUID
    public let photoID: UUID
    /// The position the photo itself records. The original file is never changed.
    public let recorded: GeoCoordinate
    /// Where the app placed it; nil when a later analysis no longer moves it.
    public let placed: GeoCoordinate?
    public let rule: PhotoFixFusion.Correction.Rule?
    public let radiusMeters: Double?
    /// The photos whose readings place it, earlier one first.
    public let witnessPhotoIDs: [UUID]
    /// A `singleJump` found as a short excursion aside (`PhotoFixFusion.Correction.briefExcursion`).
    /// Nil on revisions saved before it was recorded.
    public var briefExcursion: Bool? = nil
    public let method: String
    public let createdAt: Date
    public let supersedesID: UUID?

    public var isActive: Bool { placed != nil }

    /// Why the photo was moved, as the owner reads it.
    public var explanation: String {
        guard isActive, let rule else { return String(localized: "앱이 옮겼던 위치를 거두었습니다. 사진에 기록된 위치를 씁니다.") }
        let basis = witnessPhotoIDs.isEmpty ? "" : " " + String(localized: "앞뒤 사진 \(String(describing: witnessPhotoIDs.count))장의 위치로 옮겼습니다.")
        switch rule {
        case .repeatedReading: return String(localized: "카메라가 같은 옛 위치를 되풀이해 기록했고, 다른 카메라가 그동안 이동한 것으로 보였습니다.") + basis
        case .roughGuess: return String(localized: "기기가 이 위치를 1km보다 큰 오차의 추정으로 기록했습니다.") + basis
        case .singleJump where briefExcursion == true:
            return String(localized: "같은 기기의 바로 앞뒤 기록은 서로 가까운데, 이 기록만 몇 분 사이에 멀리 벗어났다가 돌아옵니다. 차로 다녀올 수는 있는 거리지만 앞뒤 기록과 맞지 않는 한 번의 위치로 보았습니다.") + basis
        case .singleJump: return String(localized: "같은 기기의 바로 앞이나 뒤 기록과 이어 보면 그 사이 시간에 갈 수 없는 위치였습니다.") + basis
        case .unreachableInFlight: return String(localized: "비행 중 항공기로도 닿을 수 없는 위치였습니다. 그 시각의 비행 경로 위로 옮겼습니다.")
        }
    }

    func same(as correction: AutomaticPhotoCorrection) -> Bool {
        placed == correction.correction.coordinate && recorded == correction.recorded && rule == correction.correction.rule
            && radiusMeters == correction.correction.radiusMeters && witnessPhotoIDs == correction.correction.witnessIDs
            && briefExcursion == correction.correction.briefExcursion && method == Self.method
    }
}

extension LibrarySession {
    static let automaticPlacementKind = "automaticPhotoPlacement"

    /// Every automatic location revision of a trip, oldest first.
    public func automaticPhotoPlacementHistory(tripID: UUID) throws -> [AutomaticPhotoPlacementRevision] {
        try database.entities(Self.automaticPlacementKind, as: AutomaticPhotoPlacementRevision.self).filter { $0.tripID == tripID }
    }

    /// The photos the app currently places on its own, by photo, with the rule and evidence.
    public func automaticPhotoPlacements(tripID: UUID) throws -> [UUID: AutomaticPhotoPlacementRevision] {
        latestAutomaticPlacements(try automaticPhotoPlacementHistory(tripID: tripID)).filter { $0.value.isActive }
    }

    private func latestAutomaticPlacements(_ history: [AutomaticPhotoPlacementRevision]) -> [UUID: AutomaticPhotoPlacementRevision] {
        var latest: [UUID: AutomaticPhotoPlacementRevision] = [:]
        for revision in history { latest[revision.photoID] = revision }   // stored in insertion order
        return latest
    }

    /// Called within the analysis transaction with the corrections the linked bundle routes on.
    /// A new or changed correction gets a new revision; one no longer made is withdrawn by a revision
    /// without a position. An unchanged one writes nothing.
    func recordAutomaticPhotoPlacements(tripID: UUID, corrections: [AutomaticPhotoCorrection]) throws {
        let latest = latestAutomaticPlacements(try automaticPhotoPlacementHistory(tripID: tripID))
        let current = Dictionary(corrections.map { ($0.photoID, $0) }, uniquingKeysWith: { first, _ in first })
        let now = Date()
        for correction in corrections.sorted(by: { $0.time < $1.time }) {
            let previous = latest[correction.photoID]
            if let previous, previous.same(as: correction) { continue }
            let revision = AutomaticPhotoPlacementRevision(id: UUID(), tripID: tripID, photoID: correction.photoID,
                recorded: correction.recorded, placed: correction.correction.coordinate, rule: correction.correction.rule,
                radiusMeters: correction.correction.radiusMeters, witnessPhotoIDs: correction.correction.witnessIDs,
                briefExcursion: correction.correction.briefExcursion, method: AutomaticPhotoPlacementRevision.method, createdAt: now,
                supersedesID: previous?.id)
            try database.insert(revision, id: revision.id, kind: Self.automaticPlacementKind)
        }
        for (photoID, previous) in latest where previous.isActive && current[photoID] == nil {
            let withdrawn = AutomaticPhotoPlacementRevision(id: UUID(), tripID: tripID, photoID: photoID, recorded: previous.recorded,
                placed: nil, rule: nil, radiusMeters: nil, witnessPhotoIDs: [], method: AutomaticPhotoPlacementRevision.method,
                createdAt: now, supersedesID: previous.id)
            try database.insert(withdrawn, id: withdrawn.id, kind: Self.automaticPlacementKind)
        }
    }

    /// Photos of a workspace left off the route because their recorded position was set aside (a
    /// guess of more than a kilometre) and no other reading can place them, each with the nearest
    /// trusted reading before and after it as a place and time suggestion. They stay in the trip.
    /// Photos the owner trusts or hid are left out. Reads only the workspace's located photos by id;
    /// an app that already holds the photos can call `PhotoFixFusion.unplacedPhotos` directly.
    public func unplacedPhotos(in workspace: TripWorkspace) throws -> [PhotoFixFusion.UnplacedPhoto] {
        let choices = try photoPlacementChoices(tripID: workspace.revision.trip.id)
        let decided = Set(choices.filter { $0.value == .recorded || $0.value == .hidden }.keys)
        var metadata: [UUID: PhotoMetadata] = [:]
        for moment in workspace.photos where moment.locationBasis == .embedded && moment.time != nil {
            metadata[moment.id] = try database.photo(id: moment.id)?.metadata
        }
        return PhotoFixFusion.unplacedPhotos(workspace.photos, trusted: decided) { metadata[$0] }
    }
}

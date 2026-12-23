import AppKit
import Foundation
import JourneyCore

/// The app places every photo it can: a recorded position that disagrees with the photos around it
/// is moved to the estimate, and a photo from somewhere unreachable is left off the route. Each such
/// photo says so in the itinerary, and the owner can keep the recorded position, keep the estimate,
/// choose a new place, or take the photo out of the trip.
extension ArchiveStore {
    /// Where the itinerary and the map stand a photo: the app's estimate when it moved the recorded
    /// position, otherwise the photo's own.
    func shownCoordinate(of moment: TripPhotoMoment) -> GeoCoordinate? {
        // The core's rule (`TimeChangeFollowUps.shownCoordinate`).
        TimeChangeFollowUps.shownCoordinate(of: moment, estimates: photoEstimates)
    }

    func reloadPhotoPlacements() {
        reloadSignPlaceSuggestions()
        guard let session, let workspace = tripWorkspace else {
            photoEstimates = [:]; flightPathPhotoIDs = []; impossiblePhotoIDs = []; photoPlacementChoices = [:]; scopeTray(to: nil)
            flightCabinPhotoIDs = []; flightGroundPhotoIDs = []; photoSceneSettings = [:]; signPlacedPhotos = [:]; flightScreenLandings = []; flightTickets = []; ticketFlights = []; return
        }
        let tripID = workspace.revision.trip.id
        // Another trip's 임시 보관함 never shows over this one's.
        scopeTray(to: tripID)
        let trayGeneration = trayGeneration
        // The library's photos are indexed behind the screen with the rest: thousands of them would hold the window.
        let library = photos
        let moments = workspace.photos
        // A photo is put in the air only on a hop the map draws as a flight: what the owner said about flying counts.
        var modes = PhotoFixFusion.FlightModes(workspace: workspace, reviews: snapshot?.trips.reviews ?? [])
        placementRun?.cancel()
        placementRun = Task { [weak self] in
            let choices = (try? await session.photoPlacementChoices(tripID: tripID)) ?? [:]
            // Photos seen in a cabin in flight, and landings in-flight screens give, put the flight where they were.
            if let flights = try? await session.flightEvidence(tripID: tripID) { modes.cabin = flights.cabin; modes.seen = flights.seen; modes.scenes = flights.scenes; modes.landings = flights.landings; modes.tickets = flights.tickets }
            // Photos whose text names their place stand there, and their neighbours are placed from them.
            modes.namedPlaces = (try? await session.signPlacements(tripID: tripID)) ?? [:]
            let flightModes = modes
            // The 임시 보관함 first: it is read at once, while the estimates below take their time.
            // A change made on screen since the read started, or still being written, wins over it.
            let tray = (try? await session.trayPhotoIDs(tripID: tripID)) ?? []
            if let self, self.tripWorkspace?.revision.trip.id == tripID, self.trayTripID == tripID, self.trayWrites[tripID] == nil,
               self.trayGeneration == trayGeneration { self.trayPhotoIDs = tray }
            // Photos of the 임시 보관함 are no evidence: nothing is estimated from them, as on the maps.
            let held: Set<UUID> = if let self, self.trayTripID == tripID { Set(self.trayPhotoIDs) } else { Set(tray) }
            let trusted = Set(choices.filter { $0.value == .recorded }.keys)
            // Received photos placed by the traveller's own photos of the same scene (ArchiveStore+SharedPhotos).
            let shared = (try? await session.sharedPhotoPlacements(tripID: tripID)) ?? [:]
            // A newer reload took over while this one read: its placements are the ones shown.
            guard !Task.isCancelled else { return }
            // Worked out in the core, as every screen places photos alike (TripPhotoPlacements).
            let placements = await Task.detached(priority: .utility) { () async -> TripPhotoPlacements in
                let records = Dictionary(library.map { ($0.id, $0.metadata) }, uniquingKeysWith: { first, _ in first })
                return await TripPhotoPlacements.compute(moments: moments, records: records, trusted: trusted, held: held,
                                                         shared: shared, modes: flightModes)
            }.value
            let (estimates, flown, impossible, flights) = (placements.estimates, placements.flown, placements.impossible, placements.ticketFlights)
            guard let self, !Task.isCancelled, self.tripWorkspace?.revision.trip.id == tripID else { return }
            // The map's pins and clusters are kept by counts of these: a change of what they hold draws it again.
            let placementsChanged = self.photoPlacementChoices != choices || self.photoEstimates != estimates || self.impossiblePhotoIDs != impossible
            self.photoPlacementChoices = choices; self.photoEstimates = estimates; self.flightPathPhotoIDs = flown
            if self.flightCabinPhotoIDs != flightModes.cabin { self.flightCabinPhotoIDs = flightModes.cabin }
            if self.flightScreenLandings != flightModes.landings { self.flightScreenLandings = flightModes.landings }
            if self.flightGroundPhotoIDs != flightModes.seen { self.flightGroundPhotoIDs = flightModes.seen }
            if self.photoSceneSettings != flightModes.scenes { self.photoSceneSettings = flightModes.scenes }
            if self.signPlacedPhotos != flightModes.namedPlaces { self.signPlacedPhotos = flightModes.namedPlaces }
            // A ticket whose flight the photos tell lands when they say.
            let tickets = placements.landed(flightModes.tickets)
            if self.flightTickets != tickets { self.flightTickets = tickets }
            if self.ticketFlights != flights { self.ticketFlights = flights }
            self.impossiblePhotoIDs = impossible
            if placementsChanged { self.redrawRecallMap() }
            self.placementsReadTripID = tripID
            self.settleOwnerBlockPlaces()
            // Where the photos stand tells the zone of their local time: the days are worked out again when it changed.
            if let workspace = self.tripWorkspace, workspace.revision.trip.id == tripID {
                Task { await self.prepareRecallChronology(workspace) }
            }
        }
    }

    /// `nil` returns to the app's estimate. The decision reaches the route: the day the photo was
    /// taken is recalculated with it, the same way taking a photo out of the trip is.
    /// ⌘Z puts the previous decision back. Without an undo manager from the view, the key window's
    /// is used, which is the one Edit ▸ Undo reaches.
    func choosePhotoPlacement(_ photoID: UUID, _ choice: PhotoPlacementChoice.Choice?, undoManager: UndoManager? = nil) {
        guard let session, let tripID = tripWorkspace?.revision.trip.id else { return }
        // Keeping the estimated place of a received photo confirms that estimate: the place on its pin
        // (not an interpolation between its neighbours) becomes the owner's, with its time.
        if choice == .confirmed {
            Task { [weak self] in
                let shared = (try? await session.sharedPhotoPlacements(tripID: tripID)) ?? [:]
                guard let self, self.tripWorkspace?.revision.trip.id == tripID else { return }
                if shared[photoID] != nil { self.decideReceivedPhoto(photoID, .confirm, undoManager: undoManager) }
                else { self.storePhotoPlacement(photoID, choice, tripID: tripID, session: session, undoManager: undoManager) }
            }
            return
        }
        storePhotoPlacement(photoID, choice, tripID: tripID, session: session, undoManager: undoManager)
    }

    private func storePhotoPlacement(_ photoID: UUID, _ choice: PhotoPlacementChoice.Choice?, tripID: UUID, session: LibrarySession,
        undoManager: UndoManager?) {
        let previous = photoPlacementChoices[photoID]
        if previous != choice, let undo = undoManager ?? NSApp.keyWindow?.undoManager {
            // Registered now, so that while an undo runs this registration becomes its redo.
            undo.registerUndo(withTarget: self) { store in
                guard store.tripWorkspace?.revision.trip.id == tripID else { return }
                store.choosePhotoPlacement(photoID, previous, undoManager: undo)
            }
            undo.setActionName(String(localized: "사진 위치 선택"))
        }
        Task { [weak self] in
            do {
                try await session.choosePhotoPlacement(tripID: tripID, photoID: photoID, choice: choice)
                guard let self else { return }
                self.status = switch choice {
                case .recorded: String(localized: "사진에 기록된 위치를 그대로 씁니다.")
                case .confirmed: String(localized: "추정한 위치로 확정했습니다. 원본 사진은 그대로입니다.")
                default: String(localized: "앱이 추정한 위치를 씁니다.")
                }
                self.reloadPhotoPlacements()
                self.redrawRecallMap()   // redraw the map with the decision
                self.recalculateRoutes(of: [photoID])
            } catch { self?.reportOnStatusLine("사진 위치 선택을 저장하지 못했습니다", error) }
        }
    }

    /// Shows where the photo said it was and where the app placed it, together on the map.
    func comparePhotoOnMap(_ id: UUID) { mapComparePhoto = id; showPhotoOnMap(id) }
}

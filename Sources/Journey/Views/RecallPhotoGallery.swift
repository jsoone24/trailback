import SwiftUI
import JourneyCore

struct RecallPhotoGallery: View {
    let photos: [TripPhotoMoment]
    let store: ArchiveStore
    let zone: String
    let isHistorical: Bool
    var episode: RecallPhotoEpisode? = nil
    var preferredPhotoID: UUID? = nil
    var timeZoneTransitions: [TripTimeZoneTransition] = []
    var showsPlaceHeading = false
    /// The group was taken during a move, in its block: it names no area around it.
    var inMove = false
    var focusRequest: UUID? = nil
    var didFocus: () -> Void = {}
    /// Shows the group's stretch of the day on the map, on a double click on its heading.
    var showSpan: (() -> Void)? = nil
    /// What dragging a photo carries (it and the other ⌘-picked photos), where photos can be dragged.
    var dragPayload: ((UUID) -> String)? = nil
    /// The itinerary's own groups: photos ⌘-picked there carry a check, and what moves or removes a
    /// picked photo acts on every picked one. Read here, so picking redraws the groups and not the day.
    var showsPicked = false
    private var picked: Set<UUID> { showsPicked ? store.itinerary.picked : [] }
    /// What carries the check: the picked photos, or while a new block's photos are chosen, those.
    private var marked: Set<UUID> { showsPicked ? store.itinerary.shownPicked : [] }
    /// A group moved here from another day keeps its own times, which this day cannot show.
    var showsTimeRange = true
    /// The group's own line (place, span, count): left out where the block around it says the same.
    var showsTitle = true
    /// The 묶음 items of 사진 옵션, where the photos are a run of the day's photo blocks.
    var runOptions: RecallRunOptions? = nil
    /// While photos are moved (일정에서 옮기기): the gap in front of each photo of the group, where they
    /// can land, and what lands them.
    var gapBefore: ((UUID) -> ItineraryGap?)? = nil
    var land: ((ItineraryGap, [UUID]) -> Void)? = nil
    /// 일정에서 옮기기, where the itinerary can move photos.
    var startMove: (([UUID]) -> Void)? = nil
    /// The photos being moved, which wobble and stand translucent wherever they show.
    private var moving: Set<UUID> { isHistorical ? [] : Set(store.itinerary.moving.photoIDs) }
    @AppStorage(RecallItineraryPhotoLayout.defaultsKey) private var layout = RecallItineraryPhotoLayout.preview
    let select: (TripPhotoMoment) -> Void
    @FocusState private var mainPhotoFocused: Bool
    @Environment(\.undoManager) private var undoManager
    @State private var selectedID: UUID?
    /// The thumbnail just clicked, which the strip does not scroll to.
    @State private var clickedID: UUID?
    /// The strip's own scroll position.
    @State private var stripPosition: UUID?
    /// The strip is within a screen of what the itinerary shows, so it is built.
    @State private var stripNear = false
    @State private var expanded = false
    @State private var gridColumns = 1
    /// The photo whose time is being typed over (시간 바꾸기).
    @State private var timeEditing: UUID?
    @FocusState private var gridFocus: UUID?
    private var selected: TripPhotoMoment? { photos.first { $0.id == selectedID } ?? photos.first {$0.id==preferredPhotoID} ?? photos.first }
    private var record: PhotoRecord? { store.photo(selected?.id) }
    private var index: Int { photos.firstIndex { $0.id == selected?.id } ?? 0 }
    /// The group's one line: its place and the time it spans, such as "해돋이 언덕 · 09:12–10:40". Without
    /// a name the time alone; a group outside the itinerary (a saved photo group) says how many photos.
    private var episodeTitle: String {
        guard let episode else { return AppLanguage.photos(photos.count, prefixed: true) }
        let name = RecallItineraryLook.galleryName(episode.kind, inMove: inMove, placeHeadingAbove: showsPlaceHeading,
                                                   groupTitle: episode.context?.groupTitle, placeName: episode.placeName) {
            store.areaNames.name(at: areaCoordinate)
        }
        let parts = [name, titleSpan].compactMap { $0 }
        return parts.isEmpty ? AppLanguage.photos(photos.count, prefixed: true) : parts.joined(separator: " · ")
    }
    /// The time span the group's line shows, if it shows one.
    private var titleSpan: String? {
        guard episode != nil, showsTimeRange else { return nil }
        // Away from home, the home zone's times beside the local ones: "17:02–19:47 (도쿄 18:02–20:47)".
        return RecallGroupSpan.times(photos.first?.time, photos.last?.time, zoneID: zone, home: store.tripWorkspace?.revision.trip.timeZoneID)
    }
    /// The group's first time as its line shows it, which the photo's own line does not repeat.
    private var titleStart: String? {
        guard titleSpan != nil, let first = photos.first?.time else { return nil }
        return RecallText.time(first, zoneID: zone)
    }
    /// Under it: how many photos, and how long from the first to the last.
    private var episodeDetail: String? {
        guard episode != nil, episodeTitle != AppLanguage.photos(photos.count, prefixed: true) else { return nil }
        let length = showsTimeRange ? RecallGroupSpan.length(photos.first?.time, photos.last?.time) : nil
        return [AppLanguage.photos(photos.count, prefixed: true), length].compactMap { $0 }.joined(separator: " · ")
    }
    private var areaCoordinate: GeoCoordinate? {
        // Nearby photos, and those of a move's context, are named by the area they were taken in (a hop beside
        // them names it too, also beside a water route's photos).
        let byArea = switch episode?.kind {
        case .nearbyPhotos: true
        case .context: episode?.context?.placeTitle == nil
        default: false
        }
        return byArea ? photos.lazy.compactMap(store.shownCoordinate).first : nil
    }
    /// Photos of this group taken somewhere the traveller could not have gone and come back from: left
    /// off the route, and offered here one by one, each with where and when it may belong instead.
    @ViewBuilder private var offRouteBlock: some View {
        let hidden = store.hiddenOffRoutePhotoIDs
        let away = photos.filter { store.impossiblePhotoIDs.contains($0.id) && !hidden.contains($0.id) }
        if !away.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("지도 동선에서 뺀 사진 \(away.count)장", systemImage: "questionmark.diamond").font(ArchiveFont.callout)
                Text("앞뒤 사진과 너무 멀어 이 시각에 다녀올 수 없는 곳에서 찍혔습니다. 다른 사람이 보낸 사진일 수 있습니다. 사진마다 정해 주세요.")
                    .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText).fixedSize(horizontal: false, vertical: true)
                ForEach(away) { moment in
                    if let photo = store.photo(moment.id) {
                        RecallPhotoPlacementRow(moment: moment, photo: photo, reason: .unreachable, store: store, zone: zone,
                            selected: selected?.id == moment.id) { selectedID = $0.id; select($0) }
                    }
                }
            }.padding(8).background(.orange.opacity(0.08), in: .rect(cornerRadius: 6))
        }
    }
    /// A word about the shown time only when it is not simply the photo's own: the owner changed it, the
    /// app estimated it, or no time zone is known. A time zone the app read for the photo from its GPS
    /// time, place, route or camera says nothing; one it fell back to (the trip's) is no reading.
    private func clockNote(_ moment: TripPhotoMoment, _ record: PhotoRecord) -> String? {
        guard moment.time != nil else { return nil }
        if store.isPlacedInOtherDay(moment.id) { return String(localized: "직접 옮긴 날 · 촬영 시각 불확실") }
        let display = store.photoCaptureDisplayIndex.value(for: moment.id)
        switch display?.basis {
        case .inferred: return String(localized: "추정 시각")
        case .humanReported: return String(localized: "직접 고친 시각")
        case .clockCorrected:
            guard display?.correctedByApp == true else { return String(localized: "직접 고친 시각") }
            return display?.zoneGuessed == true ? String(localized: "촬영 시간대 미확인") : nil
        case .embedded, nil: return record.metadata.timezoneOffset == nil ? String(localized: "촬영 시간대 미확인") : nil
        case .unknown: return nil
        }
    }
    /// The app moved this photo: say so, and let the owner decide.
    @ViewBuilder private func placementNotice(_ record: PhotoRecord) -> some View {
        let id = record.id
        let choice = store.photoPlacementChoices[id]
        if store.impossiblePhotoIDs.contains(id) {
            // Off-route photos are decided in the group's own block, one row each.
        } else {
            // A place the text in the photo names, within reach of the photos around it: inferred. A photo
            // without a position stands there as an estimate (`signPlacements`) until the owner turns it down.
            if choice != .hidden, let sign = store.signPlaceSuggestions[id] { signSuggestion(sign) }
            estimateNotice(record, choice: choice)
        }
    }
    /// `‘Ribeira Nova’에서 찍었나요? [이 장소 쓰기] [×]`, and for a lodging's sign [모두 추가 (n)] for the
    /// photos taken around it.
    private func signSuggestion(_ sign: SignPlaceSuggestion) -> some View {
        let block = sign.reading.lodging && sign.block.count > 1
        return RecallSuggestionRow(title: String(localized: "‘\(String(describing: sign.match.name))’에서 찍었나요?"), detail: sign.label, systemImage: "text.viewfinder",
            acceptTitle: String(localized: "이 장소 쓰기"), acceptHelp: String(localized: "이 사진의 위치로 ‘\(String(describing: sign.match.name))’ 저장 · 원본 사진은 바꾸지 않습니다 · ⌘Z로 되돌립니다"),
            accept: { store.acceptSignPlace(sign, undoManager: undoManager) },
            dismiss: { store.dismissSignPlace(sign, undoManager: undoManager) },
            acceptAll: block ? (sign.block.count, { store.acceptSignPlace(sign, wholeBlock: true, undoManager: undoManager) }) : nil,
            acceptAllHelp: String(localized: "이어 찍은 사진 \(String(describing: sign.block.count))장 모두에 이 장소를 씁니다 · ⌘Z로 한 번에 되돌립니다"))
        .help(sign.reason + (store.signPlacedPhotos[sign.photoID] != nil
            ? "\n" + String(localized: "앞뒤 사진에서 갈 수 있는 거리 안의 장소라 지도에 추정 위치로 놓았습니다. ×를 누르면 거둡니다.")
            : "\n" + String(localized: "앞뒤 사진에서 갈 수 있는 거리 안의 장소입니다. 쓰기 전에는 지도에 놓지 않습니다.")) + " " + String(localized: "사진 속 글자는 이 Mac에서만 읽었습니다."))
    }
    /// The app moved this photo: say so, and let the owner decide.
    @ViewBuilder private func estimateNotice(_ record: PhotoRecord, choice: PhotoPlacementChoice.Choice?) -> some View {
        let id = record.id
        if store.photoEstimates[id] != nil, choice != .recorded, choice != .confirmed {
            HStack(spacing: 6) {
                Label(movedText(record), systemImage: store.flightPathPhotoIDs.contains(id) ? "airplane" : "location.viewfinder")
                    .font(ArchiveFont.caption)
                    .help(store.flightPathPhotoIDs.contains(id) && record.metadata.latitude == nil
                        ? String(localized: "이 사진에는 위치 기록이 없어, 촬영 시각에 비행기가 날고 있었을 자리를 비행 경로 위에 추정했습니다.")
                        : store.flightPathPhotoIDs.contains(id)
                        ? String(localized: "비행 중 사진에 기록된 위치가 앞뒤 사진과 맞지 않아, 촬영 시각에 비행기가 날고 있었을 자리를 비행 경로 위에 추정했습니다.")
                        : store.signPlacedPhotos[id] != nil
                        ? String(localized: "이 사진에는 위치 기록이 없어, 사진 속 글자가 가리키는 장소에 놓았습니다.")
                        : ticketAirport(id) != nil
                        ? String(localized: "이 사진에는 위치 기록이 없어, 탑승권의 비행 시각과 사진 장면(공항, 기내)으로 비행 전후에 있던 공항에 놓았습니다. 사진 속 글자는 이 Mac에서만 읽었습니다.")
                        : record.metadata.latitude == nil
                        ? String(localized: "이 사진에는 위치 기록이 없어 앞뒤 사진의 시각과 위치로 지도에 놓았습니다.")
                        : String(localized: "사진에 기록된 위치가 앞뒤 사진과 맞지 않아(오래된 위치 반복, 기지국 어림 위치, 순간 튐) 다른 사진들로 추정한 자리로 옮겼습니다."))
                Spacer()
                if record.metadata.latitude != nil {
                    // Where the photo said it was, beside where the app put it.
                    Button("기록된 위치 보기") { store.comparePhotoOnMap(id) }.buttonStyle(.link).font(ArchiveFont.caption)
                        .help("지도에 기록된 위치와 옮긴 위치를 함께 표시")
                }
                // The app's estimate is in force here; 앱 추정으로 되돌리기 follows a choice made from this menu.
                Menu("위치") {
                    Button("지도에서 위치 옮기기") { store.beginMapPlacing([id]) }
                    if record.metadata.latitude != nil {
                        Button("기록된 위치 쓰기") { store.choosePhotoPlacement(id, .recorded) }
                    }
                    Button("추정 위치 쓰기") { store.choosePhotoPlacement(id, .confirmed) }
                }.menuStyle(.borderlessButton).fixedSize().font(ArchiveFont.caption)
            }.foregroundStyle(ArchiveTheme.supportingText)
        } else if choice == .recorded || (choice == .confirmed && store.photoEstimates[id] != nil) {
            HStack(spacing: 6) {
                Label(choice == .recorded ? String(localized: "기록된 위치를 그대로 씁니다") : String(localized: "추정한 위치로 확정했습니다"),
                    systemImage: choice == .recorded ? "mappin.and.ellipse" : "checkmark.circle").font(ArchiveFont.caption)
                Spacer()
                if choice == .confirmed, record.metadata.latitude != nil {
                    Button("기록된 위치 보기") { store.comparePhotoOnMap(id) }.buttonStyle(.link).font(ArchiveFont.caption)
                }
                Button("앱 추정으로 되돌리기") { store.choosePhotoPlacement(id, nil) }.buttonStyle(.link).font(ArchiveFont.caption)
            }.foregroundStyle(ArchiveTheme.supportingText)
        }
    }
    /// What the app did with the photo's position, and how far it moved a recorded one.
    private func movedText(_ record: PhotoRecord) -> String {
        guard let latitude = record.metadata.latitude, let longitude = record.metadata.longitude,
              let recorded = try? GeoCoordinate(latitude: latitude, longitude: longitude), let placed = store.photoEstimates[record.id] else {
            if let airport = ticketAirport(record.id) { return String(localized: "탑승권과 사진 장면으로 \(String(describing: airport))에 놓았습니다") }
            return store.flightPathPhotoIDs.contains(record.id) ? String(localized: "비행 중 촬영 시각으로 비행 경로 위에 추정했습니다") : String(localized: "위치 기록이 없어 앞뒤 사진으로 놓았습니다")
        }
        let meters = GeoMath.distance(recorded, placed)
        let far = meters >= 1_000 ? String(format: "%.1fkm", meters / 1_000) : "\(Int(meters.rounded()))m"
        return String(localized: "기록된 위치에서 \(String(describing: far)) 옮겼습니다")
    }
    /// The airport code a boarding pass and the photo's scene put it at, before its flight left or after it came down.
    private func ticketAirport(_ id: UUID) -> String? {
        for flight in store.ticketFlights {
            switch flight.phases[id] {
            case .origin: return store.recallAirportCatalog?.airport(iata: flight.ticket.originCode)?.displayName ?? flight.ticket.originCode
            case .destination: return store.recallAirportCatalog?.airport(iata: flight.ticket.destinationCode)?.displayName ?? flight.ticket.destinationCode
            default: continue
            }
        }
        return nil
    }
    /// The day of the open trip whose route a photo is part of, so only that day's route is recalculated.
    /// That is its capture day even when the owner shows it in another day of the itinerary: the route
    /// follows capture times, and the itinerary of the day it is shown in redraws by itself.
    private func tripDay(_ moment: TripPhotoMoment) -> TripRecallDay? {
        guard let workspace = store.tripWorkspace, let time = moment.time else { return nil }
        return (try? store.recallDays(for: workspace))?.first { $0.contains(time) }
    }
    /// A photo of the group with its library record, for one view per photo in the lazy stacks.
    private struct Shown: Identifiable { let moment: TripPhotoMoment; let photo: PhotoRecord; var id: UUID { moment.id } }
    var body: some View {
        // Photos whose record is missing are left out before the lazy stacks, so each element builds one view.
        let shown = photos.compactMap { moment in store.photo(moment.id).map { Shown(moment: moment, photo: $0) } }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if showsTitle {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(episodeTitle).font(ArchiveFont.headline).monospacedDigit()
                        if let episodeDetail {
                            Text(episodeDetail).monospacedDigit()
                                .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                        }
                    }
                    .onDoubleClick(help: String(localized: "두 번 클릭해 지도에서 보기"), perform: showSpan)
                }
                Spacer()
                if layout == .preview {
                    Text("\(index + 1) / \(photos.count)").font(ArchiveFont.caption).monospacedDigit()
                    if photos.count > 1 {
                        Button { expanded.toggle() } label: {
                            ViewThatFits(in: .horizontal) {
                                Label(expanded ? String(localized: "접기") : String(localized: "전체 펼치기"), systemImage: expanded ? "rectangle.compress.vertical" : "square.grid.2x2")
                                    .fixedSize(horizontal: true, vertical: false)
                                Text(expanded ? String(localized: "접기") : String(localized: "펼치기")).fixedSize(horizontal: true, vertical: false)
                            }
                        }
                            .accessibilityLabel(expanded ? String(localized: "사진 전체 접기") : String(localized: "사진 전체 펼치기"))
                            .font(ArchiveFont.caption)
                    }
                }
            }
            if layout == .continuous {
                // Every photo of the group large, one after another down the itinerary. Each is built with
                // its frame, so a jump to a photo or a later group lands where it is; each is decoded only
                // near the screen, at the size it is drawn.
                VStack(alignment: .center, spacing: 14) {
                    ForEach(shown) { item in
                        let moment = item.moment, photo = item.photo
                        let isSelected = selected?.id == moment.id
                        if let gap = gapBefore?(moment.id), let land {
                            ItineraryGapRow(gap: gap, store: store, land: land) { _ in EmptyView() }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            photoTarget(moment, photo) {
                                RecallItineraryPhoto(photo: photo, store: store, selected: isSelected && photos.count > 1, picked: marked.contains(moment.id))
                            }
                            .movingWobble(moment.id, active: moving.contains(moment.id))
                            .trayPlaceholder(moment.id, store: store)
                            .frame(maxWidth: .infinity)
                            if isSelected { details(moment, photo) }
                        }
                        .id(moment.id)
                    }
                }
            } else if let record, let moment = selected {
                // A click selects the photo, a double click opens it large, and a right click offers the
                // photo's options. The photo keeps one height whatever its shape or while it loads, so the
                // strip below does not move between the two clicks of a double click on a thumbnail.
                photoTarget(moment, record) {
                    RecallLargePhoto(photo: record, store: store)
                        .frame(maxWidth: 640, minHeight: 300, maxHeight: 300)
                }
                .movingWobble(moment.id, active: moving.contains(moment.id))
                .trayPlaceholder(moment.id, store: store)
                .frame(maxWidth: .infinity)
                .id(RecallLargePhotoSlot(group: photos.first?.id ?? moment.id))
                .focused($mainPhotoFocused)
                .accessibilityHint(photos.count > 1 ? String(localized: "좌우 화살표로 앞뒤 사진을 선택합니다.") : String(localized: "스페이스로 크게 봅니다."))
                .onKeyPress(.space) { openPreview(record); return .handled }
                .onKeyPress(.leftArrow) { moveSelection(by: -1) }
                .onKeyPress(.rightArrow) { moveSelection(by: 1) }
                .onKeyPress(.upArrow) { expanded ? moveSelection(by: -gridColumns) : .ignored }
                .onKeyPress(.downArrow) { expanded ? moveSelection(by: gridColumns) : .ignored }
                details(moment, record)
            }
            if !isHistorical { offRouteBlock }
            if layout == .preview, photos.count > 1 {
                // While photos are moved the strip shows, with its gaps, in place of the open grid.
                if expanded && moving.isEmpty && gapBefore == nil {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110, maximum: 170), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(shown) { item in cell(item, side: 110).frame(maxWidth: .infinity).focused($gridFocus, equals: item.id) }
                    }
                    // Arrow keys walk the grid: left and right in order, up and down by one row of the
                    // columns the grid really has at this width. Focus follows, which keeps the cell in view.
                    .onGeometryChange(for: Int.self) { max(1, Int(($0.size.width + 8) / 118)) } action: { gridColumns = $0 }
                    .onKeyPress(.leftArrow) { moveSelection(by: -1) }
                    .onKeyPress(.rightArrow) { moveSelection(by: 1) }
                    .onKeyPress(.upArrow) { moveSelection(by: -gridColumns) }
                    .onKeyPress(.downArrow) { moveSelection(by: gridColumns) }
                } else {
                    Group {
                        if stripNear {
                            ScrollView(.horizontal) {
                                LazyHStack(spacing: 8) {
                                    ForEach(shown) { item in
                                        // One view per photo, so the lazy strip keeps its rows' identity by id.
                                        HStack(spacing: 8) {
                                            if let gap = gapBefore?(item.id), let land {
                                                ItineraryStripGap(gap: gap, store: store, side: 76, land: land)
                                            }
                                            cell(item, side: 76)
                                        }.id(item.id)
                                    }
                                }.scrollTargetLayout().padding(3)
                            }.scrollIndicators(.visible)
                            // Only the strip itself moves, never the itinerary around it.
                            .scrollPosition(id: $stripPosition, anchor: .center)
                            // A photo chosen by the arrow keys or on the map comes into view; a clicked one is in
                            // view already and stays under the pointer for the second click of a double click.
                            .onChange(of: selectedID) {
                                defer { clickedID = nil }
                                if let selectedID, selectedID != clickedID { stripPosition = selectedID }
                            }
                            // A photo chosen while the strip was away is in view once the strip is built.
                            .onAppear { if let selectedID { stripPosition = selectedID } }
                        } else { Color.clear }
                    }
                    // The day builds every group, and a built strip costs every frame of scrolling the day:
                    // a strip is built only within a screen of what shows, and keeps its height when not.
                    .frame(height: 82)
                    .recallNearScreen($stripNear, whileNear: true)
                    if let gapBefore { RecallStripLanding(store: store, photos: photos.map(\.id), gapBefore: gapBefore) }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        // A photo chosen elsewhere, or brought here from the map, is the one this group shows large.
        .modifier(RecallFollowsSelection(store: store, photos: photos, selectedID: $selectedID))
        .task(id: photos.map(\.id)) {
            if photos.contains(where: { $0.id == store.selectedPhotoID }) { selectedID = store.selectedPhotoID }
        }
        .task(id: focusRequest) {
            guard focusRequest != nil, record != nil, !Task.isCancelled else { return }
            mainPhotoFocused = true
            didFocus()
        }
    }
    /// A photo as the itinerary handles it, large or in the strip: a click selects it (no more), a double
    /// click opens it large, a right click offers the photo's options, and it can be dragged (with the
    /// other ⌘-picked photos) into a block or onto another day. Not a button: a drag that starts on a
    /// button never starts. 지도에서 보기 sits on the picture's corner but above all of this and not
    /// part of it, so a click or a double click on the pin does not also select, open or drag the photo.
    private func photoTarget<Content: View>(_ moment: TripPhotoMoment, _ photo: PhotoRecord, @ViewBuilder content: () -> Content) -> some View {
        content()
            .contentShape(.rect)
            .onTapGesture { mainPhotoFocused = layout == .preview; selectedID = moment.id; select(moment) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { openPreview(photo, moment) })
            .focusable(interactions: .edit)
            .accessibilityElement(children: .ignore).accessibilityLabel(photo.filename).accessibilityAddTraits(.isButton)
            .accessibilityAction { selectedID = moment.id; select(moment) }
            .accessibilityAction(named: Text("크게 보기")) { openPreview(photo, moment) }
            .accessibilityAction(named: Text(RecallPhotoMapJump.title)) { showOnMap(moment) }
            .help("\(photo.filename) · 두 번 클릭: 크게 보기")
            .contextMenu { photoOptions(moment, photo) }
            .modifier(RecallPhotoDrag(payload: dragPayload.map { make in { make(moment.id) } }))
            .overlayPreferenceValue(RecallPictureBounds.self) { picture in
                if let picture {
                    GeometryReader { proxy in
                        let frame = proxy[picture], inset = 8 + RecallPhotoMapButton.side(.large) / 2
                        mapButton(.large, moment).position(x: frame.maxX - inset, y: frame.maxY - inset)
                    }
                }
            }
    }
    /// Under the selected photo: its place and time, the photo's options and any notice about where the
    /// app put it. 지도에서 보기 is the pin on the photo itself.
    @ViewBuilder private func details(_ moment: TripPhotoMoment, _ record: PhotoRecord) -> some View {
        HStack(spacing: 10) {
            let photoZone = moment.time.flatMap { time in timeZoneTransitions.last(where: { $0.time <= time })?.toTimeZoneID } ?? zone
            let time = moment.time.map { RecallText.time($0, zoneID: photoZone, home: store.tripWorkspace?.revision.trip.timeZoneID) }
            // The group's line tells its start in the day's zone: a photo read in another zone keeps its time.
            let groupStart = photoZone == zone ? titleStart : nil
            let estimated = store.photoCaptureDisplayIndex.value(for: moment.id)?.basis == .inferred
            // 시간 바꾸기: the photo's own time is typed over in place, even where the line leaves it out.
            let editing = timeEditing == moment.id
            let pieces = RecallPhotoLine.pieces(place: moment.manualAnchor.flatMap(placeWords), time: time,
                groupStart: editing ? nil : groupStart, note: clockNote(moment, record))
            if pieces.lead != nil || pieces.time != nil || pieces.trail != nil {
                HStack(spacing: 0) {
                    if let lead = pieces.lead { Text(lead + (pieces.time != nil || pieces.trail != nil ? " · " : "")) }
                    if let shown = pieces.time.map({ estimated && moment.time != nil ? "≈" + $0 : $0 }) {
                        // A photo with no time yet is given one from the trip's first day.
                        let opens = isHistorical || store.isPlacedInOtherDay(moment.id) || !store.tripPhotoIDs.contains(moment.id) ? nil
                            : moment.time ?? store.tripWorkspace?.revision.trip.start
                        InlineTimeText(text: shown, time: opens, zoneID: photoZone, withDate: moment.time == nil,
                            editing: Binding(get: { editing }, set: { timeEditing = $0 ? moment.id : nil }),
                            help: estimated ? String(localized: "옮긴 자리로 짐작한 시각 · 클릭해 시간 바꾸기") : String(localized: "클릭해 이 사진의 시간 바꾸기")) { typed in
                            store.changeCaptureTime(of: moment.id, to: typed, zoneID: photoZone, undoManager: undoManager)
                        }
                        .foregroundStyle(estimated ? .secondary : ArchiveTheme.supportingText)
                    }
                    if let trail = pieces.trail { Text((pieces.time != nil ? " · " : "") + trail) }
                }
                .font(ArchiveFont.caption).monospacedDigit().foregroundStyle(ArchiveTheme.supportingText)
            }
            Spacer()
            Menu { photoOptions(moment, record) } label: { Label("사진 옵션", systemImage: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("사진 옵션 · \(record.filename)")
        }
        .buttonStyle(.borderless).controlSize(.small).font(ArchiveFont.caption)
        .onChange(of: store.inPlaceEdits.timeEditRequest, initial: true) {
            guard store.inPlaceEdits.timeEditRequest == moment.id, !isHistorical else { return }
            store.inPlaceEdits.timeEditRequest = nil
            store.inPlaceEdits.clear()
            timeEditing = moment.id
        }
        // Typing a time is an edit of its own: a new block's photos being chosen are let go.
        .onChange(of: timeEditing) { if timeEditing != nil { store.inPlaceEdits.clear(); store.itinerary.newRun.cancel() } }
        EditFollowUpRow(store: store, site: .photo(moment.id))
        if !isHistorical { placementNotice(record) }
    }
    /// The place the owner gave the photo, or that the app worked out for it and the owner accepted.
    private func placeWords(_ anchor: ManualPhotoAnchor) -> String? {
        anchor.isEstimate ? (anchor.placeName.nonEmptyName.map { "≈" + $0 } ?? String(localized: "짐작한 위치")) : anchor.placeName.nonEmptyName
    }
    /// 사진 옵션: the same items from the menu next to the photo and from a right click on it. Looking
    /// first; then changing its time, place or spot in the itinerary; its block; and taking it out of
    /// the trip last.
    @ViewBuilder private func photoOptions(_ moment: TripPhotoMoment, _ record: PhotoRecord) -> some View {
        Button("크게 보기 · Space") { openPreview(record, moment) }
        Button(RecallPhotoMapJump.title) { showOnMap(moment) }
        Button("사진 정보") { store.selectedPhotoID = record.id; store.showsInspector = true }
        if !isHistorical {
            // What places, moves or removes a picked photo acts on every picked one; while a new block's
            // photos are chosen the picks are not marked, so the photo acts alone.
            let acting = picked.contains(moment.id) && !store.itinerary.newRun.isActive ? picked : [moment.id]
            let many = acting.count > 1
            Divider()
            // A photo the owner put in another day before photos stopped moving days goes back to its own.
            if store.isPlacedInOtherDay(moment.id) {
                let placed = acting.filter(store.isPlacedInOtherDay)
                Button(placed.count > 1 ? String(localized: "사진 \(String(describing: placed.count))장 원래 날로 되돌리기") : String(localized: "원래 날로 되돌리기")) {
                    store.returnToCaptureDay(Array(placed), undoManager: undoManager)
                }
            }
            Button("시간 바꾸기") { select(moment); store.inPlaceEdits.timeEditRequest = moment.id }
                .disabled(store.isPlacedInOtherDay(moment.id) || !store.tripPhotoIDs.contains(moment.id))
            Button(many ? String(localized: "사진 \(String(describing: acting.count))장 지도에서 위치 옮기기") : String(localized: "지도에서 위치 옮기기")) { select(moment); store.beginMapPlacing([moment.id] + Array(acting)) }
            if let startMove, store.tripPhotoIDs.contains(moment.id) {
                Button(many ? String(localized: "사진 \(String(describing: acting.count))장 일정에서 옮기기") : String(localized: "일정에서 옮기기")) { select(moment); startMove(Array(acting)) }
                    .disabled(store.isPlacedInOtherDay(moment.id))
            }
            if store.canUseTray, store.tripPhotoIDs.contains(moment.id) {
                // Held: back as it was. Otherwise into the 임시 보관함, out of the route for now.
                if store.trayPhotoIDs.contains(moment.id) {
                    Button("그대로 되돌리기") { store.takeOutOfTray([moment.id] + acting.subtracting([moment.id]), undoManager: undoManager) }
                } else {
                    Button(many ? String(localized: "사진 \(String(describing: acting.count))장 임시 보관함에 넣기") : String(localized: "임시 보관함에 넣기")) { store.putInTray([moment.id] + acting.subtracting([moment.id]), undoManager: undoManager) }
                }
            }
            if let items = runOptions?.items(moment.id), !items.isEmpty {
                Divider()
                Section("묶음") {
                    ForEach(items) { item in Button(item.title, action: item.action) }
                }
            }
            if store.tripPhotoIDs.contains(record.id) {
                Divider()
                Button(many ? String(localized: "사진 \(String(describing: acting.count))장 여행에서 빼기") : String(localized: "여행에서 빼기")) {
                    // Picked photos can be of several capture days.
                    store.removeFromTrip(acting, day: acting.count > 1 ? nil : tripDay(moment), undoManager: undoManager)
                }
                if photos.count > 1 {
                    Button("이 묶음 \(photos.count)장 모두 여행에서 빼기") {
                        // A group moved here from another day can hold photos of several capture days.
                        let moved = photos.contains { store.isPlacedInOtherDay($0.id) }
                        store.removeFromTrip(Set(photos.map(\.id)), day: moved ? nil : tripDay(moment), undoManager: undoManager)
                    }
                }
            }
        }
    }
    /// Something places the photo, so the map has somewhere to go for it.
    private func located(_ moment: TripPhotoMoment) -> Bool {
        RecallPhotoMapJump.target(recorded: moment.coordinate, estimate: store.photoEstimates[moment.id]) != nil
    }
    /// 지도에서 보기: the photo becomes the selected one, and the day map zooms to where it was taken and
    /// rings its dot. A thumbnail asked from stays under the pointer.
    private func showOnMap(_ moment: TripPhotoMoment) {
        clickedID = moment.id; selectedID = moment.id
        select(moment)
        store.showPhotoOnMap(moment.id)
    }
    private func mapButton(_ slot: RecallPhotoMapJump.Slot, _ moment: TripPhotoMoment) -> RecallPhotoMapButton {
        RecallPhotoMapButton(slot: slot, located: located(moment)) { showOnMap(moment) }
    }
    private func openPreview(_ photo: PhotoRecord, _ moment: TripPhotoMoment? = nil) {
        if let moment = moment ?? selected { selectedID = moment.id; select(moment) }
        store.photoPreviewPhoto = photo
    }
    private func moveSelection(by offset: Int) -> KeyPress.Result {
        guard photos.count > 1 else { return .ignored }
        let next = index + offset
        if photos.indices.contains(next) {
            let moment = photos[next]
            selectedID = moment.id
            select(moment)
            // In the open grid the focus goes with the selection, which keeps the selected cell in view.
            if expanded { gridFocus = moment.id }
        }
        return .handled
    }
    private func cell(_ item: Shown, side: CGFloat) -> some View {
        let moment = item.moment, photo = item.photo
        return RecallPhotoThumbnail(photo: photo, store: store, selected: selected?.id == moment.id, side: side, picked: marked.contains(moment.id),
            open: { openPreview(photo, moment) }, menu: { AnyView(photoOptions(moment, photo)) },
            dragPayload: dragPayload.map { make in { make(moment.id) } }, mapButton: mapButton(.thumbnail, moment)) {
            clickedID = moment.id; selectedID = moment.id; select(moment)
        }
        .movingWobble(moment.id, active: moving.contains(moment.id), cornerRadius: 4)
        .trayPlaceholder(moment.id, store: store)
    }
}

/// Under a group's strip while photos are moved: what letting go at the gap under the pointer (or chosen
/// with ↑/↓) inside the strip does, "≈14:32 · 시계탑 묶음에 넣기". Its own view, so the pointer
/// moving from gap to gap redraws only this line.
private struct RecallStripLanding: View {
    let store: ArchiveStore
    let photos: [UUID]
    let gapBefore: (UUID) -> ItineraryGap?
    var body: some View {
        let moving = store.itinerary.moving
        if let active = moving.active, let gap = photos.lazy.compactMap(gapBefore).first(where: { $0.id == active }) {
            let text = store.landingText(moving.photoIDs, at: gap)
            HStack(spacing: 6) {
                Image(systemName: "plus.circle.fill").foregroundStyle(.tint).accessibilityHidden(true)
                Text(text.time).monospacedDigit().foregroundStyle(.secondary)
                Text("· " + text.outcome).lineLimit(1)
                Text("· 누르거나 Return으로 놓기").foregroundStyle(.secondary).lineLimit(1)
            }
            .font(ArchiveFont.caption)
        }
    }
}

/// The line under a group's selected photo: the place the owner gave it, its time and a word about that
/// time ("촬영 시간대 미확인"). The time the group's own line already starts with is not said again.
enum RecallPhotoLine {
    /// `time`: the photo's time as shown, nil when it has none. `groupStart`: the time the group's line
    /// begins with, when it shows one. Nil when nothing is left to say.
    static func text(place: String?, time: String?, groupStart: String?, note: String?) -> String? {
        let pieces = pieces(place: place, time: time, groupStart: groupStart, note: note)
        let parts = [pieces.lead, pieces.time, pieces.trail].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    /// `text` in its three parts, so the time can be typed over in place: the place, the time when the
    /// line says it ("시각 미확인" when there is none; nil when it is the group's start), the rest.
    static func pieces(place: String?, time: String?, groupStart: String?, note: String?) -> (lead: String?, time: String?, trail: String?) {
        func trimmed(_ value: String?) -> String? {
            value.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        let shownTime: String? = time == nil ? String(localized: "시각 미확인") : time == groupStart ? nil : trimmed(time)
        return (trimmed(place), shownTime, trimmed(note))
    }
}

/// The 묶음 items 사진 옵션 offers for a photo of a run of the day's photo blocks ("여기서 새 묶음 시작",
/// "앞 묶음과 합치기" …): only those that apply to that photo.
struct RecallRunOptions {
    struct Item: Identifiable {
        var id: String { title }
        let title: String
        let action: () -> Void
    }
    let items: (UUID) -> [Item]
}

/// Where the picture of a large photo is drawn inside its frame, for what sits on its corner.
private struct RecallPictureBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// Makes a photo a drag source when the itinerary can take it somewhere else.
private struct RecallPhotoDrag: ViewModifier {
    let payload: (() -> String)?
    func body(content: Content) -> some View {
        if let payload { content.onDrag { JournalDragDiagnostics.provider(payload(), kind: "photo") } } else { content }
    }
}

/// One photo of a group shown large in the itinerary, in its own shape, decoded at the size it is drawn.
struct RecallItineraryPhoto: View {
    let photo: PhotoRecord
    let store: ArchiveStore
    var selected = false
    var picked = false
    @Environment(\.displayScale) private var displayScale
    @State private var image: NSImage?
    @State private var pixels = 0
    @State private var near = false
    private var aspect: CGFloat {
        let metadata = photo.metadata
        guard metadata.width > 0, metadata.height > 0 else { return 4 / 3 }
        let ratio = CGFloat(metadata.width) / CGFloat(metadata.height)
        return (5...8).contains(metadata.orientation) ? 1 / ratio : ratio
    }
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image { Image(nsImage: image).resizable().scaledToFit() }
                else { Rectangle().fill(.quaternary) }
            }
            .aspectRatio(aspect, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(selected ? Color.teal : .clear, lineWidth: 3) }
            .anchorPreference(key: RecallPictureBounds.self, value: .bounds) { $0 }
            if picked { RecallPickedMark().padding(6) }
        }
        .frame(maxWidth: 720, maxHeight: 560)
        .onGeometryChange(for: Int.self) { proxy in
            // Whole steps of 128 pixels, so a small change in the column's width does not decode again.
            let side = max(proxy.size.width, proxy.size.height) * displayScale
            return min(640, max(128, Int((side / 128).rounded(.up)) * 128))
        } action: { pixels = $0 }
        .recallNearScreen($near)
        .task(id: "\(photo.id):\(pixels):\(store.previewRevision):\(near)") {
            guard pixels > 0, near else { return }
            let value = await store.itineraryImage(photo, pixels: pixels)
            if !Task.isCancelled { image = value }
        }
    }
}

/// The check on a photo ⌘-picked to move with others.
struct RecallPickedMark: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
            .font(.system(size: 16)).accessibilityLabel("고른 사진")
    }
}

/// One photo the route leaves out, with what the owner can do about it and, by the trip's other photos,
/// where the traveller was when it was taken and when the traveller was near the place it records.
struct RecallPhotoPlacementRow: View {
    enum Reason {
        /// Taken somewhere the traveller could not have gone and come back from in time.
        case unreachable
        /// The device marked its position as a rough guess and nothing else places it.
        case roughPosition
    }
    let moment: TripPhotoMoment
    let photo: PhotoRecord
    let reason: Reason
    let store: ArchiveStore
    let zone: String
    let selected: Bool
    let select: (TripPhotoMoment) -> Void
    @Environment(\.undoManager) private var undoManager
    var body: some View {
        let suggestion = store.offRouteSuggestion(for: moment)
        HStack(alignment: .top, spacing: 8) {
            RecallPhotoThumbnail(photo: photo, store: store, selected: selected, side: 44) { select(moment) }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    switch reason {
                    case .unreachable:
                        Button("일정에 넣고 지도에 표시", systemImage: "checkmark") { store.choosePhotoPlacement(moment.id, .recorded) }
                            .help("이 여행에서 찍은 사진이 맞습니다. 기록된 위치 그대로 일정과 지도 동선에 넣습니다.")
                        Button("일정·지도에서 숨김", systemImage: "eye.slash") { store.setOffRoutePhotos([moment.id], hidden: true, undoManager: undoManager) }
                            .help("일정과 지도에서 보이지 않게 합니다. 여행과 원본에는 그대로 있고, 이날 일정 끝의 ‘숨긴 사진 다시 보이기’나 실행 취소로 되돌립니다.")
                        Button("여행에서 빼기", systemImage: "minus.circle") { store.removeFromTrip([moment.id], day: nil, undoManager: undoManager) }
                            .help("이 여행 사진이 아닙니다. 여행에서 빼고 보관함에는 남깁니다. 실행 취소로 되돌립니다.")
                    case .roughPosition:
                        Button("기록된 위치 쓰기", systemImage: "mappin.and.ellipse") { store.choosePhotoPlacement(moment.id, .recorded) }
                            .help("기기가 어림한 위치가 맞다면 그대로 지도 동선에 넣습니다. ‘앱 추정으로 되돌리기’로 다시 뺄 수 있습니다.")
                        Button("지도에서 위치 옮기기", systemImage: "mappin") { select(moment); store.beginMapPlacing([moment.id]) }
                            .help("지도에서 이 사진을 찍은 곳을 직접 고릅니다. 원본 사진은 그대로입니다.")
                    }
                }.controlSize(.small)
                if let place = suggestion?.place {
                    HStack(spacing: 6) {
                        Text("이 시각에는 \(store.areaNames.name(at: place.coordinate).map { String(localized: "\(String(describing: $0)) 주변") } ?? String(localized: "앞뒤 사진을 찍은 곳"))에 있었습니다.")
                        Button("그 자리에서 옮기기") { select(moment); store.beginMapPlacing([moment.id], near: place.coordinate) }.buttonStyle(.link)
                            .help("하루 지도에서 이 사진을 그 자리에 놓고 끌어 맞춥니다")
                    }
                }
                if let visit = suggestion?.visit {
                    HStack(spacing: 6) {
                        Text("사진에 기록된 곳 근처에는 \(Self.dayAndTime(visit.time, zoneID: displayZone(visit.time))) 무렵에 있었습니다.")
                        // The app's reading of when the traveller was there: written as an estimate, undone with ⌘Z.
                        Button("이 시각으로 맞추기") {
                            select(moment)
                            store.setCaptureTimes([moment.id: ClockParameters(timeZoneID: displayZone(visit.time), estimatedCaptureTime: visit.time)],
                                name: String(localized: "시간 바꾸기"), undoManager: undoManager)
                        }.buttonStyle(.link).help("이 사진의 시각을 그 무렵으로 짐작해 둡니다. 원본 사진은 그대로이고 ⌘Z로 되돌립니다.")
                    }
                }
                if suggestion?.place == nil, suggestion?.visit == nil {
                    Text("이 사진의 위치나 시각을 추정할 다른 사진이 없습니다.")
                }
            }.font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
            Spacer(minLength: 0)
        }
    }
    private func displayZone(_ date: Date) -> String {
        store.tripWorkspace.map { store.recallDisplayZone(at: date, in: $0) } ?? zone
    }
    private static func dayAndTime(_ date: Date, zoneID: String) -> String {
        let formatter = DateFormatter(); formatter.locale = AppLanguage.locale
        formatter.timeZone = TimeZone(identifier: zoneID); formatter.dateFormat = AppLanguage.isEnglish ? "MMM d HH:mm" : "M월 d일 HH:mm"
        return formatter.string(from: date)
    }
}

/// A quiet block at the end of a day for photos whose recorded position is too rough to draw (an error
/// over 1 km) and that nothing else places. They stay in the itinerary; only the route leaves them out.
/// After the trip's last day it also holds the photos without a time: they are on no day and no route.
struct RecallUnplacedPhotosBlock: View {
    let day: TripRecallDay
    let workspace: TripWorkspace
    let store: ArchiveStore
    let select: (UUID) -> Void
    var body: some View {
        let unplaced = store.unplacedRoutePhotos(among: store.itineraryPhotos(of: day, in: workspace))
        if !unplaced.isEmpty {
            let zone = day.timeZoneID(fallback: workspace.revision.trip.timeZoneID)
            VStack(alignment: .leading, spacing: 8) {
                Label("동선에 넣지 못한 사진 \(unplaced.count)장", systemImage: "location.slash").font(ArchiveFont.callout)
                Text("기기가 기록한 위치 오차가 1km를 넘고 앞뒤 사진으로도 자리를 추정하지 못해 지도 동선에서만 뺐습니다. 일정과 원본에는 그대로 있습니다.")
                    .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText).fixedSize(horizontal: false, vertical: true)
                ForEach(unplaced) { moment in
                    if let photo = store.photo(moment.id) {
                        RecallPhotoPlacementRow(moment: moment, photo: photo, reason: .roughPosition, store: store,
                            zone: day.timeZoneID(at: moment.time, fallback: zone), selected: store.selectedPhotoID == moment.id) { select($0.id) }
                    }
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(ArchiveTheme.supportingText.opacity(0.06), in: .rect(cornerRadius: 6))
        }
        let untimed = store.untimedTripPhotos(after: day, in: workspace)
        if !untimed.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("시각 미확인", systemImage: "clock.badge.questionmark").font(ArchiveFont.callout)
                RecallPhotoGallery(photos: untimed, store: store, zone: day.timeZoneID(fallback: workspace.revision.trip.timeZoneID),
                    isHistorical: workspace.isHistorical) { select($0.id) }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(ArchiveTheme.supportingText.opacity(0.06), in: .rect(cornerRadius: 6))
        }
    }
}

struct RecallPhotoThumbnail: View {
    let photo: PhotoRecord
    let store: ArchiveStore
    let selected: Bool
    let side: CGFloat
    /// Picked with ⌘-click to move with other photos.
    var picked = false
    /// Takes the photo out of the open trip, when it belongs to it.
    var remove: (() -> Void)? = nil
    /// What a double click does, after the first click selected the photo.
    var open: (() -> Void)? = nil
    /// The right-click menu, when the place showing the photo has its own options for it.
    var menu: (() -> AnyView)? = nil
    /// What dragging the photo carries, where it can be dragged.
    var dragPayload: (() -> String)? = nil
    /// 지도에서 보기 on the thumbnail's corner while the pointer is on it, where the itinerary offers it.
    var mapButton: RecallPhotoMapButton? = nil
    let select: () -> Void
    @Environment(\.displayScale) private var displayScale
    @State private var image: NSImage?
    @State private var hovering = false
    @State private var near = false
    @FocusState private var photoFocused: Bool
    /// Decoded at about twice the tile's side, so the square crop of a wide photo still fills it sharply.
    private var pixels: Int { max(64, Int((side * displayScale * 2 / 64).rounded(.up)) * 64) }
    var body: some View {
        // Not a button: a drag that starts on a button never starts, and a click here only selects.
        Group {
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
            else { Image(systemName: "photo").frame(maxWidth: .infinity, maxHeight: .infinity) }
        }.frame(width: side, height: side).clipped().clipShape(.rect(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).stroke(selected ? Color.teal : .clear, lineWidth: 3) }
            .overlay(alignment: .topTrailing) { if picked { RecallPickedMark().padding(3) } }
            .contentShape(.rect)
            .onTapGesture { photoFocused = true; select() }
            .accessibilityElement(children: .ignore).accessibilityLabel(photo.filename)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton).accessibilityAction { select() }
            .onDoubleClick(help: String(localized: "\(String(describing: photo.filename)) · 두 번 클릭: 크게 보기"), perform: open)
            .focusable(interactions: .edit).focused($photoFocused)
            .onKeyPress(.space) { select(); store.photoPreviewPhoto = photo; return .handled }
            .contextMenu {
                if let menu { menu() } else {
                    Button("크게 보기 · Space") { select(); store.photoPreviewPhoto = photo }
                    Button("지도에서 보기") { select(); store.showPhotoOnMap(photo.id) }
                    if let remove { Button("여행에서 빼기", action: remove) }
                }
            }
            .modifier(RecallPhotoDrag(payload: dragPayload))
            // Above the photo and not part of it: a click on the pin does not also select, open or drag.
            .overlay(alignment: .bottomTrailing) {
                if let mapButton {
                    RecallPhotoMapButton(slot: mapButton.slot, located: mapButton.located, hovering: hovering, action: mapButton.action).padding(3)
                }
            }
            .onHover { hovering = $0 }
            .recallNearScreen($near)
            .task(id: "\(photo.id)-\(pixels)-\(store.previewRevision)-\(near)") {
                guard near else { return }
                let value = await store.itineraryImage(photo, pixels: pixels)
                if !Task.isCancelled { image = value }
            }
    }
}

extension View {
    /// Runs `action` on a double click, alongside what a single click on this view already does, and
    /// says so on hover. Without an action the view is left as it is.
    @ViewBuilder func onDoubleClick(help: String, perform action: (() -> Void)?) -> some View {
        if let action {
            contentShape(.rect).simultaneousGesture(TapGesture(count: 2).onEnded { action() }).help(help)
        } else { self }
    }
}

/// Keep loading, missing and cached previews distinct when the cover or source changes.
struct RecallLargePhoto: View {
    let photo: PhotoRecord
    let store: ArchiveStore
    private struct Request: Equatable { let photoID: UUID; let revision: Int }
    private var request: Request { Request(photoID: photo.id, revision: store.previewRevision) }
    @State private var loaded: Request?
    @State private var image: NSImage?
    /// Within a screen of what the itinerary shows: only then is the preview read.
    @State private var near = false

    var body: some View {
        Group {
            if loaded != request {
                // A spinner only where a preview is being read; far away the space waits empty.
                if near { ProgressView().frame(minHeight: 100) } else { Color.clear.frame(minHeight: 100) }
            }
            else if let image {
                // The picture itself, whatever its shape in the frame, is what a corner mark sits on.
                Image(nsImage: image).resizable().scaledToFit().anchorPreference(key: RecallPictureBounds.self, value: .bounds) { $0 }
            } else {
                Label("미리보기 없음", systemImage: "photo").foregroundStyle(.secondary).frame(minHeight: 100)
                    .anchorPreference(key: RecallPictureBounds.self, value: .bounds) { $0 }
            }
        }
        .contentShape(.rect)
        .recallNearScreen($near)
        .task(id: near ? request : nil) {
            guard near else { return }
            let key = request
            let value = await store.thumbnail(photo)
            guard !Task.isCancelled else { return }
            image = value; loaded = key
        }
    }
}

/// Follows the photo chosen elsewhere in this group. Read in a modifier of its own, so choosing a photo
/// redraws this small part of each group rather than every group of the day.
private struct RecallFollowsSelection: ViewModifier {
    let store: ArchiveStore
    let photos: [TripPhotoMoment]
    @Binding var selectedID: UUID?
    func body(content: Content) -> some View {
        content
            .onChange(of: store.selectedPhotoID) {
                if let id = store.selectedPhotoID, photos.contains(where: { $0.id == id }) { selectedID = id }
            }
            .onChange(of: store.itineraryPhotoFocus?.token) {
                if let id = store.itineraryPhotoFocus?.photoID, photos.contains(where: { $0.id == id }) { selectedID = id }
            }
    }
}

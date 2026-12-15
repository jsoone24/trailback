import SwiftUI
import JourneyCore
import OSLog

struct RecallDayTimelineView: View {
    let workspace: TripWorkspace
    let day: TripRecallDay
    let store: ArchiveStore
    /// Kept for the trip screen's call; the itinerary no longer opens the airport-clock or route-diagnosis screens.
    var showAirportComparison: (AirportPhotoClockComparison, TripRecallDay) -> Void = { _, _ in }
    var inspectMovement: (UUID, TripRecallDay) -> Void = { _, _ in }
    /// In the layout that shows every day, makes this day the selected one (and so the map's day).
    var selector: RecallDaySelector? = nil
    private var selectDay: (() -> Void)? { selector.map { selector in { selector.select(day) } } }
    var isSelectedDay = true
    /// The vertical layout pins each day's header itself, as the header of that day's section.
    var showsHeader = true
    /// Height of the day's header when the vertical layout pins it, so a revealed row clears it.
    var pinnedHeaderHeight: CGFloat = 0
    /// The scroll view this day is listed in, for which of the map's requests it still answers (see
    /// `RecallRevealLedger`).
    var revealList = RecallRevealLedger.List(host: "")
    @State private var headerHeight: CGFloat = 0
    /// The group (by its first photo) whose start time is being typed over (시간 바꾸기).
    @State private var editingGroupTime: UUID?
    @AppStorage(RecallItineraryPhotoLayout.defaultsKey) private var photoLayout = RecallItineraryPhotoLayout.preview
    @State private var revealing: Task<Void, Never>?
    /// The pieces of the day the lazy list has built now (`reveal`). Written as they come and go, read only by a jump.
    @State private var builtPieces = RecallBuiltPieces()
    /// The day's grouped photos and open hops, kept from one drawing to the next (see `RecallDayCache`).
    @State private var cache = RecallDayCache()
    /// Owner blocks whose title and text were shown for writing in this spell of writing: emptied while
    /// written, they stay open to be typed in again rather than vanish under the cursor.
    @State private var writtenRunTexts: Set<UUID> = []
    /// When a link in a saved memo was last opened: that click does not open the memo for writing.
    @State private var linkOpenedAt: Date?
    /// The gap (its photo after, "end" at the day's end) whose 사진 strip is open.
    @State private var photoStrip: String?
    @Environment(\.undoManager) private var undoManager
    private var zone: String { day.timeZoneID(fallback: workspace.revision.trip.timeZoneID) }
    private var savedDay: JournalDay? {
        store.journalState?.days.first { $0.tripID == workspace.revision.trip.id && $0.day == day.id }
    }
    private var revision: JournalRevision? { savedDay.flatMap { store.journalState?.revision(for: $0.id) } }
    /// The day's record while it is written here, right in the itinerary.
    private var draft: JournalEditorDraft? {
        workspace.isHistorical ? nil : store.inlineJournalDraft(for: day).flatMap { $0.notebook == nil ? nil : $0 }
    }
    /// The owner's blocks: those being written, or those saved.
    private var recordCells: [JournalCell] { draft?.notebookEditingCells ?? revision?.cells ?? [] }

    var body: some View {
        if showsHeader {
            // The day's header stays on top while its content scrolls under it.
            LazyVStack(alignment: .leading, spacing: 16, pinnedViews: [.sectionHeaders]) {
                Section {
                    dayContent
                } header: {
                    RecallDayHeader(workspace: workspace, day: day, store: store, isSelectedDay: isSelectedDay, bleed: 16, select: selectDay)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                }
            }
        } else { dayContent }
    }

    private var dayContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            // Boarding-pass reading, cabin-photo links and airport clock comparisons are outside 1.0:
            // the itinerary no longer opens them, though their code and saved data stay.
            if let revision {
                VStack(alignment: .leading, spacing: 10) {
                    if !revision.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !RecallText.isAutomaticDayTitle(revision.title, tripTitle: workspace.revision.trip.title, date: day.displayDate) {
                        Text(revision.title)
                            .font(ArchiveFont.title3)
                            .textSelection(.enabled)
                    }
                    if workspace.isHistorical {
                        Text("글은 최신 저장한 하루 기록입니다. 아래의 이전 분석과 기준 시점이 다를 수 있습니다.")
                            .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                    }
                    if revision.cells == nil, !revision.narrative.isEmpty { Text(revision.narrative).font(ArchiveFont.body).lineSpacing(5).lineLimit(3).textSelection(.enabled) }

                }
            }
            if let draft {
                // Writing happens here, in the day's one itinerary; its state and any error are in the pinned header.
                VStack(alignment: .leading, spacing: 24) { automaticTimeline }
                    .journalAutosave(draft, store: store)
            } else { automaticTimeline }
            if !workspace.isHistorical, !workspace.isAnalysisStale { RecallUnplacedPhotosBlock(day: day, workspace: workspace, store: store, select: selectPhoto) }
            let hidden = hiddenPhotoIDs
            if !hidden.isEmpty, !workspace.isHistorical {
                Button("숨긴 사진 \(hidden.count)장 다시 보이기") { store.setOffRoutePhotos(hidden, hidden: false, undoManager: undoManager) }
                    .buttonStyle(.link).font(ArchiveFont.caption)
                    .help("일정과 지도에서만 숨긴 사진 · 여행과 원본에는 그대로")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear {
            revealing?.cancel()
            // The 새 묶음 bar is this day's: its keys never stay with a day no longer in view.
            if store.itinerary.newRun.dayID == day.id { store.itinerary.newRun.cancel() }
        }
        // The day map groups the day's photos as the itinerary's bundles.
        .onChange(of: mapBundles, initial: true) { _, bundles in store.mapBundles.publish(bundles, day: day.id) }
        .onChange(of: draft?.id) { writtenRunTexts = [] }
        // Typing a time is the next action: a question still asked about an earlier edit is let go.
        .onChange(of: editingGroupTime) { if editingGroupTime != nil { store.inPlaceEdits.clear(); store.itinerary.newRun.cancel() } }
        .task(id: workspace.revision.id) { await store.loadItineraryDayPlacements(for: workspace) }
        .task(id: store.placeStopState.mapKey + (store.recallAirportCatalog?.sourceDigest ?? "") + "\(store.recallMapGeneration):\(store.ticketFlights.count):\(store.ticketFlights.first?.landed.timeIntervalSince1970 ?? 0)") {
            store.refreshAirportSuggestions()
        }
        .onReceive(NotificationCenter.default.publisher(for: JournalInsertCommands.insert)) { note in
            if let raw = note.object as? String, let kind = JournalCell.Kind(rawValue: raw) { insertAfterSelectedPhoto(kind) }
        }
        .onReceive(NotificationCenter.default.publisher(for: JournalInsertCommands.split)) { _ in splitAtSelectedPhoto() }
        .onChange(of: store.itinerary.newRun.range) { checkNewRun() }
        .onChange(of: store.itinerary.newRun.commitToken) { makeNewRun() }
    }

    @ViewBuilder private var automaticTimeline: some View {
            let eventResult = events()
            // Every photo block is a run of the day's photos in capture order: the app's groups, cut where
            // a block of the owner's stands, and the owner's blocks themselves.
            let runs = dayRuns(eventResult.items)
            let rows = readingRows(runEvents(eventResult.items, runs: runs))
            if let warning = eventResult.warning {
                Label(warning, systemImage: "info.circle").font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
            }
            // A camera whose light disagrees with its clock is one 제안 행 on its first day: 시간 고치기 opens the
            // time of its first group, [×] says the clock is right. Only the owner moves a clock.
            if !workspace.isHistorical {
                ForEach(store.clockDoubtRows.filter { $0.dayID == day.id && $0.tripID == workspace.revision.trip.id }) { doubt in clockSuggestion(doubt, rows: rows) }
            }
            // The owner's memos stand in this one itinerary, each in front of the photo that follows it in
            // the record.
            let layout = JournalItineraryLayout(cells: recordCells, shownPhotoIDs: Set(runs.day.photoIDs), keeping: draft == nil ? [] : writtenRunTexts)
            let blocks = RecallDayBlocks(cells: recordCells, layout: layout)
            let placements = layout.placements(rowOf: rowOfPhoto(rows))
            let hops = hopsBefore(rows)
            // The owner's 위치 and the suggested airports stand in the gaps between the rows, by time.
            let places = workspace.isHistorical || rows.isEmpty ? [:] : RecallPlaceItem.slots(RecallPlaceItem.items(in: day.interval, store: store), rowStarts: rows.map(\.start))
            // Rows taken during a move or at one place make one block with it (`RecallItineraryGroups`,
            // `RecallItineraryBlocks`).
            let (groups, rides, legs, reading) = itineraryGroups(rows, hops: hops, places: places)
            let shown = ShownHops(hops, layout: groups, key: key, start: \.start)
            let stageable = stageableMovementIDs
            let runOfRow = RecallDayRuns.index(rows.map(\.firstPhotoID), runs: runs.runs)
            // The day's gaps while photos are moved: where they can land, top to bottom.
            let gaps = dayGaps(runs, rows: rows, runOfRow: runOfRow, placements: placements)
            let pieces = RecallDayPieces(rows: rows, runs: runs, runOfRow: runOfRow, groups: groups, table: blockTable(groups, rows: rows),
                                         shown: shown, rides: rides, legs: legs, reading: reading, visits: dayVisits, places: places, placements: placements, blocks: blocks, gaps: gaps, stageable: stageable,
                                         gapEnds: gapRouteEnds(rows), landmarks: RecallDayLandmarks(visits: rows.map(landmarkVisit(of:))))
            if rows.isEmpty {
                // True of a day with only location records too: it says nothing about those.
                Text("이날 찍은 사진 없음").font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText).padding(.vertical, 12)
                if !workspace.isHistorical { placeRows(RecallPlaceItem.items(in: day.interval, store: store)) }
                self.blocks(placements.before.sorted { $0.key < $1.key }.flatMap(\.value) + placements.end, in: blocks)
                insertion(before: nil, runs: runs, gap: gaps.between["end"], memos: gaps.memos["end"] ?? .init())
                    .modifier(RecallGapKeys(store: store, day: day.id, gaps: gaps) { land($0, $1, runs: runs) })
                    // The photos a new block is chosen from changed (a time, the tray, a photo out of the trip).
                    .onChange(of: newRunOrder(runs)) { checkNewRun() }
                    .onChange(of: groundLines(pieces), initial: true) { _, lines in store.groundLines.publish(lines, day: day.id) }
            } else {
                ScrollViewReader { proxy in
                    // Only the rows near the screen are built: a day of hundreds of photos opens at once.
                    // Each row with what stands in front of it is one piece the map's request can always
                    // jump to, built or not (see `reveal`). A block is drawn by its pieces, joined.
                    LazyVStack(alignment: .leading, spacing: RecallBlockBox.spacing) {
                        ForEach(slots(rows)) { slot in
                            VStack(alignment: .leading, spacing: RecallBlockBox.spacing) {
                                if let index = slot.index {
                                    rowPiece(index, slot: slot.id, pieces)
                                } else {
                                    placeRows(places[rows.count] ?? [])
                                    // A hop that leaves the day's last group for a later day, or for no group, comes after it.
                                    ForEach(shown.after) { placed in loneHop(placed, pieces) }
                                    ForEach(RecallGapLines.pieces(row: nil, hasPhotos: false, invites: false), id: \.self) { piece in
                                        if piece == .memos { self.blocks(placements.end, in: blocks) }
                                        else { insertion(before: nil, runs: runs, gap: gaps.between["end"], memos: gaps.memos["end"] ?? .init()) }
                                    }
                                }
                            }.id(slot.id)
                            .onAppear { builtPieces.ids.insert(slot.id) }
                            .onDisappear { builtPieces.ids.remove(slot.id) }
                        }
                    }
                    .modifier(RecallGapKeys(store: store, day: day.id, gaps: gaps) { land($0, $1, runs: runs) })
                    // The photos a new block is chosen from changed (a time, the tray, a photo out of the trip).
                    .onChange(of: newRunOrder(runs)) { checkNewRun() }
                    // A mode or 기타 chosen for one move of a ride elsewhere (a map's "?", 여행 > 선택한 이동) is its line's.
                    .onChange(of: groundLines(pieces), initial: true) { _, lines in store.groundLines.publish(lines, day: day.id) }
                    // The itinerary scrolls only when asked: a photo or a move chosen on the map comes to its
                    // middle, once. Choosing a photo in the itinerary itself never scrolls it.
                    .onAppear {
                        answerRevealRequest(rows, hops: hops, shown: shown, with: proxy)
                        answerPhotoFocus(rows, with: proxy)
                    }
                    .onChange(of: store.recallTimelineRevealRequest) { answerRevealRequest(rows, hops: hops, shown: shown, with: proxy) }
                    .onChange(of: store.itineraryPhotoFocus?.token) { answerPhotoFocus(rows, with: proxy) }
                }
            }
    }
    /// One row of the day with what stands in front of it. In a block, the pieces that belong to it are
    /// drawn in its container (`RecallBlockBox`), joined with the block's other rows; what stands in front
    /// of a block's first row (a 위치 of its own, another move's line, the gap's line before a place) is
    /// outside it.
    @ViewBuilder private func rowPiece(_ index: Int, slot: RecallRowSlot, _ c: RecallDayPieces) -> some View {
        let block = c.table.block(of: index), opens = c.table.opens(index)
        // A place's heading, or a move's line, opens its block; rows after it are inside with all in front of them.
        let leading = block == nil || opens
        let front = c.table.holdsFront(of: index)
        let headKey: String? = if opens, case .move(let key)? = block?.head { key } else { nil }
        let hopsHere = c.shown.before[index] ?? []
        let namer = opens && block?.kind == .place ? blockNamer(index, block: block, c) : nil
        if leading {
            placeRows((c.places[index] ?? []).filter { $0.id != namer.map { RecallPlaceItem.stop($0).id } })
            ForEach(hopsHere.filter { $0.id != headKey }) { placed in loneHop(placed, c) }
        }
        if !front { gapPieces(index, c) }
        VStack(alignment: .leading, spacing: RecallBlockBox.spacing) {
            if !leading {
                placeRows(c.places[index] ?? [])
                ForEach(hopsHere) { placed in hopRow(placed, c) }
            }
            if let headKey, let placed = hopsHere.first(where: { $0.id == headKey }), let block {
                let photos = blockPhotos(block, c)
                // A move's one photo group says its count itself, right under the line.
                hopRow(placed, c, photos: block.rows.count > 1 ? block.photos : nil, strip: blockKey(block, c), railed: true)
                blockStrip(blockKey(block, c), window: hopSpan(placed, c), photos: photos, joins: false, c)
            }
            if front { gapPieces(index, c) }
            eventPiece(index, block: block, namer: namer, c)
        }
        .modifier(RecallBlockBox(piece: c.table.piece(index), key: block.map { blockKey($0, c) }, store: store, kind: block?.kind,
                                 look: blockLook(block, c)))
        .modifier(RecallBlockDrop(key: block.map { blockKey($0, c) + "#" + (slot.row ?? "end") }, store: store, enabled: !workspace.isHistorical) { ids in
            guard let block else { return false }
            return dropOnBlock(block, ids, c)
        })
    }
    /// What stands in a gap in front of row `index`: the day's opening invitation, the owner's memos and
    /// the gap's line (`RecallGapLines`).
    @ViewBuilder private func gapPieces(_ index: Int, _ c: RecallDayPieces) -> some View {
        let row = c.rows[index]
        let anchor = c.rows[index...].lazy.compactMap(\.firstPhotoID).first
        let opening = index == 0 ? invitation(c.rows) : nil
        // A day can always take writing: at its very start whatever comes first, in front of every photo
        // group (right after the memos standing before it, where a memo written there goes) and after the
        // last row (`RecallGapLines`). A day opening with something other than photos has a line at its
        // very start and one in front of its first photos: the same gap, each with its own strip.
        ForEach(RecallGapLines.pieces(row: index, hasPhotos: row.firstPhotoID != nil, invites: opening != nil), id: \.self) { piece in
            switch piece {
            case .invitation:
                Button(opening ?? "") { store.startInlineJournal(day, insert: .note, before: anchor, undoManager: undoManager) }
                    .buttonStyle(.plain).font(ArchiveFont.body).foregroundStyle(ArchiveTheme.supportingText)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    .accessibilityHint("이날의 기록 쓰기")
            case .memos:
                self.blocks(c.placements.before[index] ?? [], in: c.blocks)
            case .line:
                // The line under the memos in front of a row of photos lands photos after them; the day's
                // line above a row without photos is above the memos of the photos after it too (`start`).
                let line = row.firstPhotoID == nil ? "start" : anchor?.uuidString
                insertion(before: anchor, runs: c.runs, gap: line.flatMap { c.gaps.between[$0] }, memos: line.flatMap { c.gaps.memos[$0] } ?? .init(),
                          strip: row.firstPhotoID == nil ? "start" : nil, route: gapRoute(before: anchor, at: index, c))
            }
        }
    }
    /// The row itself: a place block's header over its first row, then its photos (or time zone change).
    @ViewBuilder private func eventPiece(_ index: Int, block: RecallItineraryBlocks.Block?, namer: TripPlaceStop?, _ c: RecallDayPieces) -> some View {
        let row = c.rows[index]
        if let event = row.events.first {
            VStack(alignment: .leading, spacing: 12) {
                // Photos taken during joined flights name no place; the first row after them that continues
                // one names it again.
                let named = c.groups.reheaded[index].map { c.rows[$0] } ?? row
                let heading = c.groups.unheaded.contains(index) ? nil : named.placeHeading
                let headsBlock = block?.kind == .place && c.table.opens(index)
                // A landmark the app guessed heads its block as its 제안 행, which says no span or count.
                let pending = headsBlock && c.landmarks.visit(index).map { !$0.isConfirmed && !workspace.isHistorical } == true && c.landmarks.asks(index)
                if let block, headsBlock, let place = heading {
                    placeHeader(place, row: named, block: block, namer: namer, c)
                } else if let place = heading {
                    placeHeading(place, row: row, named: named, index: index, c)
                }
                VStack(alignment: .leading, spacing: 12) {
                    // A place block of one group says its span and count in its header: the group does not
                    // repeat them.
                    eventRow(event, run: c.runOfRow[index], runs: c.runs, blocks: c.blocks, gaps: c.gaps, zoneID: arrivalZone(block, index: index, c),
                             // No heading above names its area (taken on the way, or going on in an area
                             // after a 위치 naming another place ended its block): its own line does.
                             inArea: c.groups.unheaded.contains(index) || (heading == nil && block?.kind != .place),
                             inMove: block?.kind == .move,
                             titled: !(headsBlock && !pending && heading != nil && block?.rows.count == 1), cut: moveCut(block, c))
                    blockFollowUp(row)
                }
            }.id(row.id).recallLit(row.id, store: store)
        }
    }
    /// A place's heading inside another block (a move's photos at a place), or a landmark the app guessed.
    /// The place's own (local) name follows it more quietly where it is another name; a long heading
    /// goes on to a second line, as before.
    @ViewBuilder private func placeHeading(_ place: String, row: RecallReadingRow, named: RecallReadingRow, index: Int, _ c: RecallDayPieces) -> some View {
        // A landmark the app guessed is a 제안 행 until the owner adds it or turns it down.
        let landmark = c.landmarks.visit(index)
        Group {
            if let landmark, !landmark.isConfirmed, !workspace.isHistorical, c.landmarks.asks(index) {
                landmarkSuggestion(landmark, run: c.landmarks.run(index))
            } else {
                // One click shows the place's whole stay on the map, lit, as one click on a move's line shows the move.
                let last = c.groups.rows[.place(row: index)].map { c.rows[$0.upperBound] } ?? row
                // A landmark guess asked about on an earlier row reads as a guess here.
                let place = landmark.map { !$0.isConfirmed && !workspace.isHistorical } == true ? String(localized: "\(String(describing: place)) · 추정") : place
                Button { showSpanOnMap(start: row.start, end: last.end, highlight: true) } label: {
                    Label { RecallText.paired(place, original: named.placeOriginal) } icon: { Image(systemName: named.airport == nil ? "mappin.circle" : "airplane") }
                        .font(ArchiveFont.title3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(String(localized: "\(String(describing: RecallText.pairedWords(place, original: named.placeOriginal))) · 클릭: 지도에서 보기"))
                // Spoken as the two names with a comma between; with one name, the name as before.
                .accessibilityLabel(Text(verbatim: RecallText.pairedWords(place, original: named.placeOriginal)))
                .accessibilityHint("지도에서 보기")
                .contextMenu { if let landmark, !workspace.isHistorical { landmarkAnswers(landmark) } }
            }
        }
        .padding(.top, 4)
    }
    /// A 장소 block's header: the place's icon and name, its span and photo count, and 사진 추가. One click
    /// shows its stay on the map; a double click (or 이름 바꾸기) names it in place, as a 위치 at its start
    /// (`RecallItineraryBlocks.namesBlock`). A landmark the app guessed stays its 제안 행.
    @ViewBuilder private func placeHeader(_ place: String, row: RecallReadingRow, block: RecallItineraryBlocks.Block, namer: TripPlaceStop?,
                                          _ c: RecallDayPieces) -> some View {
        let landmark = c.landmarks.visit(block.rows.lowerBound)
        if let landmark, !landmark.isConfirmed, !workspace.isHistorical, c.landmarks.asks(block.rows.lowerBound) {
            landmarkSuggestion(landmark, run: c.landmarks.run(block.rows.lowerBound)).padding(.top, 4)
        } else {
            let editable = !workspace.isHistorical
            let named = namer.flatMap { $0.name.isEmpty ? nil : $0.title }
            // A landmark guess asked about on an earlier row reads as a guess here.
            let guessed = landmark.map { !$0.isConfirmed && !workspace.isHistorical } == true
            let title = named ?? (guessed ? String(localized: "\(String(describing: place)) · 추정") : place)
            // A name the owner gave the block stands alone; the place's own (local) name follows the app's.
            let original = named == nil ? row.placeOriginal : nil
            let key = blockKey(block, c)
            let zoneID = day.timeZoneID(at: block.start, fallback: zone)
            // Away from home with the home zone's times too, and how long, as a photo group's own line says them.
            let summary = [RecallGroupSpan.times(block.start, block.end, zoneID: zoneID, home: workspace.revision.trip.timeZoneID),
                           AppLanguage.photos(block.photos, prefixed: true), RecallGroupSpan.length(block.start, block.end)].compactMap { $0 }.joined(separator: " · ")
            let show = { showSpanOnMap(start: block.start, end: block.end, highlight: true) }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let namer, store.placeStopState.naming == namer.id {
                        Image(systemName: "mappin.circle").font(ArchiveFont.title3).foregroundStyle(.secondary).accessibilityHidden(true)
                        RecallPlaceStopNameField(stop: namer, store: store)
                    } else {
                        blockName(title, original: original, airport: row.airport != nil, editable: editable, show: show,
                                  rename: { renameBlock(block, namer: namer, c) },
                                  restore: namer.map { namer in { store.removePlaceStop(namer.id, undoManager: undoManager) } })
                    }
                    Text(summary).font(ArchiveFont.caption).monospacedDigit().foregroundStyle(ArchiveTheme.supportingText).lineLimit(1)
                    Spacer(minLength: 8)
                    if editable { addPhotosButton(key, help: String(localized: "이곳에 사진 넣기: 여행에서 뺀 사진과 이 시간에 찍은 보관함 사진")) }
                }
                .contentShape(.rect)
                .contextMenu {
                    Button("지도에서 보기", action: show)
                    if editable {
                        Button("이름 바꾸기") { renameBlock(block, namer: namer, c) }
                        if let namer { Button("사진의 장소 이름으로 되돌리기") { store.removePlaceStop(namer.id, undoManager: undoManager) } }
                        if let take = takeIntoMove(block, c) { Button("이 사진들을 이동에 넣기", action: take) }
                        if let landmark { Divider(); landmarkAnswers(landmark) }
                    }
                }
                blockStrip(key, window: DateInterval(start: block.start, end: max(block.start, block.end)), photos: blockPhotos(block, c), joins: true, c)
            }
            .padding(.top, 4)
        }
    }
    /// A 장소 block's name in its header: one click shows its stay on the map; a double click names it. With
    /// the keyboard, as in the Finder: Return names it, and ⌘⌫ gives it back its photos' name (⌘Z undoes).
    /// The place's own (local) name follows the name more quietly, and is cut first where the line is short.
    private func blockName(_ title: String, original: String?, airport: Bool, editable: Bool, show: @escaping () -> Void, rename: @escaping () -> Void,
                           restore: (() -> Void)?) -> some View {
        let help = String(localized: "\(String(describing: RecallText.pairedWords(title, original: original))) · 클릭: 지도에서 보기") + (editable ? String(localized: " · 두 번 클릭 또는 Return: 이름 바꾸기") : "")
            + (editable && restore != nil ? String(localized: " · ⌘⌫: 사진의 장소 이름으로 되돌리기") : "")
        return Button(action: show) {
            Label { RecallText.paired(title, original: original) } icon: { Image(systemName: airport ? "airplane" : "mappin.circle") }
                .font(ArchiveFont.title3).lineLimit(1)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { if editable { rename() } })
        .onKeyPress(.return) {
            guard editable else { return .ignored }
            rename(); return .handled
        }
        .onKeyPress(keys: [.delete]) { press in
            guard editable, let restore, press.modifiers.contains(.command) else { return .ignored }
            restore(); return .handled
        }
        .help(help)
        // Spoken as the two names with a comma between; with one name, the name as before.
        .accessibilityLabel(Text(verbatim: RecallText.pairedWords(title, original: original)))
        .accessibilityHint("지도에서 보기")
        .accessibilityAction(named: Text("이름 바꾸기")) { if editable { rename() } }
    }
    /// The block's 사진 추가: opens (or closes) the same strip a gap's 사진 opens, at the block.
    private func addPhotosButton(_ key: String, help: String) -> some View {
        Button(photoStrip == key ? String(localized: "사진 추가 닫기") : String(localized: "사진 추가"), systemImage: photoStrip == key ? "photo.fill" : "photo.badge.plus") {
            photoStrip = photoStrip == key ? nil : key
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless).font(ArchiveFont.callout).foregroundStyle(.secondary)
        .help(photoStrip == key ? String(localized: "사진 넣기 닫기") : help)
    }
    /// The strip of photos that can go in a block (`ItineraryGapPhotoStrip`), under its header: those
    /// taken in its time keep it; any other takes a time in front of the block's last photo.
    @ViewBuilder private func blockStrip(_ key: String, window: DateInterval, photos: [UUID], joins: Bool, _ c: RecallDayPieces) -> some View {
        if photoStrip == key, !store.itinerary.moving.isMoving, !workspace.isHistorical {
            let gap = blockGap(photos: photos, window: window, joins: joins, c)
            ItineraryGapPhotoStrip(store: store, gap: gap, window: window, day: day, zone: zone, writing: draft != nil,
                landTray: store.canUseTray ? { land($0, [$1], runs: c.runs) } : nil,
                trayGap: { blockGap(photos: photos, window: window, joins: joins, c, moving: [$0]) }) { photoStrip = nil }
        }
    }
    /// The gap a block takes photos in: in front of its last photo (`RecallItineraryBlocks.lastGap`), in
    /// the block that holds that photo; for a block none of whose photos stays (a move with no photo), the
    /// gap around its time, inside it (`RecallItineraryBlocks.spanGap`). `moving`: the photos put in;
    /// `joins`: they join the group beside them (`gap`).
    private func blockGap(photos: [UUID], window: DateInterval, joins: Bool, _ c: RecallDayPieces, moving: [UUID] = []) -> ItineraryGap {
        let runs = c.runs, times = runs.day.times, skipping = Set(moving), count = max(1, moving.count)
        guard let spot = RecallItineraryBlocks.lastGap(of: photos, dayOrder: runs.day.photoIDs, skipping: skipping, times: times, count: count) else {
            let spot = RecallItineraryBlocks.spanGap(window, dayOrder: runs.day.photoIDs, times: times, skipping: skipping)
            let bounds = RecallItineraryBlocks.within(window, before: spot.before.flatMap { times[$0] }, after: spot.after.flatMap { times[$0] }, count: count)
            return ItineraryGap(dayID: day.id, before: spot.before, beforeTime: bounds.start, after: spot.after, afterTime: bounds.end, landing: .between)
        }
        return gap(spot, photos: photos, c, skipping: skipping, count: count, joins: joins)
    }
    /// The gap at `spot` of a block with `photos`: between two of them, or after its last one, a short step
    /// on (`RecallItineraryBlocks.afterBound`). In a place (`joins`), photos let go there join the block's
    /// group that holds the photo beside them: the owner's block, or the app's group, as a gap inside that
    /// group does. In a move they take its time only: a block of the owner's never stands under a move
    /// (`RecallItineraryGroups`), so making one there would take the photos out of it.
    private func gap(_ spot: (before: UUID, after: UUID?), photos: [UUID], _ c: RecallDayPieces, skipping: Set<UUID>, count: Int,
                     joins: Bool) -> ItineraryGap {
        let runs = c.runs, times = runs.day.times
        let inside = spot.after.map(photos.contains) ?? false
        let holder = inside ? spot.after ?? spot.before : spot.before
        let run = runs.runs.first { $0.photoIDs.contains(holder) }
        let app: (JournalPhotoRuns.Run) -> JournalLanding = { joins ? .app(photoIDs: $0.photoIDs.filter { !skipping.contains($0) }) : .between }
        let landing: JournalLanding = run.map { run in run.cellID.map { .owner($0) } ?? app(run) } ?? .between
        var afterTime = spot.after.flatMap { times[$0] }
        if !inside, let last = times[spot.before] {
            let departs = c.shown.byKey.values.lazy.map(\.hop.start).filter { $0 >= last }.min()
            afterTime = RecallItineraryBlocks.afterBound(last: last, next: afterTime, departs: departs, count: count)
        }
        return ItineraryGap(dayID: day.id, before: spot.before, beforeTime: times[spot.before], after: spot.after, afterTime: afterTime, landing: landing)
    }
    /// Photos let go anywhere on a block go in it: in front of its last photo (`RecallItineraryBlocks.landing`).
    /// Let go on the block they are in already, nothing changes.
    private func dropOnBlock(_ block: RecallItineraryBlocks.Block, _ ids: [UUID], _ c: RecallDayPieces) -> Bool {
        guard !workspace.isHistorical else { return false }
        let photos = blockPhotos(block, c)
        guard RecallItineraryBlocks.landing(blockPhotos: photos, dayOrder: c.runs.day.photoIDs, moving: ids, times: c.runs.day.times) != nil
        else { return false }
        land(blockGap(photos: photos, window: DateInterval(start: block.start, end: max(block.start, block.end)), joins: block.kind == .place, c, moving: ids),
             ids, runs: c.runs)
        return true
    }
    /// Photos let go on a move with no photo of its own take a time during it.
    private func dropOnLoneHop(_ placed: ShownHops.Placed, _ ids: [UUID], _ c: RecallDayPieces) -> Bool {
        guard !workspace.isHistorical, !ids.isEmpty else { return false }
        land(blockGap(photos: [], window: loneSpan(placed, c), joins: false, c, moving: ids), ids, runs: c.runs)
        return true
    }
    /// A block's photos in capture order.
    private func blockPhotos(_ block: RecallItineraryBlocks.Block, _ c: RecallDayPieces) -> [UUID] {
        let ids = block.rows.flatMap { index in c.rows[index].events.flatMap { event -> [UUID] in
            if case .photos(let photos, _) = event.content { return photos.map(\.id) }
            return []
        } }
        let position = c.runs.position
        return ids.sorted { (position[$0] ?? .max) < (position[$1] ?? .max) }
    }
    private func blockKey(_ block: RecallItineraryBlocks.Block, _ c: RecallDayPieces) -> String {
        "block:" + day.id + ":" + c.rows[block.rows.lowerBound].id
    }
    /// The name a row's place goes by in a move's line: the name the owner gave its place block, else
    /// the row's own (`placeTitle`).
    private func blockTitle(_ index: Int, _ c: RecallDayPieces) -> String? {
        if let block = c.table.block(of: index), block.kind == .place,
           let namer = blockNamer(block.rows.lowerBound, block: block, c), !namer.name.isEmpty { return namer.title }
        return placeTitle(c.rows[index])
    }
    /// The own (local) name of the place `blockTitle` names, read after it in a move's line: none beside
    /// a name the owner gave the block.
    private func blockOriginal(_ index: Int, _ c: RecallDayPieces) -> String? {
        if let block = c.table.block(of: index), block.kind == .place,
           let namer = blockNamer(block.rows.lowerBound, block: block, c), !namer.name.isEmpty { return nil }
        return c.rows[index].events.first.flatMap { placeOriginal($0, at: airport(for: $0)) }
    }
    /// The photos of the group a move's header names by row `index`: its place block's, else the row's own,
    /// in capture order.
    private func groupPhotos(_ index: Int, _ c: RecallDayPieces) -> [UUID] {
        if let block = c.table.block(of: index), block.kind == .place { return blockPhotos(block, c) }
        return c.rows[index].events.flatMap { event -> [UUID] in
            if case .photos(let photos, _) = event.content { return photos.map(\.id) }
            return []
        }
    }
    /// The place block a move's end name is, for a name typed for it: its 위치, else where one names it.
    private func endBlock(_ index: Int, _ c: RecallDayPieces) -> RecallHopEndTarget.Block? {
        guard let block = c.table.block(of: index), block.kind == .place else { return nil }
        let first = blockPhotos(block, c).first.flatMap { id in workspace.photos.first { $0.id == id } }
        return RecallHopEndTarget.Block(namerID: blockNamer(block.rows.lowerBound, block: block, c)?.id, start: block.start,
                                        coordinate: first.flatMap { store.shownCoordinate(of: $0) ?? store.photoEstimates[$0.id] })
    }
    /// The 위치 that names a place block: one at its very start.
    private func blockNamer(_ index: Int, block: RecallItineraryBlocks.Block?, _ c: RecallDayPieces) -> TripPlaceStop? {
        guard let block else { return nil }
        return (c.places[index] ?? []).compactMap { item -> TripPlaceStop? in
            if case .stop(let stop) = item, RecallItineraryBlocks.namesBlock(stopAt: stop.time, blockStart: block.start) { return stop }
            return nil
        }.last
    }
    /// 이름 바꾸기 on a place block: its 위치's name field; a block named only by its photos gets a 위치 at
    /// its start, where its first photo is, with its name field open (as a gap's 장소 does).
    private func renameBlock(_ block: RecallItineraryBlocks.Block, namer: TripPlaceStop?, _ c: RecallDayPieces) {
        if let namer { store.placeStopState.naming = namer.id; return }
        let first = blockPhotos(block, c).first.flatMap { id in workspace.photos.first { $0.id == id } }
        let coordinate = first.flatMap { store.shownCoordinate(of: $0) ?? store.photoEstimates[$0.id] }
        photoStrip = nil
        store.beginPlaceStop(in: RecallPlaceStopSlot(after: block.start, afterCoordinate: coordinate, before: block.start, beforeCoordinate: coordinate),
                             undoManager: undoManager)
    }
    /// A move's line with no photos taken during it: a block of its line alone, which can take photos.
    private func loneHop(_ placed: ShownHops.Placed, _ c: RecallDayPieces) -> some View {
        let key = "block:" + day.id + ":" + placed.id
        return VStack(alignment: .leading, spacing: 12) {
            hopRow(placed, c, strip: key, railed: true)
            // 사진 추가 offers the photos taken in the hop's whole time.
            blockStrip(key, window: hopSpan(placed, c), photos: [], joins: false, c)
        }
        .modifier(RecallBlockBox(piece: .whole, key: key, store: store, kind: .move, look: lineLook(placed, c)))
        .modifier(RecallBlockDrop(key: key + "#hop", store: store, enabled: !workspace.isHistorical) { ids in
            dropOnLoneHop(placed, ids, c)
        })
    }
    /// The time a lone line takes photos dropped on it in: its own (`hopSpan`), or for a stay, whose line
    /// stands in front of the first photos in its time (`RecallItineraryGroups.layout`), from its start to
    /// those photos, so they land right under its line.
    private func loneSpan(_ placed: ShownHops.Placed, _ c: RecallDayPieces) -> DateInterval {
        let span = hopSpan(placed, c)
        guard let at = c.groups.moved[placed.id], c.groups.rows[.move(hop: placed.id)] == nil, c.rows.indices.contains(at) else { return span }
        return DateInterval(start: span.start, end: min(span.end, max(span.start, c.rows[at].start)))
    }
    /// A move block's line on the map, which its rail is drawn with, read where the rail is drawn: the
    /// line of the move that heads it. Nil for a place block or a row in none.
    private func blockLook(_ block: RecallItineraryBlocks.Block?, _ c: RecallDayPieces) -> (@MainActor () -> RecallHopLook)? {
        guard case .move(let key)? = block?.head, let placed = c.shown.byKey[key] else { return nil }
        return lineLook(placed, c)
    }
    /// The map's line a hop's line is drawn with, read where it is drawn: its own, or for a ride the least
    /// certain of its legs', so the ride never reads surer than a part of it.
    private func lineLook(_ placed: ShownHops.Placed, _ c: RecallDayPieces) -> @MainActor () -> RecallHopLook {
        let hop = placed.hop
        guard joinedRun(of: hop, rides: c.rides)?.isGround == true else { return { [store] in RecallHopRow.look(hop, store: store) } }
        let legs = [hop] + (c.shown.legs[placed.id] ?? []).map(\.hop)
        return { [store] in RecallItineraryLook.weakest(legs.map { RecallHopRow.look($0, store: store) }) ?? .unknown }
    }
    /// A hop's time, or its run's.
    private func hopSpan(_ placed: ShownHops.Placed, _ c: RecallDayPieces) -> DateInterval {
        if let run = joinedRun(of: placed.hop, rides: c.rides) { return run.span }
        return DateInterval(start: placed.hop.start, end: max(placed.hop.start, placed.hop.end))
    }
    /// Whether a hop's line is a move on the ground the owner can join or cut: in a ride or a run the owner
    /// joined, or alone, neither a flight nor a stay between two places. Never a route the owner drew where
    /// the app found no move: it is no move of the trip's.
    private func onGround(_ hop: RecallHop, run: RecallMoveRun?, _ c: RecallDayPieces) -> Bool {
        guard hop.drawnRoute == nil else { return false }
        if let run { return run.isGround }
        return c.legs.first { $0.start == hop.start && $0.end == hop.end }.map { $0.moves && !$0.flies } ?? false
    }
    /// 다음 이동과 합치기 on a line: it and the next line of the day become one, when both are moves on the
    /// ground (`onGround`), only photos taken on the way stand between their lines
    /// (`RecallItineraryGroups.joinable`) and the analysis found no stay between them. Nil where not offered.
    private func joinNext(_ placed: ShownHops.Placed, run: RecallMoveRun?, _ c: RecallDayPieces) -> (() -> Void)? {
        guard !workspace.isHistorical, onGround(placed.hop, run: run, c) else { return nil }
        let lines = c.shown.ordered
        guard let at = lines.firstIndex(where: { $0.line.id == placed.id }), at + 1 < lines.count else { return nil }
        let next = lines[at + 1], nextRun = joinedRun(of: next.line.hop, rides: c.rides)
        guard onGround(next.line.hop, run: nextRun, c) else { return nil }
        let start = run?.start ?? placed.hop.start, end = nextRun?.end ?? next.line.hop.end
        let leaves = run?.end ?? placed.hop.end, reaches = nextRun?.start ?? next.line.hop.start
        let low = min(lines[at].at ?? c.reading.count, c.reading.count), high = min(next.at ?? c.reading.count, c.reading.count)
        guard start < end, low <= high, RecallItineraryGroups.joinable(across: c.reading[low..<high]),
              !c.visits.contains(where: { $0.start < reaches && $0.end > leaves }) else { return nil }
        return { [store, undoManager] in store.joinMoves(start: start, end: end, undoManager: undoManager) }
    }
    /// The day's lines that stand for several moves on the ground, each with the moves it stands for as its
    /// row saves a choice for them (`RecallHopRow.members`); none for a past analysis.
    private func groundLines(_ c: RecallDayPieces) -> [RecallGroundLine] {
        guard !workspace.isHistorical else { return [] }
        return c.shown.ordered.compactMap { entry -> RecallGroundLine? in
            let placed = entry.line
            guard let run = joinedRun(of: placed.hop, rides: c.rides), run.isGround, let head = placed.hop.movementID else { return nil }
            let members = ([placed] + (c.shown.legs[placed.id] ?? [])).compactMap { leg -> RecallGroundLine.Member? in
                if case .planned(let request) = leg.hop { return .init(movementID: request.movementID, requestID: request.id) }
                return leg.hop.movementID.map { .init(movementID: $0, requestID: nil) }
            }
            return RecallGroundLine(span: run.span, head: head, members: members)
        }
    }
    /// 이동 나누기 on a line that stands for several moves on the ground: each gets its own line back. Nil on a
    /// line of one move or of flights.
    private func splitRun(_ run: RecallMoveRun?) -> (() -> Void)? {
        guard !workspace.isHistorical, let run, run.isGround else { return nil }
        return { [store, undoManager] in store.splitMoves(start: run.start, end: run.end, undoManager: undoManager) }
    }
    /// 여기서 이동 나누기 for the photos of a move's block whose line stands for several moves on the ground: on a
    /// photo taken where two of them meet, or between them, the line is cut there (`RecallItineraryGroups.cuts`).
    private func moveCut(_ block: RecallItineraryBlocks.Block?, _ c: RecallDayPieces) -> MoveCut? {
        guard !workspace.isHistorical, case .move(let key)? = block?.head, let placed = c.shown.byKey[key],
              let run = joinedRun(of: placed.hop, rides: c.rides), run.isGround else { return nil }
        let legs = ([placed] + (c.shown.legs[key] ?? [])).map { DateInterval(start: $0.hop.start, end: max($0.hop.start, $0.hop.end)) }
        let times = c.runs.day.times
        return { [store, undoManager] id in
            guard let time = times[id], RecallItineraryGroups.cuts(legs, at: time) else { return nil }
            return { store.splitMoves(start: time, end: time, undoManager: undoManager) }
        }
    }
    /// 이 사진들을 이동에 넣기 on a place block's header: the move on the ground whose line stands right beside
    /// the block, before or after it, takes in the block's photos as photos taken on the way (a join over
    /// both). Of two, the nearer in time; the one after on a tie. Nil where no such line stands beside it.
    private func takeIntoMove(_ block: RecallItineraryBlocks.Block, _ c: RecallDayPieces) -> (() -> Void)? {
        guard !workspace.isHistorical else { return nil }
        let lines = c.shown.ordered, lower = block.rows.lowerBound, upper = block.rows.upperBound
        // Just before: in front of the block's first row, or heading the move block that ends right before it.
        let before = lines.last { $0.at == lower || c.groups.rows[.move(hop: $0.line.id)]?.upperBound == lower - 1 }
        let after = lines.first { ($0.at ?? c.rows.count) == upper + 1 }
        func span(_ entry: (line: ShownHops.Placed, at: Int?)?) -> DateInterval? {
            guard let hop = entry?.line.hop else { return nil }
            let run = joinedRun(of: hop, rides: c.rides)
            guard onGround(hop, run: run, c) else { return nil }
            return run?.span ?? DateInterval(start: hop.start, end: max(hop.start, hop.end))
        }
        let earlier = span(before), later = span(after)
        let gapBefore = earlier.map { block.start.timeIntervalSince($0.end) }, gapAfter = later.map { $0.start.timeIntervalSince(block.end) }
        let nearer: DateInterval? = if let later, (gapAfter ?? 0) <= (gapBefore ?? .infinity) { later } else { earlier }
        guard let move = nearer else { return nil }
        let start = min(move.start, block.start), end = max(move.end, block.end)
        return { [store, undoManager] in store.joinMoves(start: start, end: end, takesPhotos: true, undoManager: undoManager) }
    }
    /// The day's blocks, worked out again only when its grouping or rows changed.
    private func blockTable(_ groups: RecallItineraryGroups.Layout, rows: [RecallReadingRow]) -> RecallItineraryBlocks.Table {
        let key = RecallDayCache.BlocksKey(groups: groups, rows: rows.map { RecallItineraryBlocks.Row(start: $0.start, end: $0.end, photos: $0.photoCount) })
        if let cached = cache.blocks, cached.key == key { return cached.value }
        let value = RecallItineraryBlocks.table(groups: groups, rows: key.rows)
        cache.blocks = (key, value)
        return value
    }
    /// The day's bundles for the day map; none for a past analysis.
    private var mapBundles: RecallItineraryBundles? {
        guard !workspace.isHistorical else { return nil }
        let runs = dayRuns(events().items)
        return RecallItineraryBundles(tripRevisionID: workspace.revision.id, day: runs.day, runs: runs.runs, cells: recordCells)
    }
    /// The day's photo runs (see `JournalPhotoRuns`) for its groups and the record's blocks.
    private func dayRuns(_ events: [RecallEvent]) -> RecallDayRuns {
        let groups = events.compactMap { event -> [UUID]? in
            if case .photos(let photos, _) = event.content { return photos.map(\.id) }
            return nil
        }
        let photoDay = JournalPhotoDay(photoIDs: groups.flatMap { $0 }, groups: groups,
                                       times: workspace.isHistorical ? [:] : store.runTimes(for: day, in: workspace))
        // A record saved before a capture time was corrected shows as its next edit will find it: every
        // block of the owner's a run in time again.
        let cells = photoDay.times.isEmpty ? recordCells
            : (try? JournalNotebook(cells: recordCells).normalizedRuns(times: photoDay.times))?.cells ?? recordCells
        return RecallDayRuns(day: photoDay, runs: JournalPhotoRuns.runs(dayPhotoIDs: photoDay.photoIDs, groups: groups, cells: cells))
    }
    /// The day's events with its photo groups replaced by its runs: an owner's block takes the group's
    /// place (and name) where its first photo is, and the parts of the group around it stay the app's.
    private func runEvents(_ events: [RecallEvent], runs: RecallDayRuns) -> [RecallEvent] {
        guard runs.runs.contains(where: { $0.cellID != nil }) else { return events }
        var moments: [UUID: TripPhotoMoment] = [:], episodes: [UUID: RecallPhotoEpisode] = [:]
        for event in events {
            guard case .photos(let photos, let episode) = event.content else { continue }
            for photo in photos { moments[photo.id] = photo; if let episode { episodes[photo.id] = episode } }
        }
        let zones = events.filter(\.isTimeZoneTransition)
        let pieces = runs.runs.compactMap { run -> RecallEvent? in
            let photos = run.photoIDs.compactMap { moments[$0] }
            guard let first = photos.first, let start = first.time, let end = photos.last?.time else { return nil }
            return RecallEvent(sourceID: first.id, start: start, end: end, content: .photos(photos, episodes[first.id]), owner: run.cellID)
        }
        // The runs keep their own order (two can start in the same second); time zone changes go between.
        return RecallDayRuns.interleave(pieces, zones: zones.sorted(by: RecallEvent.inDayOrder), start: \.start)
    }

    /// One hop's line between the photo groups it joins. A hop from or to another day names that day
    /// where this one has no group. The places' names are read by the hop's line, so a name found later
    /// redraws only it. The line of a run of flights that meet (`legs`, its other hops) stands for the
    /// whole run: from its earliest leg's group to the group its last leg reaches, over the run's time.
    /// `photos`: how many were taken during it, when it heads a block; `strip`: the key of its 사진 추가;
    /// `railed`: it heads a block whose rail draws its line, so it shows no swatch of its own.
    private func hopRow(_ placed: ShownHops.Placed, _ c: RecallDayPieces, photos: Int? = nil, strip: String? = nil, railed: Bool = false) -> some View {
        let rows = c.rows, groups = c.groups, legs = c.shown.legs[placed.id] ?? [], stageable = c.stageable
        let hop = placed.hop
        let run = joinedRun(of: hop, rides: c.rides)
        let start = run?.start ?? hop.start, end = run?.end ?? hop.end
        // The line can stand for legs on either side of its own: the run leaves where its earliest leg does
        // and reaches where its latest one does.
        let all = [placed] + legs
        let earliest = all.min { ($0.hop.start, $0.id) < ($1.hop.start, $1.id) } ?? placed
        let latest = all.max { ($0.hop.end, $0.id) < ($1.hop.end, $1.id) } ?? placed
        // A run leaves the photo group in front of its own, which can hold the group its first leg left.
        var left = earliest.from
        if run != nil, let first = groups.rows[.move(hop: placed.id)]?.lowerBound, let leaves = left, leaves >= first {
            left = rows[..<first].lastIndex { $0.firstPhotoID != nil }
        }
        let to = latest.to
        // Read only on the main actor by the row's closures; an older compiler cannot tell that from here.
        nonisolated(unsafe) let pieces = c, leavingHop = earliest.hop
        return RecallHopRow(hop: hop, store: store, zone: day.timeZoneID(at: start, fallback: zone), endZone: day.timeZoneID(at: end, fallback: zone),
            places: {
                (from: left.flatMap { blockTitle($0, pieces) } ?? (start < day.interval.start ? String(localized: "전날") : nil),
                 to: to.flatMap { blockTitle($0, pieces) } ?? (end > day.interval.end ? String(localized: "다음 날") : nil))
            },
            originals: { (from: left.flatMap { blockOriginal($0, pieces) }, to: to.flatMap { blockOriginal($0, pieces) }) },
            // 출발/도착 위치 바꾸기 reads the ends the header names: the group the run leaves and the one it reaches.
            // A route the owner drew runs between two photos, which are its ends: no 위치 can be one.
            endTarget: workspace.isHistorical || hop.drawnRoute != nil ? nil : { side in
                let named = side == .start ? left : to
                // A move that left the day before leaves from that day's photo (전날).
                let leaving = left.map { groupPhotos($0, pieces) }
                    ?? (start < day.interval.start ? leavingHop.movementID.flatMap { store.hopDeparturePhoto(movementID: $0, leaving: start) }.map { [$0] } : nil)
                return store.hopEndTarget(side, rowKey: key(hop), leaving: leaving, arriving: to.map { groupPhotos($0, pieces) },
                                          block: named.flatMap { endBlock($0, pieces) }, start: start, endTime: end,
                                          name: named.flatMap { blockTitle($0, pieces) })
            },
            // A run of flights edits no one move's stages or drawing: those stay on the map and in 여행 > 선택한 이동.
            // A ride's route is drawn over its whole time.
            key: key(hop), drawsRoute: run == nil ? hop.drawnRoute != nil || hop.movementID.map(stageable.contains) == true : run?.isGround == true, run: run, legs: legs.map(\.hop),
            photos: photos, stripOpen: strip != nil && photoStrip == strip,
            addPhotos: strip.flatMap { key in workspace.isHistorical ? nil : { photoStrip = photoStrip == key ? nil : key } }, swatch: !railed,
            joinNext: joinNext(placed, run: run, c), split: splitRun(run)) {
            showSpanOnMap(start: start, end: end, highlight: true)
        }
        .id(key(hop)).recallLit(key(hop), store: store)
    }
    /// A hop's row key in this day's itinerary. A hop across midnight has a line on both of its days,
    /// which the list of every day shows together, so the key names the day.
    private func key(_ hop: RecallHop) -> String { hop.rowKey + "@" + day.id }
    /// A day nothing is written on yet asks for its record at the top, in the day's own facts: where its
    /// photos begin and end (when those places have names) and how many there are.
    private func invitation(_ rows: [RecallReadingRow]) -> String? {
        guard !workspace.isHistorical, !recordCells.contains(where: { $0.kind == .note || !$0.text.isEmpty }) else { return nil }
        let groups = rows.filter { $0.firstPhotoID != nil }
        guard let first = groups.first, let last = groups.last else { return nil }
        return RecallDayInvitation.text(from: placeTitle(first), to: placeTitle(last), photos: groups.reduce(0) { $0 + $1.photoCount })
    }
    /// This day's off-route photos the owner hid from the itinerary and the map.
    private var hiddenPhotoIDs: Set<UUID> {
        let hidden = store.hiddenOffRoutePhotoIDs
        return hidden.isEmpty ? [] : Set(store.itineraryPhotos(of: day, in: workspace).lazy.filter { hidden.contains($0.id) }.map(\.id))
    }
    /// The selected photo, when it shows in this day.
    private var selectedPhotoHere: (id: UUID, time: Date)? {
        guard !workspace.isHistorical, let id = store.selectedPhotoID,
              let time = workspace.photos.first(where: { $0.id == id })?.time,
              PhotoDayPlacements.shows(photoID: id, time: time, in: day, placements: store.itineraryDayPlacements) else { return nil }
        return (id, time)
    }
    /// The menu bar's 글 추가: a memo right after the photo group of the selected photo, when that photo
    /// belongs to this day.
    private func insertAfterSelectedPhoto(_ kind: JournalCell.Kind) {
        guard let (id, time) = selectedPhotoHere else { return }
        let items = events().items
        let rows = readingRows(runEvents(items, runs: dayRuns(items)))
        let after = rows.first { $0.firstPhotoID != nil && $0.contains(id) }?.end ?? time
        let anchor = rows.lazy.filter { $0.start > after }.compactMap(\.firstPhotoID).first
        store.startInlineJournal(day, insert: kind, before: anchor, undoManager: undoManager)
    }
    /// The menu bar's 새 묶음: asks which photos from the selected one on make the new block, when that
    /// photo belongs to this day.
    private func splitAtSelectedPhoto() {
        guard !workspace.isHistorical, let (id, _) = selectedPhotoHere else { return }
        let runs = dayRuns(events().items)
        guard let run = runs.runs.first(where: { $0.photoIDs.contains(id) }), !store.isPlacedInOtherDay(id) else { return }
        startNewRun(from: id, to: run.photoIDs.first == id ? id : run.photoIDs.last, runs: runs)
    }
    /// 새 묶음: asks which photos make the new block, from `anchor` to `end` at first; the owner moves the
    /// end before anything is made.
    private func startNewRun(from anchor: UUID, to end: UUID?, runs: RecallDayRuns) {
        store.itinerary.moving.end()
        store.inPlaceEdits.clear()
        store.itinerary.newRun.start(anchor: anchor, end: end, day: day.id, order: runs.day.photoIDs)
        checkNewRun()
    }
    /// Why this day would refuse the photos chosen for a new block, said on the bar while they are chosen.
    private func newRunRefusal(_ range: [UUID], runs: RecallDayRuns) -> String? {
        if range.isEmpty { return String(localized: "묶을 사진을 고르세요.") }
        if range.contains(where: store.isPlacedInOtherDay) { return String(localized: "다른 날에서 옮긴 사진은 이날 묶음에 넣을 수 없습니다.") }
        return JournalPhotoRuns.makeRunRefusal(Set(range), runs: runs.runs)
    }
    /// The day's photos while a new block is chosen from them here; nothing otherwise, so no other day
    /// compares them.
    private func newRunOrder(_ runs: RecallDayRuns) -> [UUID] {
        store.itinerary.newRun.dayID == day.id ? runs.day.photoIDs : []
    }
    /// The range runs over the day's photos as they are now, and the bar says why the day would refuse it.
    private func checkNewRun() {
        let step = store.itinerary.newRun
        guard step.isActive, step.dayID == day.id else { return }
        let runs = dayRuns(events().items)
        step.refresh(order: runs.day.photoIDs)
        guard step.isActive else { return }
        let refusal = newRunRefusal(step.range, runs: runs)
        if step.refusal != refusal { step.refusal = refusal }
    }
    /// Return on the 새 묶음 bar: the chosen photos become one block of the owner's, one undo step.
    private func makeNewRun() {
        let step = store.itinerary.newRun
        guard step.isActive, step.dayID == day.id else { return }
        let runs = dayRuns(events().items), shown = step.range
        // The day's photos changed since the bar was drawn: it shows them now, and Return makes those.
        step.refresh(order: runs.day.photoIDs)
        guard step.isActive, step.range == shown else { return }
        let range = step.range
        if let refusal = newRunRefusal(range, runs: runs) { step.refusal = refusal; return }
        guard let first = range.first, let last = range.last else { return }
        step.cancel()
        runEdit(String(localized: "새 사진 묶음")) { try $0.makeRun(from: first, to: last, in: runs.day) }
        store.itinerary.picked.subtract(range)
    }
    /// One undoable edit of the day's photo blocks. The day's record opens right here first when it is not
    /// open yet; an edit it refuses says why on the day's error line.
    /// `places`: the photos the edit puts into a block, which then stand where that block does (BlockPlace),
    /// in the same undo step.
    @discardableResult
    private func runEdit(_ name: String, places change: BlockPlaceChange? = nil,
                         _ operation: @escaping (inout JournalNotebook) throws -> Void) -> Bool {
        guard !workspace.isHistorical else { return false }
        let undoManager = undoManager, dayID = day.id
        if let draft { return store.blockEdit(name, in: draft, dayID: dayID, undoManager: undoManager, places: change, operation) }
        store.startInlineJournal(day, insert: nil, before: nil, undoManager: undoManager) { [store] draft in
            store.blockEdit(name, in: draft, dayID: dayID, undoManager: undoManager, places: change, operation)
        }
        return true
    }
    /// "묶음 합치기" of run `run` and the one after it.
    private func mergeRuns(at run: Int, runs: RecallDayRuns) {
        guard runs.runs.indices.contains(run + 1), let first = runs.runs[run].photoIDs.first else { return }
        runEdit(String(localized: "묶음 합치기"), places: .merge(runs.runs[run].photoIDs, runs.runs[run + 1].photoIDs)) {
            try $0.mergeRun(withNext: first, in: runs.day)
        }
    }
    /// The question a block edit asks about where its photos stand (이어서 묻기), under the block holding
    /// the photo it is asked by.
    @ViewBuilder private func blockFollowUp(_ row: RecallReadingRow) -> some View {
        if case .block(let photo)? = store.inPlaceEdits.followUp?.site, !workspace.isHistorical, row.contains(photo) {
            EditFollowUpRow(store: store, site: .block(photo))
        }
    }
    /// The day's header is pinned over the top of the scroll view, so a row brought to the top would sit
    /// under it. Reveal the row's mark instead, which lies one header height (and a little air) above it.
    private var headerInset: CGFloat { showsHeader ? headerHeight : pinnedHeaderHeight }
    /// Brings what the map asked for to the middle of the list: one jump without animation, once the list
    /// has laid out the change that asked for it, then again over the next 1.6 seconds, as rows laid out
    /// and photos loaded only then can shift it. A target in a piece the lazy list has not built is reached by way of that piece,
    /// which the list always finds. `answered` runs once the list was moved.
    private func reveal(_ target: RecallRevealJump, in slot: RecallRowSlot, with proxy: ScrollViewProxy, answered: @escaping @MainActor () -> Void) {
        revealing?.cancel()
        revealing = Task { @MainActor in
            func jump(_ id: some Hashable) {
                var quiet = Transaction()
                quiet.disablesAnimations = true
                withTransaction(quiet) { proxy.scrollTo(id, anchor: .center) }
            }
            func jumpToTarget() {
                switch target {
                case .row(let row): jump(row)
                case .photo(let photo): jump(photo)
                case .largePhoto(let group): jump(RecallLargePhotoSlot(group: group))
                }
            }
            await Task.yield()
            guard !Task.isCancelled else { return }
            // The day builds its rows only near the screen. A target already built is jumped to straight
            // away; otherwise first the piece that holds it, then the target itself once that piece is
            // built. Once more on the next frame, as rows laid out only then can shift it.
            let built = builtPieces.ids.contains(slot)
            if built { jumpToTarget() } else { jump(slot) }
            answered()
            // A piece far down a long day lies past rows not built yet, whose height the list only
            // estimates: one jump lands short of it. Jump again, a few frames apart, until it is built.
            var waited = 0
            while !builtPieces.ids.contains(slot), waited < 20 {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                jump(slot); waited += 1
            }
            // Rows above the target settle from estimated to real heights, and photos load, over the
            // next moments; each moves the target off the middle again. Keep it centred while they do.
            for wait in [17, 60, 140, 260, 450, 700] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled else { return }
                jumpToTarget()
            }
        }
    }
    /// The day's pieces in list order: each row with what stands in front of it, then the day's end.
    private func slots(_ rows: [RecallReadingRow]) -> [RecallRowSlotItem] {
        rows.indices.map { RecallRowSlotItem(id: .init(day: day.id, row: rows[$0].id), index: $0) } + [RecallRowSlotItem(id: .init(day: day.id, row: nil), index: nil)]
    }
    /// The piece holding the row or hop line `key`, where the lines stand as shown.
    private func slot(holding target: String, rows: [RecallReadingRow], shown: ShownHops) -> RecallRowSlot {
        RecallRowSlot.holding(target, day: day.id, rows: rows.map(\.id), hopsBefore: shown.keysBefore)
    }
    /// What a jump to `row` centers: a hop's line; in a photo group the photo asked for (every photo shown
    /// large) or the group's large photo, which shows it.
    private func target(row: String, photo: UUID?, in rows: [RecallReadingRow]) -> RecallRevealJump {
        RecallRevealJump.target(row: row, firstPhoto: rows.first { $0.id == row }?.firstPhotoID, photo: photo,
                                continuous: photoLayout == .continuous)
    }
    /// The map asked to show a move or place of the selected day in the itinerary: its row comes to the
    /// middle of the list, once. The map selects the day it asks about, so a hop across midnight is
    /// answered by the day it was clicked on, from its row there.
    private func answerRevealRequest(_ rows: [RecallReadingRow], hops: DayHops, shown: ShownHops, with proxy: ScrollViewProxy) {
        guard isSelectedDay, let request = store.recallTimelineRevealRequest, store.itinerary.rowReveal.isOpen(request, in: revealList) else { return }
        let piece = store.recallRevealPiece
        let span = piece.flatMap { day.overlaps(start: $0.span.start, end: $0.span.end) ? $0.span : nil }
        // Each hop with the row its line stands in front of (`hopsBefore`).
        let targets = hops.before.sorted { $0.key < $1.key }.flatMap { index, run in
            run.hops.map { RecallRevealTarget.Hop(key: key($0), movementID: $0.movementID, start: $0.start, end: $0.end, before: rows.indices.contains(index) ? rows[index].id : nil) }
        } + (hops.after?.hops ?? []).map { RecallRevealTarget.Hop(key: key($0), movementID: $0.movementID, start: $0.start, end: $0.end, before: nil) }
        let groups = rows.map { row in
            RecallRevealTarget.Row(id: row.id, start: row.start, end: row.end, sources: Set(row.events.flatMap { [$0.sourceID] + ($0.photoContextID.map { [$0] } ?? []) }),
                takesHops: row.firstPhotoID != nil && day.contains(row.start))
        }
        guard let row = RecallRevealTarget.row(hops: targets, rows: groups, movementID: piece?.movementID, span: span) else {
            RecallTripMapView.clickLog.notice("reveal answered with no row: rows=\(rows.count) hops=\(targets.count)")
            // A name field asked for a move with no row here would open later, unasked.
            if store.itinerary.namingOther == piece?.movementID { store.itinerary.namingOther = nil }
            return
        }
        RecallTripMapView.clickLog.notice("reveal row=\(row, privacy: .public) hops=\(targets.count) span=\(span != nil)")
        let list = revealList
        // A later leg of flights that meet is shown on its run's line.
        let shownRow = shown.shownKey(row)
        store.itinerary.light(shownRow)
        reveal(target(row: shownRow, photo: nil, in: rows), in: slot(holding: shownRow, rows: rows, shown: shown), with: proxy) { store.itinerary.rowReveal.answer(request, in: list) }
    }
    /// The map asked to show a photo of this day in the itinerary: its group, showing it large (or, with
    /// every photo shown large, the photo itself), comes to the middle of the list, once.
    private func answerPhotoFocus(_ rows: [RecallReadingRow], with proxy: ScrollViewProxy) {
        guard let focus = store.itineraryPhotoFocus, store.itinerary.rowFocus.isOpen(focus.token, in: revealList),
              let row = photoRow(focus.photoID, in: rows) else { return }
        let list = revealList
        reveal(target(row: row, photo: focus.photoID, in: rows), in: RecallRowSlot(day: day.id, row: row), with: proxy) { store.itinerary.rowFocus.answer(focus.token, in: list) }
    }
    /// The row showing photo `id`: its app group's run, or the owner's block that holds it.
    private func photoRow(_ id: UUID?, in rows: [RecallReadingRow]) -> String? {
        guard let id else { return nil }
        return rows.first { row in row.events.contains { event in
            if case .photos(let photos, _) = event.content { return photos.contains { $0.id == id } }
            return false
        } }?.id
    }
    /// The day's rows in event order; a place or airport names only the first of its adjacent groups.
    private func readingRows(_ events: [RecallEvent]) -> [RecallReadingRow] {
        var rows: [RecallReadingRow] = []
        var previousPlace: String?
        for event in events {
            // Groups at one airport are one place, whichever chapter each is in.
            let at = airport(for: event)
            let place = event.placeChapter ?? at.map { (id: RecallAirportChapter.placeID($0), title: String(localized: "\(String(describing: $0.displayName)) 주변")) } ?? areaChapter(event)
            let heading = place?.id == previousPlace ? nil : place?.title
            let airportHead = place?.id == previousPlace ? nil : at
            if let place { previousPlace = place.id }
            else if case .photos(let photos, _) = event.content, let previousPlace,
                    photos.allSatisfy({ store.recallAirportBrackets[$0.id].map { RecallAirportChapter.placeID($0.airport) } == previousPlace }) {
                // Show the unlocated photos in order without repeating the surrounding chapter title.
            } else { previousPlace = nil }
            rows.append(RecallReadingRow(events: [event], placeHeading: heading, airport: airportHead, placeID: previousPlace,
                                         placeOriginal: heading == nil ? nil : placeOriginal(event, at: at)))
        }
        return rows
    }
    /// The area nearby photos were taken in, as a place their groups share: "X 주변", never a venue the
    /// app claims was visited. Adjacent groups in one area are one place. Nil for other photos, and while
    /// the area has no name.
    private func areaChapter(_ event: RecallEvent) -> (id: String, title: String)? {
        guard case .photos(let photos, let episode) = event.content, episode?.kind == .nearbyPhotos,
              let name = store.areaNames.name(at: groupCoordinate(photos)) else { return nil }
        return ("area:" + name, String(localized: "\(String(describing: name)) 주변"))
    }
    /// The landmark visit a row's photos are, when the app recognised one.
    private func landmarkVisit(of row: RecallReadingRow) -> RecallLandmarkVisit? {
        guard let event = row.events.first, case .photos(_, let episode) = event.content else { return nil }
        return store.landmarkVisit(for: episode?.context)
    }
    /// An added landmark's heading menu: out of the itinerary again, or one of the others nearby instead.
    @ViewBuilder private func landmarkAnswers(_ visit: RecallLandmarkVisit) -> some View {
        Button("일정에서 빼기") { store.answerLandmarkVisit(visit, .rejected, undoManager: undoManager) }
        if !visit.alternatives.isEmpty {
            Divider()
            ForEach(visit.alternatives.prefix(3), id: \.key) { other in
                Button("대신 \(other.shownName)") {
                    store.answerLandmarkVisit(visit, .chose(key: other.key, name: other.name, latitude: other.latitude, longitude: other.longitude),
                                              undoManager: undoManager)
                }
            }
        }
    }
    private func clockSuggestion(_ doubt: ClockDoubtRow, rows: [RecallReadingRow]) -> some View {
        let key = rows.lazy.compactMap(\.events.first).compactMap { event -> UUID? in
            guard case .photos(let photos, _) = event.content, photos.contains(where: { $0.id == doubt.photoID }) else { return nil }
            return photos.first?.id
        }.first
        return RecallSuggestionRow(title: String(localized: "카메라 시계를 확인할까요?"), detail: doubt.words, systemImage: "clock.badge.questionmark",
            acceptTitle: String(localized: "시간 고치기"), acceptSystemImage: "clock", acceptHelp: String(localized: "이 카메라 사진의 시간을 직접 바꿉니다 · 앱은 시계를 옮기지 않습니다"),
            // The group's time opens in place once the row is on screen; the photo is shown and chosen first.
            accept: { store.showPhotoInItinerary(doubt.photoID); editingGroupTime = key },
            dismiss: { store.dismissClockDoubt(doubt, undoManager: undoManager) })
    }
    /// A landmark the app guessed for a group of photos: `시계탑일까요? [+ 일정에 추가] [×] [다른 곳]`.
    /// The landmark's own (local) name follows the question where it is another name.
    /// The first suggestion of a day with more than one also adds them all. What this Mac's model read
    /// in the photos joins the detail, and a guess it did not see there reads more quietly.
    /// `run` is every visit the question stands for (`landmarkRun`): an answer is given to each of them.
    private func landmarkSuggestion(_ visit: RecallLandmarkVisit, run: [RecallLandmarkVisit]) -> some View {
        let visits = run.isEmpty ? [visit] : run
        let suggestions = store.placeSuggestions(on: day)
        let suggestion = suggestions.first { $0.kind == .landmark(visitID: visit.id) }
        let reading = visit.isSeenInPhotos ? String(localized: " · 이 Mac의 모델도 사진에서 알아봄") : visit.isDemoted ? String(localized: " · 이 Mac의 모델은 사진에서 알아보지 못함") : ""
        return RecallSuggestionRow(title: String(localized: "\(String(describing: visit.shownTitle))일까요?"), original: visit.names.original(beside: visit.shownTitle), detail: String(localized: "사진 위치와 머문 시간으로 짐작한 곳") + reading, systemImage: "building.columns",
            isQuiet: visit.isDemoted,
            alternatives: visit.alternatives.prefix(3).map { other in
                (id: String(other.key), name: other.name, choose: {
                    store.answerLandmarkVisits(visits, .chose(key: other.key, name: other.name, latitude: other.latitude, longitude: other.longitude),
                                               undoManager: undoManager)
                })
            },
            accept: { store.answerLandmarkVisits(visits, .confirmed, undoManager: undoManager) },
            dismiss: { store.answerLandmarkVisits(visits, .rejected, undoManager: undoManager) },
            acceptAll: suggestions.first?.id == suggestion?.id ? (suggestions.count, { store.acceptAllSuggestions(on: day, undoManager: undoManager) }) : nil,
            showOnMap: (suggestion?.coordinate ?? visit.coordinate).map { coordinate in
                { store.showPlaceOnMap(markID: suggestion.map { "suggestion:\($0.id)" } ?? "landmark:\(visit.id)", coordinate: coordinate) }
            })
    }
    /// The 위치 and airport suggestions in one gap of the day, in time order.
    @ViewBuilder private func placeRows(_ items: [RecallPlaceItem]) -> some View {
        let suggestions = items.isEmpty ? [] : store.placeSuggestions(on: day)
        ForEach(items) { item in
            switch item {
            case .stop(let stop):
                RecallPlaceStopRow(stop: stop, store: store, zone: day.timeZoneID(at: stop.time, fallback: zone)).id(item.id)
            case .suggestion(let suggestion):
                let departure = if case .airport(_, let leaving) = suggestion.kind { leaving } else { true }
                RecallSuggestionRow(title: departure ? String(localized: "\(String(describing: suggestion.title))에서 출발했나요?") : String(localized: "\(String(describing: suggestion.title))에 도착했나요?"),
                    detail: String(localized: "≈\(String(describing: RecallText.time(suggestion.time, zoneID: day.timeZoneID(at: suggestion.time, fallback: zone)))) · 비행 시각과 공항 위치로 짐작"),
                    systemImage: departure ? "airplane.departure" : "airplane.arrival",
                    accept: { store.acceptSuggestion(suggestion, undoManager: undoManager) },
                    dismiss: { store.dismissSuggestion(suggestion, undoManager: undoManager) },
                    acceptAll: suggestions.first?.id == suggestion.id ? (suggestions.count, { store.acceptAllSuggestions(on: day, undoManager: undoManager) }) : nil,
                    showOnMap: suggestion.coordinate.map { coordinate in { store.showPlaceOnMap(markID: "suggestion:\(suggestion.id)", coordinate: coordinate) } })
                .id(item.id)
            }
        }
    }
    /// The airport a group of photos was taken at: its chapter's, else the one its located photos were all
    /// taken at (`RecallAirportChapter.airport(of:located:)`), so those a chapter leaves out read as it too.
    private func airport(for event: RecallEvent) -> AirportPlace? {
        // Photos of a move's context (a mode the owner saved, say) are at their airport as nearby photos are.
        guard case .photos(let photos, let episode) = event.content,
              episode?.kind == .nearbyPhotos || (episode?.kind == .context && episode?.context?.basis.isMovement == true),
              let first = photos.first else { return nil }
        if let chapter = store.recallAirportChapters[first.id],
           photos.allSatisfy({ store.recallAirportChapters[$0.id]?.id == chapter.id }) { return chapter.airport }
        // A photo the app stands elsewhere (moved, or left off the route) is not where its recorded position says.
        let moved = Set(photos.lazy.filter { store.impossiblePhotoIDs.contains($0.id) || store.shownCoordinate(of: $0) != $0.coordinate }.map(\.id))
        return RecallAirportChapter.airport(of: photos, kind: episode?.kind, located: store.recallLocatedAirports, moved: moved)
    }
    /// A gap of the day (`ItineraryGapRow`), in front of the photo `anchor` (at the day's end without one):
    /// a quiet line with the 텍스트 · 사진 · 위치 icons at rest, and 경로 where `route` can draw one (`gapRoute`),
    /// named under the pointer or keyboard focus, and a memo can be dropped here. While photos are moved or
    /// dragged, they land here. 사진 opens the strip of photos that can go in here, under the line.
    /// `strip` names the line when another one stands in front of the same photo.
    /// `memos`: the owner's memos drawn above and under the line (`RecallDayGaps.memos`).
    @ViewBuilder private func insertion(before anchor: UUID?, runs: RecallDayRuns, gap: ItineraryGap?, memos: RecallGapMemos,
                                        strip: String? = nil, route: (() -> Void)? = nil) -> some View {
        if !workspace.isHistorical {
            let key = (strip.map { $0 + ":" } ?? "") + (anchor?.uuidString ?? "end")
            ItineraryGapRow(gap: gap, store: store, land: { land($0, $1, runs: runs) }, receive: { receiveMemo($0, before: anchor) }) { memoOver in
                RecallInsertionIcons(targeted: memoOver, dropText: memoOver ? JournalDragDiagnostics.preview(.between) : "",
                    photosOpen: photoStrip == key, named: namesItsButtons(before: anchor, strip: strip, runs: runs),
                    text: { photoStrip = nil; store.startInlineJournal(day, insert: .note, before: anchor, undoManager: undoManager) },
                    photos: { photoStrip = photoStrip == key ? nil : key },
                    place: { photoStrip = nil; store.beginPlaceStop(in: idleGap(before: anchor, runs: runs, memos: memos).slot, undoManager: undoManager) },
                    route: route.map { route in { photoStrip = nil; route() } })
            }
            if photoStrip == key, !store.itinerary.moving.isMoving {
                let idle = idleGap(before: anchor, runs: runs, memos: memos)
                ItineraryGapPhotoStrip(store: store, gap: idle.gap, window: idle.window, day: day, zone: zone, writing: draft != nil,
                    landTray: store.canUseTray ? { land($0, [$1], runs: runs) } : nil,
                    trayGap: { idle.gap.leavingOut([$0], in: runs.day) }) { photoStrip = nil }
            }
        }
    }
    /// The line that names its buttons at rest: the day's opening one, and the lines on either side of the
    /// block holding the selected photo of this day. Every other line is icons only.
    private func namesItsButtons(before anchor: UUID?, strip: String?, runs: RecallDayRuns) -> Bool {
        runs.namesButtons(before: anchor, strip: strip, selected: isSelectedDay ? store.selectedPhotoID : nil)
    }
    /// The gap in front of `anchor` (at the day's end without one) when nothing is being moved: the photos
    /// either side and their times, its span (the day's edge where a side has no photo), and where a 위치
    /// put in it starts, between the two photos' places.
    /// `memos`: the owner's memos drawn above and under the line.
    private func idleGap(before anchor: UUID?, runs: RecallDayRuns, memos: RecallGapMemos) -> (gap: ItineraryGap, window: DateInterval, slot: RecallPlaceStopSlot) {
        let ids = runs.day.photoIDs, times = runs.day.times
        let index = anchor.flatMap { runs.position[$0] } ?? ids.count
        let previous = index > 0 && index <= ids.count ? ids[index - 1] : nil
        let next = index < ids.count ? anchor : nil
        let beforeTime = previous.flatMap { times[$0] }, afterTime = next.flatMap { times[$0] }
        let gap = ItineraryGap(dayID: day.id, before: previous, beforeTime: beforeTime, after: next, afterTime: afterTime, landing: .between)
            .lined(follows: memos.follows, precedes: memos.precedes)
        let start = beforeTime ?? day.interval.start
        let window = DateInterval(start: start, end: max(start, afterTime ?? day.interval.end))
        func place(_ id: UUID?) -> GeoCoordinate? {
            guard let id, let moment = workspace.photos.first(where: { $0.id == id }) else { return nil }
            // A photo off the maps (the 임시 보관함's, one from somewhere unreachable) stands where the day's
            // other positions put its time.
            if store.mapAwayPhotoIDs.contains(id) { return moment.time.flatMap { store.slotCoordinate(at: $0, excluding: []) } }
            return store.shownCoordinate(of: moment) ?? store.photoEstimates[id]
        }
        // A day with no photo: the stop goes in the middle of the day.
        let slot = previous == nil && next == nil
            ? RecallPlaceStopSlot(after: day.interval.start, before: day.interval.end)
            : RecallPlaceStopSlot(after: beforeTime, afterCoordinate: place(previous), before: afterTime, beforeCoordinate: place(next))
        return (gap, window, slot)
    }
    /// The day's photos in the order the itinerary shows them, each usable where a route drawn by hand can
    /// start or end at it, as a drawing reads a photo (`ArchiveStore.routeDrawingEndpoint`): it has a time
    /// in this day and a place on the map (its own or the app's estimate), and is neither impossible nor
    /// in the 임시 보관함. Worked out once per drawing of the day, for all its gaps (`RecallGapRoute.Table`).
    private func gapRouteEnds(_ rows: [RecallReadingRow]) -> RecallGapRoute.Table {
        guard !workspace.isHistorical, workspace.analysis != nil else { return .init() }
        let away = store.mapAwayPhotoIDs, estimates = store.photoEstimates
        return .init(rows.enumerated().flatMap { index, row in
            row.events.flatMap { event -> [RecallGapRoute.Photo] in
                guard case .photos(let photos, _) = event.content else { return [] }
                return photos.compactMap { moment in
                    guard let time = moment.time else { return nil }
                    let place = store.shownCoordinate(of: moment) ?? estimates[moment.id]
                    return .init(id: moment.id, time: time,
                                 usable: day.contains(time) && !away.contains(moment.id) && place.map { !$0.isNullIsland } == true, row: index)
                }
            }
        })
    }
    /// 경로 in the gap in front of `anchor` (row `index`): a route drawn by hand from the photo before the gap
    /// to the one after it, never a later one. Where a line of the day already stands between them, or the
    /// gap is inside a move's block (`RecallGapRoute.line`), that line's own 경로 그리기 runs instead: a ride's
    /// over its whole time, a move's, or a drawn route opened again. Nil where no photo with a place stands
    /// on one side (the day's first and last gaps among them), and on a line of flights (`RecallGapRoute.action`).
    private func gapRoute(before anchor: UUID?, at index: Int, _ c: RecallDayPieces) -> (() -> Void)? {
        guard !workspace.isHistorical, let ends = c.gapEnds.ends(before: anchor) else { return nil }
        let block = c.table.block(of: index)
        let inside: ShownHops.Placed? = if let block, block.kind == .move, !c.table.opens(index), case .move(let key) = block.head { c.shown.byKey[key] } else { nil }
        let line = RecallGapRoute.line(before: c.shown.before, ends: ends, inside: inside)
        let run = line.flatMap { joinedRun(of: $0.hop, rides: c.rides) }
        let movementID = line?.hop.movementID.flatMap { c.stageable.contains($0) ? $0 : nil }
        let found: RecallGapRoute.Found? = line.map { line in
            if line.hop.drawnRoute != nil { return .drawn }
            if let run { return .run(ground: run.isGround) }
            return .move(stageable: movementID != nil)
        }
        guard let action = RecallGapRoute.action(found) else { return nil }
        return { [store] in
            switch action {
            case .editDrawn: if let route = line?.hop.drawnRoute { store.editOwnerRoute(routeID: route.routeID) }
            case .drawRun: if let run { store.drawSpan(start: run.start, end: run.end) }
            case .drawMove:
                if let hop = line?.hop, let movementID { store.drawHop(movementID: movementID, start: hop.start, end: hop.end, mode: hop.request?.mode) }
            case .drawFree: store.drawGapRoute(from: ends.start, to: ends.end, span: ends.span)
            }
        }
    }
    /// A photo chosen anywhere in this day (its groups or the owner's blocks). A photo of another day
    /// makes that day the selected one first, so the map moves to it. Choosing never scrolls.
    private func selectPhoto(_ id: UUID) {
        store.selectItineraryPhoto(id, selectDay: isSelectedDay ? nil : selectDay)
    }
    /// A memo dropped on a gap moves there, in front of the photo `anchor`. The day's record must be open.
    private func receiveMemo(_ items: [String], before anchor: UUID?) -> Bool {
        guard !workspace.isHistorical, case .cell(let id)? = try? JournalEditorDraft.dragItem(items), let draft else { return false }
        return draft.receiveMemo(id, before: anchor, store: store, undoManager: undoManager)
    }
    /// Photos let go in `gap` of this day (일정에서 옮기기): they take its time and its block.
    private func land(_ gap: ItineraryGap, _ ids: [UUID], runs: RecallDayRuns) {
        guard !workspace.isHistorical else { return }
        let moving = Set(ids)
        let holders = runs.runs.filter { !moving.isDisjoint(with: $0.photoIDs) }.map(\.cellID)
        store.landItineraryPhotos(ids, at: gap, in: day, photoDay: runs.day, holders: holders, undoManager: undoManager)
    }
    /// The day's gaps photos being moved can land in (none otherwise): in front of each run of photos
    /// (keyed by its first photo) and at the end (`between`), and between two photos of a run (`inner`,
    /// keyed by the photo after it), each with the photos either side of it, those being moved left out.
    /// A gap with the same photos either side as one before it is left out, so one place has one box, and
    /// so is one too narrow in time for them (`ItineraryGap.fits`). Photos of another day held by a block
    /// of the owner's there have no gap here.
    /// A gap in front of a row follows the memos `placements` stands before that row, and the day's last
    /// gap the memos at its end: they are drawn above its line.
    private func dayGaps(_ runs: RecallDayRuns, rows: [RecallReadingRow], runOfRow: [Int: Int],
                         placements: (before: [Int: [JournalCell]], end: [JournalCell])) -> RecallDayGaps {
        // The memos beside each line: above the line in front of a row of photos (keyed by its first
        // photo) and above the day's last one; under the day's line above a row without photos.
        var result = RecallDayGaps()
        for (index, row) in rows.enumerated() {
            if let first = row.firstPhotoID, let memos = placements.before[index] { result.memos[first.uuidString] = .init(follows: memos.map(\.id)) }
        }
        if !placements.end.isEmpty { result.memos["end"] = .init(follows: placements.end.map(\.id)) }
        let opening = rows.first?.firstPhotoID == nil ? rows.lazy.compactMap(\.firstPhotoID).first : nil
        if let opening, let memos = result.memos[opening.uuidString] { result.memos["start"] = .init(precedes: memos.follows) }
        let state = store.itinerary.moving, moving = Set(state.photoIDs)
        let times = runs.day.times
        let count = moving.filter { times[$0] != nil || !state.held.contains($0) }.count
        guard count > 0, !workspace.isHistorical else { return result }
        var rowOfRun: [Int: RecallReadingRow] = [:]
        for (index, run) in runOfRow { rowOfRun[run] = rows[index] }
        let stay = runs.runs.flatMap(\.photoIDs).filter { !moving.contains($0) }
        var place: [UUID: Int] = [:]
        for (index, id) in stay.enumerated() where place[id] == nil { place[id] = index }
        var seen = Set<String>()
        func add(_ gap: ItineraryGap) -> ItineraryGap? {
            guard gap.fits(count), seen.insert(gap.id).inserted else { return nil }
            result.order.append(gap.id); return gap
        }
        func name(_ run: Int) -> String? {
            if let owner = runs.runs[run].cellID, let title = recordCells.first(where: { $0.id == owner })?.displayTitle, !title.isEmpty { return title }
            return rowOfRun[run].flatMap(placeTitle)
        }
        for (index, run) in runs.runs.enumerated() {
            // In front of the run: between the last photo staying before it and the first staying from it on.
            let next = runs.runs[index...].lazy.flatMap(\.photoIDs).first { !moving.contains($0) }
            let previous = next.flatMap { place[$0] }.map { $0 > 0 ? stay[$0 - 1] : nil } ?? stay.last
            if let first = run.photoIDs.first {
                result.between[first.uuidString] = add(ItineraryGap(dayID: day.id, before: previous, beforeTime: previous.flatMap { times[$0] },
                    after: next, afterTime: next.flatMap { times[$0] }, landing: .between, follows: result.memos[first.uuidString]?.follows ?? []))
            }
            // Between two photos of the run, neither of them being moved.
            let landing: JournalLanding = run.cellID.map { .owner($0) } ?? .app(photoIDs: run.photoIDs.filter { !moving.contains($0) })
            for (a, b) in zip(run.photoIDs, run.photoIDs.dropFirst()) where !moving.contains(a) && !moving.contains(b) {
                result.inner[b] = add(ItineraryGap(dayID: day.id, before: a, beforeTime: times[a], after: b, afterTime: times[b],
                    landing: landing, blockName: name(index)))
            }
        }
        result.between["end"] = add(ItineraryGap(dayID: day.id, before: stay.last, beforeTime: stay.last.flatMap { times[$0] },
            after: nil, afterTime: nil, landing: .between, follows: result.memos["end"]?.follows ?? []))
        // The day's line above a row without photos: the gap in front of its first photos, above their memos.
        if let opening, let gap = result.between[opening.uuidString] {
            let start = gap.lined(follows: [], precedes: result.memos["start"]?.precedes ?? [])
            if start.id != gap.id, seen.insert(start.id).inserted, let at = result.order.firstIndex(of: gap.id) { result.order.insert(start.id, at: at) }
            result.between["start"] = start
        }
        return result
    }
    /// What dragging photo `id` carries: it and every other photo ⌘-picked in the itinerary, in time
    /// order, or the photo alone when it is not picked.
    /// Starting the drag is starting to move them (일정에서 옮기기): every gap shows where they can land,
    /// and a drag let go outside a gap ends it. A photo already being moved (from 사진 옵션) carries the
    /// photos moved with it, and they stay moved whatever the drag does.
    private func dragPayload(_ id: UUID) -> String {
        let picked = store.itinerary.picked, moving = store.itinerary.moving
        let ordered: [UUID]
        if moving.isMoving, moving.photoIDs.contains(id) {
            return "journey-photos:" + moving.photoIDs.map(\.uuidString).joined(separator: ",")
        } else if picked.contains(id), picked.count > 1 {
            let times = store.itineraryPhotoTimes
            ordered = picked.sorted { (times[$0] ?? .distantFuture, $0.uuidString) < (times[$1] ?? .distantFuture, $1.uuidString) }
        } else { ordered = [id] }
        Task { @MainActor in store.startItineraryMove(ordered, on: day, byDrag: true) }
        return "journey-photos:" + ordered.map(\.uuidString).joined(separator: ",")
    }
    /// The owner's memos at one place of the itinerary: editable while the day is written, read otherwise.
    /// `all` is the record's layout, worked out once for every place of the day.
    @ViewBuilder private func blocks(_ cells: [JournalCell], in all: RecallDayBlocks) -> some View {
        if let draft {
            ForEach(cells.filter { all.index[$0.id] != nil }) { cell in
                JournalNotebookBlock(draft: draft, store: store, cell: cell, index: all.index[cell.id] ?? 0,
                    itineraryRun: all.layout.run(of: cell.id) ?? (0, 1), run: unseenRun(cell),
                    receive: { items in
                        guard case .cell(let id)? = try? JournalEditorDraft.dragItem(items) else { return false }
                        return draft.receive(id, into: cell.id, store: store, undoManager: undoManager)
                    },
                    dropText: { JournalDragDiagnostics.preview(.block(cell.title)) })
                // A block of the owner's whose photos are off the day, written here: emptied, it stays.
                .onAppear { if cell.kind == .photoGroup { writtenRunTexts.insert(cell.id) } }
            }
        } else if let revision {
            // The itinerary is always where the day is written: a click on a saved block opens the day's
            // record right there, and the block becomes editable in place.
            ForEach(cells) { cell in savedText(cell, revision: revision) }
        }
    }
    /// A block of the owner's whose photos the day does not show stands among the memos; its … menu
    /// still takes it apart.
    private func unseenRun(_ cell: JournalCell) -> JournalRunActions? {
        guard JournalPhotoRuns.isRun(cell) else { return nil }
        return JournalRunActions(canMerge: false, merge: {}, unmake: {
            runEdit(String(localized: "묶음 풀기")) { try $0.unmakeRun(cellID: cell.id, times: store.runTimes(for: day, in: workspace)) }
        })
    }
    /// A saved memo, or the title and text of a saved photo block of the owner's: a click on it goes
    /// straight on writing it.
    private func savedText(_ cell: JournalCell, revision: JournalRevision) -> some View {
        JournalNotebookCellView(cell: cell, revision: revision, zone: zone, store: store, isHistorical: workspace.isHistorical,
            mapTripID: workspace.isAnalysisStale ? nil : workspace.revision.trip.id, showsPhotos: false, selectPhoto: selectPhoto,
            selectable: workspace.isHistorical, openedLink: { linkOpenedAt = Date() })
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .simultaneousGesture(TapGesture().onEnded {
                guard !workspace.isHistorical else { return }
                // A click on a link opens the link only; the memo is not opened for writing with it.
                DispatchQueue.main.async {
                    if let linkOpenedAt, Date().timeIntervalSince(linkOpenedAt) < 0.5 { return }
                    store.startInlineJournal(day, insert: nil, before: nil, undoManager: undoManager) { draft in
                        if !cell.text.isEmpty || !cell.title.isEmpty { draft.focusCellID = cell.id }
                    }
                }
            })
    }
    /// The title and text an owner's photo block was given before, above its photos: written in place
    /// while the day is written, read otherwise. A new block is photos only, like the app's own; a
    /// memo goes in a text block beside it, and every 묶음 action is in 사진 옵션.
    @ViewBuilder private func runText(_ cellID: UUID, run: Int, runs: RecallDayRuns, blocks: RecallDayBlocks) -> some View {
        if let cell = recordCells.first(where: { $0.id == cellID }),
           Self.showsRunText(cell, writing: draft != nil, shownWhileWriting: writtenRunTexts) {
            if let draft {
                let next = runs.runs.indices.contains(run + 1)
                JournalNotebookBlock(draft: draft, store: store, cell: cell, index: blocks.index[cell.id] ?? 0,
                    run: JournalRunActions(canMerge: next,
                        merge: { mergeRuns(at: run, runs: runs) },
                        unmake: { runEdit(String(localized: "묶음 풀기")) { try $0.unmakeRun(cellID: cellID, times: runs.day.times) } }),
                    receive: { _ in false },
                    dropText: { JournalDragDiagnostics.preview(.itinerary) })
                .onAppear { writtenRunTexts.insert(cellID) }
            } else if let revision {
                savedText(cell, revision: revision)
            }
        }
    }
    /// An owner block's title and text show when either has words, and while the day is written also
    /// when they were shown in this spell and have just been emptied. A block given no words stays photos only.
    static func showsRunText(_ cell: JournalCell, writing: Bool, shownWhileWriting: Set<UUID>) -> Bool {
        !cell.title.isEmpty || !cell.text.isEmpty || (writing && shownWhileWriting.contains(cell.id))
    }
    /// The 묶음 items of 사진 옵션 for a photo of run `run`: start a new block here, or of the photos up to
    /// the ⌘-picked ones (both ask for the range inline before anything is made), merge a block with the
    /// one beside it at its edge, make a photo an owner's block's cover, take the block apart. A photo goes to another block by 일정에서 옮기기, and
    /// how the map shows a block is the app's (a saved choice is still read). In a move's block, 여기서 이동 나누기 on a
    /// photo taken where two of its legs meet (`cut`). Items that do not apply (or that the edit would refuse)
    /// are left out.
    private func runOptions(run: Int, runs: RecallDayRuns, cut: MoveCut? = nil) -> RecallRunOptions? {
        guard !workspace.isHistorical, runs.runs.indices.contains(run) else { return nil }
        let photos = runs.runs[run].photoIDs, owner = runs.runs[run].cellID
        let position = runs.position
        return RecallRunOptions { id in
            var items: [RecallRunOptions.Item] = []
            // A photo moved here from another day stays in the itinerary's groups: no 묶음 item applies.
            guard !store.isPlacedInOtherDay(id) else { return [] }
            // A new block always asks which photos first: from here to the block's end (just this photo
            // when it opens the block), shown picked, and Return makes it.
            items.append(.init(title: String(localized: "여기서 새 묶음 시작")) { startNewRun(from: id, to: photos.first == id ? id : photos.last, runs: runs) })
            // While a new block's photos are chosen the picks are not marked: no item reaches for them.
            let picked = store.itinerary.newRun.isActive ? [] : store.itinerary.picked.filter { position[$0] != nil && $0 != id }
            if !picked.isEmpty, let at = position[id] {
                let ends = picked.compactMap { position[$0] } + [at]
                let lo = ends.min()!, hi = ends.max()!
                let first = runs.day.photoIDs[lo], last = runs.day.photoIDs[hi]
                items.append(.init(title: String(localized: "고른 사진까지 \(String(describing: hi - lo + 1))장을 새 묶음으로")) { startNewRun(from: first, to: last, runs: runs) })
            }
            // At a block's edge, the block beside it and this one become one (once on the gap's line).
            if photos.first == id, run > 0, !runs.runs[run - 1].photoIDs.isEmpty,
               !(runs.runs[run - 1].photoIDs + photos).contains(where: store.isPlacedInOtherDay) {
                items.append(.init(title: String(localized: "앞 묶음과 합치기")) { mergeRuns(at: run - 1, runs: runs) })
            }
            if photos.last == id, run + 1 < runs.runs.count, !photos.isEmpty,
               !(photos + runs.runs[run + 1].photoIDs).contains(where: store.isPlacedInOtherDay) {
                items.append(.init(title: String(localized: "뒤 묶음과 합치기")) { mergeRuns(at: run, runs: runs) })
            }
            if let owner {
                if let cell = recordCells.first(where: { $0.id == owner }), cell.coverPhotoID != id {
                    items.append(.init(title: String(localized: "대표 사진으로")) {
                        runEdit(String(localized: "대표 사진")) { notebook in
                            guard var changed = notebook.cells.first(where: { $0.id == owner }) else { return }
                            changed.coverPhotoID = id; try notebook.update(changed)
                        }
                    })
                }
                items.append(.init(title: String(localized: "묶음 풀기")) { runEdit(String(localized: "묶음 풀기")) { try $0.unmakeRun(cellID: owner, times: runs.day.times) } })
            }
            if let split = cut?(id) { items.append(.init(title: String(localized: "여기서 이동 나누기"), action: split)) }
            return items
        }
    }
    /// The row showing each of the itinerary's photos.
    private func rowOfPhoto(_ rows: [RecallReadingRow]) -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        for (index, row) in rows.enumerated() {
            for event in row.events { if case .photos(let photos, _) = event.content { for photo in photos { result[photo.id] = index } } }
        }
        return result
    }
    private typealias DayHops = RecallHopPlacement.Result<RecallHop>
    /// 여기서 이동 나누기 for a photo of a move's block, where it can cut the move there.
    private typealias MoveCut = (UUID) -> (() -> Void)?
    /// Hops between photo groups, each in front of the group it leads to: one line where the owner sees
    /// and fixes the hop's mode. Those the directions draw, and also those they leave out (a long gap,
    /// an uncertain position, a taxi leg, a jump too fast for roads), so every hop's mode can be chosen.
    /// While the trip's hops are still getting ready, the day's moves stand in as open hops, so the lines
    /// are there all the same. Each run also names the row of the photo group the hops leave from. A route
    /// the owner drew where no hop stands (`RecallDrawnRoute.unclaimed`) is a hop line too.
    private func hopsBefore(_ rows: [RecallReadingRow]) -> DayHops {
        let directions = store.appleRecallDirections
        guard !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis else { return .init() }
        // A group the owner moved here from another day stands outside the day's own time: no hop joins it.
        // Each run of photos is a group here, so the pieces of a group an owner's block cut each have
        // their hops; an owner's block that took in several groups also shows the hops made inside it.
        let groups = rows.enumerated().filter { $0.element.firstPhotoID != nil && day.contains($0.element.start) }
            .map { (index: $0.offset, start: $0.element.start, end: $0.element.end) }
        // A day with no photo group places no hop.
        guard let earliest = groups.lazy.map({ min($0.start, $0.end) }).min() else { return .init() }
        // With the plan not ready for this analysis, every hop is an open one.
        let planned = directions.plan.flatMap { plan in
            plan.tripID == workspace.revision.trip.id && plan.analysisID == analysis.id ? plan.requests : nil
        } ?? []
        // Only the hops `place` can take: those that start before the day ends, and either end after it
        // starts or leave no earlier than the slack before one of its groups. The trip's other hops
        // would only be filtered out again once per group.
        let floor = earliest.addingTimeInterval(-RecallHopPlacement.slack), dayStart = day.interval.start, dayEnd = day.interval.end
        let moves = (planned.map(RecallHop.planned) + openHops(analysis: analysis, planned: Set(planned.map(\.movementID))))
            .filter { $0.start < dayEnd && ($0.end > dayStart || $0.start >= floor) }
        // A route the owner drew where no hop's line speaks for it (none found a move there) has a line of its own.
        let drawn = RecallDrawnRoute.unclaimed(store.ownerRouteLines, hops: moves.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) },
                                               day: day.interval).map(RecallHop.drawn)
        let hops = moves + drawn
        let spans = Set(rows.indices.filter { rows[$0].events.first?.owner != nil })
        return RecallHopPlacement.place(hops, groups: groups, day: day.interval, spans: spans, id: \.id, start: \.start, end: \.end)
    }
    /// Which rows sit one step in under a move's line or a place's heading. A move holds the photo groups
    /// of the day's own time taken wholly inside it; flights the owner chose that meet hold those taken
    /// anywhere in the one flight the map draws for them, and a ride the app joined (`RecallItineraryGroups.rides`)
    /// or a run the owner joined (`RecallItineraryGroups.ownerRuns`) those taken in its time. Also the day's
    /// rides and the owner's runs, which every line of the day reads (`joinedRun`), and the day's legs and rows
    /// as the rides read them, for the owner's 합치기 and 나누기.
    private func itineraryGroups(_ rows: [RecallReadingRow], hops: DayHops, places: [Int: [RecallPlaceItem]])
        -> (layout: RecallItineraryGroups.Layout, rides: [RecallMoveRun], legs: [RecallItineraryGroups.Leg], reading: [RecallItineraryGroups.Row]) {
        let reading = rows.enumerated().map { index, row in
            let context: RecallPhotoEpisodeContext? = if case .photos(_, let episode)? = row.events.first?.content { episode?.context } else { nil }
            let sits = RecallItineraryGroups.sits(hasPhotos: row.firstPhotoID != nil, inDay: day.contains(row.start), context: context)
            return RecallItineraryGroups.Row(start: row.start, end: row.end, isPhotos: sits, isZoneChange: row.events.first?.isTimeZoneTransition == true,
                // An area (`areaChapter`) is a place of its own only outside a move.
                isOwnerBlock: row.events.first?.owner != nil, place: row.placeID, heading: row.placeHeading != nil,
                // Only the owner's own 위치 can end a place; a suggested airport stands in it.
                title: row.airport?.displayName ?? row.placeHeading, stops: (places[index] ?? []).compactMap { if case .stop(let stop) = $0 { stop.name } else { nil } },
                isArea: row.placeID?.hasPrefix("area:") == true, isAirport: row.placeID?.hasPrefix(RecallAirportChapter.placePrefix) == true,
                namedAtStart: (places[index] ?? []).contains { if case .stop(let stop) = $0 { RecallItineraryBlocks.namesBlock(stopAt: stop.time, blockStart: row.start) } else { false } },
                isLandmark: landmarkVisit(of: row) != nil)
        }
        let directions = store.appleRecallDirections
        // The joined flights are not observed; they change only with `hopRevision`, which is, so reading it
        // here redraws the grouping when the owner joins or parts flights.
        _ = directions.hopRevision
        // Each hop leaves its own group, also one that joined a run leaving a later group; with whether it
        // is a stay, a flight or a leg of joined flights, read once for both the rides and the grouping.
        let placed = (hops.before.flatMap { index, run in run.placed.map { (hop: $0.hop, before: Optional(index), from: $0.from) } }
            + (hops.after?.placed ?? []).map { (hop: $0.hop, before: nil, from: $0.from) })
            .map { hop, before, from in
                (hop: hop, before: before, from: from, stays: stays(hop), flies: flies(hop), flight: directions.joinedFlight(over: hop.start, hop.end))
            }
        // A route the owner drew where the app found no move is never a leg of a ride or of a run the owner joined.
        let legs = placed.filter { $0.hop.drawnRoute == nil }.map { leg in
            RecallItineraryGroups.Leg(start: leg.hop.start, end: leg.hop.end, before: leg.before, from: leg.from, moves: !leg.stays,
                                      flies: leg.flies || leg.flight != nil, owner: ownerChoice(leg.hop),
                                      departs: leg.hop.ends?.departs, arrives: leg.hop.ends?.arrives)
        }
        // The owner's joins and cuts, newest last, over a route drawn in one mode across several moves.
        let routes = store.ownerRouteJoinSpans.enumerated().map { RecallItineraryGroups.Say(span: $1, joins: true, order: Int.min + $0, least: 2) }
        let says = routes + store.moveJoinSpans.enumerated().map { RecallItineraryGroups.Say(span: $1.span, joins: $1.join.kind == .join, order: $0, widens: $1.join.takesPhotos == true) }
        let owned = RecallItineraryGroups.ownerRuns(legs: legs, says: says)
        let ownerRuns = owned.runs.map { run in
            var line = RecallMoveRun(ride: run.span, kind: .owner)
            line.widensStart = run.widensStart; line.widensEnd = run.widensEnd
            return line
        }
        let rides = ownerRuns + RecallItineraryGroups.rides(legs: legs, rows: reading, joins: owned.runs.map(\.span) + placed.compactMap { leg in
            // A stage the owner saved is the owner's own cut of a move: the app never joins it.
            guard let request = leg.hop.request, request.stageID != nil else { return nil }
            return DateInterval(start: request.start, end: max(request.start, request.end))
        }, apart: owned.apart, stops: dayVisits).map { RecallMoveRun(ride: $0) }
        let layout = RecallItineraryGroups.layout(rows: reading, hops: placed.map { leg in
            let hop = leg.hop
            let run = joinedRun(of: hop, rides: rides)
            // A run of flights is led by its first flight: its line stands for the run. A ride's earliest leg leads it.
            let leads: Bool = if case .planned(let request) = hop, let first = run?.flight?.firstRequestID { request.id == first } else { false }
            return RecallItineraryGroups.Hop(key: key(hop), start: hop.start, end: hop.end, before: leg.before, from: leg.from,
                reach: run?.span, leads: leads, holds: run != nil || !leg.stays,
                flies: run?.kind == .flights || leg.flies, rides: run?.kind == .ride || (run?.kind == .owner && run?.widensStart == false),
                takesAfter: run?.kind == .owner && run?.widensEnd == true)
        })
        return (layout, rides, legs, reading)
    }
    /// The stays the analysis found in the day's time: two lines with one between them are never joined.
    private var dayVisits: [DateInterval] {
        (workspace.analysis?.visits ?? []).compactMap { visit in
            visit.start < day.interval.end && visit.end > day.interval.start ? DateInterval(start: visit.start, end: max(visit.start, visit.end)) : nil
        }
    }
    /// The run a hop's line stands for (`joinedRun(over:)`); none for a route the owner drew where the app
    /// found no move.
    private func joinedRun(of hop: RecallHop, rides: [RecallMoveRun]) -> RecallMoveRun? {
        hop.drawnRoute == nil ? joinedRun(over: hop.start, hop.end, rides: rides) : nil
    }
    /// The run a hop is a leg of, whose one line stands for it: a run the owner joined or a ride of the day
    /// (`rides`, from `itineraryGroups`), else flights the owner chose that meet (`AppleRecallDirections.joinedFlight`).
    private func joinedRun(over start: Date, _ end: Date, rides: [RecallMoveRun]) -> RecallMoveRun? {
        if let run = rides.first(where: { RecallItineraryGroups.run(over: start, end, in: [$0.span]) != nil }) { return run }
        return store.appleRecallDirections.joinedFlight(over: start, end).map(RecallMoveRun.init(flight:))
    }
    /// The owner's choice of how a hop was travelled, in a word equal for equal choices: its mode, with the
    /// name of a 기타 one. Nil when the owner chose none.
    private func ownerChoice(_ hop: RecallHop) -> String? {
        guard let mode = store.ownerHopMode(movementID: hop.movementID, request: hop.request) else { return nil }
        guard mode == .unknown else { return mode.rawValue }
        return mode.rawValue + ":" + (store.ownerHopName(movementID: hop.movementID, request: hop.request) ?? "")
    }
    /// Whether a hop the app joined is a stay between two places, not a move (`RecallItineraryGroups.stays`):
    /// its straight distance end to end over its time, unless it is a flight or the owner chose its mode or route.
    private func stays(_ hop: RecallHop) -> Bool {
        let seconds = hop.end.timeIntervalSince(hop.start)
        // A route the owner drew is a move the owner made.
        guard hop.drawnRoute == nil, seconds > RecallItineraryGroups.stayLeastSeconds else { return false }
        let directions = store.appleRecallDirections
        let meters: Double, owner: Bool, between: Int, mode: TravelMode?
        switch hop {
        case .planned(let request):
            meters = request.points.first.flatMap { first in request.points.last.map { GeoMath.distance(first.coordinate, $0.coordinate) } } ?? 0
            owner = request.humanSelectedMode || request.stageID != nil
                || directions.modeOverrides[request.id] != nil || directions.savingMode(request.id) != nil
            // The positions the move itself holds between its ends, not the waypoints its route asks for.
            let positions = workspace.analysis?.movements.first { $0.id == request.movementID }?.pointIDs.count ?? request.points.count
            between = max(0, positions - 2)
            mode = request.mode
        case .open(let movement, let distance, _, _):
            meters = distance
            owner = store.hopModeSaves.saving(movement.id) != nil || store.hopModeHistory(movementID: movement.id)?.current != nil
            between = max(0, movement.pointIDs.count - 2)
            mode = nil
        case .drawn: return false
        }
        guard !owner, between == 0 else { return false }
        return !flies(hop) && store.ownerRoute(covering: hop.start, end: hop.end) == nil
            && RecallItineraryGroups.stays(meters: meters, seconds: seconds, owner: false, flight: false, between: between, mode: mode)
    }
    /// Whether a hop is a flight: planned or drawn as one, or one the map draws as a flight.
    private func flies(_ hop: RecallHop) -> Bool {
        if case .planned(let request) = hop, request.mode == .flight { return true }
        if let route = hop.drawnRoute { return route.mode == .flight }
        guard let movementID = hop.movementID else { return false }
        if store.appleRecallDirections.plan?.flying.contains(movementID) == true { return true }
        return store.drawnHop(movementID: movementID, start: hop.start, end: hop.end)?.mode == .flight
    }
    /// This trip's moves that can be drawn by hand: those the analysis holds with two positions or more.
    private var stageableMovementIDs: Set<UUID> {
        guard !workspace.isHistorical, let analysis = workspace.analysis else { return [] }
        return Set(analysis.movements.lazy.filter { $0.pointIDs.count >= 2 }.map(\.id))
    }
    /// The name of the place a photo-group row shows: its place or station, its airport, the place the
    /// owner linked, or the area its photos were taken in. Nil while nothing names it.
    private func placeTitle(_ row: RecallReadingRow) -> String? {
        guard let event = row.events.first, case .photos(let photos, let episode) = event.content else { return nil }
        if let place = event.placeChapter { return place.title }
        if let at = airport(for: event) { return at.displayName }
        switch episode?.kind {
        // A move's context names its mode, not a place: its photos are named by their area, as nearby photos are.
        case .context: return episode?.context?.placeTitle ?? store.areaNames.name(at: groupCoordinate(photos))
        case .humanPlace: return episode?.placeName
        case .nearbyPhotos: return store.areaNames.name(at: groupCoordinate(photos))
        case .unlocated, nil: return RecallStageText.inTheAirTitle(episode: episode?.kind, photoIDs: photos.map(\.id), onFlightPath: store.flightPathPhotoIDs)
        }
    }
    /// The own (local) name of the place `placeTitle` names for a group of photos, read after it where it
    /// is another name: a landmark's, an airport's or the photos' area's, as the place store has it. A name
    /// the owner gave or reviewed, a station's, and photos no place names have none. `at` is the
    /// event's airport (`airport(for:)`).
    private func placeOriginal(_ event: RecallEvent, at: AirportPlace?) -> String? {
        guard case .photos(let photos, let episode) = event.content else { return nil }
        if let place = event.placeChapter { return store.landmarkVisit(for: episode?.context)?.names.original(beside: place.title) }
        if let at { return at.originalName }
        switch episode?.kind {
        case .context where episode?.context?.placeTitle != nil: return nil
        case .context, .nearbyPhotos: return store.areaNames.original(at: groupCoordinate(photos))
        case .humanPlace, .unlocated, nil: return nil
        }
    }
    private func showGroupOnMap(_ event: RecallEvent) { showSpanOnMap(start: event.start, end: event.end, highlight: false) }
    /// Shows a stretch of this day on the day map; a day other than the selected one becomes the
    /// selected one first, so the map shows that day.
    private func showSpanOnMap(start: Date, end: Date, highlight: Bool) {
        if !isSelectedDay { selectDay?() }
        store.showSpanOnMap(start: start, end: end, highlight: highlight)
    }
    /// This day's moves the directions leave out that still cover ground (over 100 m end to end) and that
    /// a saved mode would put on the map (`RecallRoadRoutingPlan.drawnChoices`, the plan's own rules).
    /// A move with saved stages has its stages' rows instead, one the owner dismissed stays out, and one
    /// no saved mode would draw has no row: a move kept as its own recorded track (one with more than
    /// 129 waypoints or 2,000 positions), a nearby hop, one without two usable positions. Choosing there
    /// would change nothing on the map.
    private func openHops(analysis: TripAnalysis, planned: Set<UUID>) -> [RecallHop] {
        let partitioned = Set(store.recallRoutePartitions.map { $0.revision.movementID })
        let reviews = store.itineraryReviews(analysisID: analysis.id)
        let all = store.snapshot?.trips.reviews ?? []
        // Worked out again only when the moves, the plan or the saved choices changed.
        let key = RecallDayCache.HopsKey(day: day.id, revisionID: workspace.revision.id, analysisID: analysis.id, planned: planned,
            partitioned: partitioned, reviews: all.count, lastReview: all.last?.id)
        if let cached = cache.openHops, cached.key == key { return cached.value }
        let value = openHops(analysis: analysis, planned: planned, partitioned: partitioned, reviews: reviews)
        cache.openHops = (key, value)
        return value
    }
    private func openHops(analysis: TripAnalysis, planned: Set<UUID>, partitioned: Set<UUID>, reviews: [UUID: [TripReviewRevision]]) -> [RecallHop] {
        let candidates = analysis.movements.filter { movement in
            movement.pointIDs.count >= 2 && day.overlaps(start: movement.start, end: movement.end) && movement.end > movement.start &&
                !planned.contains(movement.id) && !partitioned.contains(movement.id) && reviews[movement.id]?.last?.decision != .dismissed
        }
        guard !candidates.isEmpty else { return [] }
        let wanted = Set(candidates.flatMap(\.pointIDs))
        let points = Dictionary(workspace.observations.lazy.filter { wanted.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return candidates.compactMap { movement in
            guard let first = points[movement.pointIDs[0]]?.coordinate, let last = points[movement.pointIDs[movement.pointIDs.count - 1]]?.coordinate else { return nil }
            let meters = GeoMath.distance(first, last)
            guard meters > 100 else { return nil }
            let drawn = RecallRoadRoutingPlan.drawnChoices(for: movement, points: movement.pointIDs.compactMap { points[$0] },
                choices: AppleRecallDirections.choices)
            return drawn.isEmpty ? nil : .open(movement, meters: meters, drawn: drawn, ends: (first, last))
        }
    }
    /// One row of the day: a time zone change, or a run of photos (`run`, its place among the day's runs)
    /// with its time, place and photos; an owner's block also shows its title and text above its photos.
    /// `titled`: the photos' own line (place and span) shows; not where the block's header says it.
    /// The zone row `index` of a move reads in when the move's clock changes on the way (a flight landing):
    /// the one it reaches, for the rows that would otherwise run backwards against the change after them
    /// (`RecallItineraryGroups.arrivalZoneStart`); photos taken before take-off keep their own time and date.
    /// Nil elsewhere.
    private func arrivalZone(_ block: RecallItineraryBlocks.Block?, index: Int, _ c: RecallDayPieces) -> String? {
        guard let block, block.kind == .move, index < block.rows.upperBound,
              let change = c.rows[block.rows.upperBound].events.first, change.isTimeZoneTransition else { return nil }
        let arrivalID = day.timeZoneID(at: change.start, fallback: zone)
        guard let arrival = TimeZone(identifier: arrivalID) else { return nil }
        func wall(_ date: Date, _ zone: TimeZone?) -> Date { date.addingTimeInterval(TimeInterval((zone ?? arrival).secondsFromGMT(for: date))) }
        let rows = c.rows[block.rows.lowerBound..<block.rows.upperBound]
        let own = rows.map { row in
            let zone = TimeZone(identifier: day.timeZoneID(at: row.start, fallback: self.zone))
            return (start: wall(max(row.start, day.interval.start), zone), end: wall(row.end, zone))
        }
        let shifted = rows.map { (start: wall(max($0.start, day.interval.start), arrival), end: wall($0.end, arrival)) }
        let first = RecallItineraryGroups.arrivalZoneStart(own: own, arrival: shifted, change: wall(change.start, arrival))
        return index - block.rows.lowerBound >= first ? arrivalID : nil
    }
    /// `zoneID`: the zone its photos' times read in, when not their own (`arrivalZone`); `inArea`: no
    /// heading names its place (photos taken on the way), so its own line names their area; `inMove`: it
    /// sits in a move's block, so its line names no area around it (`RecallItineraryLook.galleryName`).
    @ViewBuilder private func eventRow(_ event: RecallEvent, run: Int?, runs: RecallDayRuns, blocks: RecallDayBlocks,
                                       gaps: RecallDayGaps, zoneID: String? = nil, inArea: Bool = false, inMove: Bool = false, titled: Bool = true,
                                       cut: MoveCut? = nil) -> some View {
        // Photos the owner moved here from another day keep their own time, which this day cannot show.
        let movedHere = event.isPhotos && !day.contains(event.start)
        let shown = max(event.start, day.interval.start)
        let eventZone = event.isPhotos ? zoneID ?? day.timeZoneID(at: event.start, fallback: zone) : day.timeZoneID(at: event.start, fallback: zone)
        let time = Text(movedHere ? "—" : RecallText.time(shown, zoneID: eventZone))
            .font(ArchiveFont.callout).monospacedDigit().frame(width: 42, alignment: .leading)
            .foregroundStyle(ArchiveTheme.supportingText).padding(.top, 2)
        HStack(alignment: .top, spacing: 12) {
            if movedHere {
                time.help("다른 날에서 옮긴 사진 · 촬영 시각 불확실")
            } else if case .photos(let photos, _) = event.content, !workspace.isHistorical {
                // 시간 바꾸기 for the whole group: every photo moves by the same amount.
                let key = photos.first?.id
                InlineTimeText(text: RecallText.time(shown, zoneID: eventZone), time: shown, zoneID: eventZone,
                    editing: Binding(get: { key != nil && editingGroupTime == key }, set: { editingGroupTime = $0 ? key : nil }),
                    help: photos.count > 1 ? String(localized: "클릭해 이 묶음 \(String(describing: photos.count))장의 시간을 함께 바꾸기") : String(localized: "클릭해 시간 바꾸기")) { typed in
                    store.shiftCaptureTimes(of: photos.map(\.id), from: shown, to: typed, undoManager: undoManager)
                }
                .font(ArchiveFont.callout).monospacedDigit().frame(minWidth: 42, alignment: .leading)
                .foregroundStyle(ArchiveTheme.supportingText).padding(.top, 2)
            } else { time }
            Image(systemName: event.symbol).font(ArchiveFont.title3).foregroundStyle(event.isPhotos ? RecallMapStyle.color(day: day.number) : .teal).frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                if let owner = event.owner, let run { runText(owner, run: run, runs: runs, blocks: blocks) }
                eventContent(event, run: run, runs: runs, gaps: gaps, zoneID: event.isPhotos ? zoneID : nil, inArea: inArea, inMove: inMove, titled: titled, cut: cut)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func eventContent(_ event: RecallEvent, run: Int?, runs: RecallDayRuns, gaps: RecallDayGaps, zoneID: String?, inArea: Bool, inMove: Bool,
                                           titled: Bool, cut: MoveCut?) -> some View {
        switch event.content {
        case .timeZone(let transition):
            let from = TimeZone(identifier: transition.fromTimeZoneID), to = TimeZone(identifier: transition.toTimeZoneID)
            let shift = from.flatMap { from in to.map { RecallZoneName.shift(seconds: $0.secondsFromGMT(for: transition.time) - from.secondsFromGMT(for: transition.time)) } }
            VStack(alignment: .leading, spacing: 5) {
                Text("시간대 이동 · \(RecallZoneName.city(transition.fromTimeZoneID, at: transition.time)) → \(RecallZoneName.city(transition.toTimeZoneID, at: transition.time))\(shift.map { " (\($0))" } ?? "")")
                    .font(ArchiveFont.callout)
                let before = RecallText.date(transition.time, zoneID: transition.fromTimeZoneID)
                let after = RecallText.date(transition.time, zoneID: transition.toTimeZoneID)
                Text("\(before) \(RecallText.time(transition.time, zoneID: transition.fromTimeZoneID)) → \(after) \(RecallText.time(transition.time, zoneID: transition.toTimeZoneID))")
                    .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
            }
            .help("\(transition.fromTimeZoneID) → \(transition.toTimeZoneID) · 새 시간대 첫 위치 기록 시각 · 경계 통과 시각 미확인")
        case .photos(let photos, let episode):
            photoGroup(event, photos: photos, episode: episode, run: run, runs: runs, gaps: gaps, zoneID: zoneID, inArea: inArea, inMove: inMove, titled: titled, cut: cut)
        }
    }
    /// One run of photos, with its place or area name and placement notices. Its photos can be picked
    /// (⌘-click, or ⇧-click for a range) and dragged, or moved with 일정에서 옮기기, into any gap of the
    /// itinerary, those between its own photos too.
    @ViewBuilder private func photoGroup(_ event: RecallEvent, photos: [TripPhotoMoment], episode: RecallPhotoEpisode?, run: Int?, runs: RecallDayRuns,
                                         gaps: RecallDayGaps, zoneID: String?, inArea: Bool, inMove: Bool, titled: Bool, cut: MoveCut?) -> some View {
        if let context = episode?.context, context.basis == .ticketFlight, context.mode == .flight,
           let flight = store.ticketFlights.first(where: { $0.ticket.readingID(5) == context.id }) {
            // The photos taken aboard were taken during the flight, a move.
            flightRow(flight, event: event) { photoGallery(event, photos: photos, episode: episode, run: run, runs: runs, gaps: gaps, inMove: true) }
        } else {
            photoGallery(event, photos: photos, episode: episode, run: run, runs: runs, gaps: gaps, zoneID: zoneID, inArea: inArea, inMove: inMove, titled: titled, cut: cut)
        }
    }
    /// A flight a boarding pass shows, as one move between its two airports: when it left and came down,
    /// how far, the map's inferred line, and the photos taken aboard under it.
    private func flightRow(_ flight: PhotoFixFusion.TicketPhases, event: RecallEvent, photos: @escaping () -> some View) -> some View {
        let ticket = flight.ticket, zoneID = day.timeZoneID(at: flight.tookOff, fallback: zone)
        func name(_ code: String) -> String { store.recallAirportCatalog?.airport(iata: code)?.displayName ?? code }
        let places = "\(name(ticket.originCode)) → \(name(ticket.destinationCode))"
        // Each end in its own airport's local time; the home zone's beside the arrival when it differs.
        let arrivalZone = LocationTimeZone.identifier(near: ticket.destination) ?? day.timeZoneID(at: flight.landed, fallback: zone)
        let times = RecallHopCaption.times(flight.tookOff, flight.landed, zoneID: zoneID, endZoneID: arrivalZone)
            + (RecallText.homeTime(flight.landed, zoneID: arrivalZone, home: workspace.revision.trip.timeZoneID).map { " (" + $0 + ")" } ?? "")
        let distance = PlannedRouteText.distance(GeoMath.distance(ticket.origin, ticket.destination))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    Text(times + " · ").fixedSize()
                    Text(places).lineLimit(1).truncationMode(.tail)
                    Text(" · " + distance).fixedSize()
                }
                .font(ArchiveFont.headline).monospacedDigit()
                .contentShape(.rect)
                .onTapGesture { showGroupOnMap(event) }
                // The rail says the line is inferred; what it was inferred from is said here.
                .help(String(localized: "\(String(describing: RecallHopCaption.text(times: times, places: places, distance: distance))) · 클릭: 지도에서 보기")
                      + "\n" + String(localized: "비행 · 지도에 추정 선 · 탑승권의 출발 시각과 사진 장면(공항, 기내)으로 추정"))
                Spacer(minLength: 8)
                if !workspace.isHistorical {
                    Button("비행이 아니에요") { store.setDayUnusedMode(.flight, unused: true, on: day, undoManager: undoManager) }
                        .buttonStyle(.link).font(ArchiveFont.caption)
                        .help("탑승권에서 읽은 이 비행을 지도와 일정에서 거둡니다. 이날은 비행 없음으로 저장되고, ⌘Z로 되돌립니다.")
                }
            }
            // The photos taken aboard always show under the flight, in its block; its rail says the line is inferred.
            photos().padding(.top, 2)
        }
        .modifier(RecallBlockBox(piece: .whole, key: nil, store: store, kind: .move, look: { .inferred }))
    }
    private func photoGallery(_ event: RecallEvent, photos: [TripPhotoMoment], episode: RecallPhotoEpisode?, run: Int?, runs: RecallDayRuns,
                              gaps: RecallDayGaps, zoneID: String? = nil, inArea: Bool = false, inMove: Bool = false, titled: Bool = true,
                              cut: MoveCut? = nil) -> some View {
        let editable = !workspace.isHistorical
        let payload: ((UUID) -> String)? = editable ? { id in dragPayload(id) } : nil
        let picking = RecallItineraryPhotoPicking(photos: photos, enabled: editable, store: store)
        return RecallPhotoGallery(photos: photos, store: store, zone: zoneID ?? day.timeZoneID(at: event.start, fallback: zone), isHistorical: workspace.isHistorical,
                                  episode: episode, showsPlaceHeading: event.placeChapter != nil || (!inArea && areaChapter(event) != nil), inMove: inMove,
                                  showSpan: { showGroupOnMap(event) },
                                  dragPayload: payload, showsPicked: editable, showsTimeRange: day.contains(event.start), showsTitle: titled,
                                  runOptions: run.flatMap { runOptions(run: $0, runs: runs, cut: cut) },
                                  gapBefore: gaps.inner.isEmpty ? nil : { gaps.inner[$0] }, land: { land($0, $1, runs: runs) },
                                  startMove: editable ? { store.startItineraryMove($0, on: day) } : nil) { moment in
            let keys = NSEvent.modifierFlags
            let newRun = store.itinerary.newRun
            // While a new block's photos are chosen, ⇧-click moves the range's end on its day and picks
            // nothing elsewhere: the picks are not marked meanwhile.
            if editable, newRun.isActive, keys.contains(.shift) || keys.contains(.command) {
                if keys.contains(.shift), newRun.dayID == day.id { newRun.extend(to: moment.id) }
            }
            else if editable, keys.contains(.shift) { store.itinerary.pickRange(to: moment.id, in: runs.day.photoIDs) }
            else if editable, keys.contains(.command) { store.itinerary.togglePick(moment.id) }
            selectPhoto(moment.id)
        }
        .modifier(picking)
    }
    /// The day's groups and time zone changes. Grouping is worked out again only when what it reads
    /// changed; typing in the day's record, or any other redraw, reuses the last result.
    private func events() -> (items: [RecallEvent], warning: String?) {
        let hidden = store.hiddenOffRoutePhotoIDs
        let shown = store.itineraryPhotos(of: day, in: workspace).filter { !hidden.contains($0.id) }.sorted {
            $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture)
        }
        let reviews = store.snapshot?.trips.reviews ?? []
        // A recorded position the app moved (PhotoFixFusion) groups at its estimate. The map may stand
        // the same photo on the drawn line near it (RecallEstimateOnLine); a group of places is wider than that.
        // A photo with no recorded position groups where the app placed it from the photos before and after,
        // with them (`RecallPhotoEpisodes.groups(placed:)`).
        let placed = shown.reduce(into: [UUID: GeoCoordinate]()) { placed, moment in
            if let shown = store.shownCoordinate(of: moment) ?? neighbourPlacement(of: moment), shown != moment.coordinate { placed[moment.id] = shown }
        }
        let key = RecallDayCache.EventsKey(day: day, revisionID: workspace.revision.id, analysisID: workspace.analysis?.id,
            stale: workspace.isAnalysisStale, shown: shown, placed: placed, reviews: reviews.count, lastReview: reviews.last?.id,
            map: store.recallReviewedMapSignature, changed: store.snapshot?.changedPhotoIDs ?? [], landmarks: store.recallLandmarkVisits?.id,
            flights: store.ticketFlights)
        if let cached = cache.events, cached.key == key { return cached.value }
        let value = groupedEvents(shown, placed: placed)
        cache.events = (key, value)
        return value
    }
    /// Where a group of photos is, for its area's name: its first recorded position, else the first one placed
    /// from the photos before and after.
    private func groupCoordinate(_ photos: [TripPhotoMoment]) -> GeoCoordinate? {
        photos.lazy.compactMap(store.shownCoordinate).first ?? photos.lazy.compactMap(neighbourPlacement).first
    }
    /// Where the app placed a photo with no recorded position from the photos before and after it; nil on a
    /// flight's line (its ticket's groups hold it) and for one it could not place.
    private func neighbourPlacement(of moment: TripPhotoMoment) -> GeoCoordinate? {
        guard moment.coordinate == nil, moment.manualAnchor == nil, !store.impossiblePhotoIDs.contains(moment.id),
              !store.flightPathPhotoIDs.contains(moment.id) else { return nil }
        return store.photoEstimates[moment.id]
    }
    private func groupedEvents(_ shown: [TripPhotoMoment], placed: [UUID: GeoCoordinate]) -> (items: [RecallEvent], warning: String?) {
        // Photos the owner moved here from another day stand apart, before or after the day's own by
        // their time, grouped among themselves.
        let photos = shown.filter { $0.time.map(day.contains) == true }
        let movedHere = shown.filter { $0.time.map(day.contains) == false }
        var result: [RecallEvent] = []
        result += day.transitions.compactMap { transition in
            transition.observationIDs.first.map { RecallEvent(sourceID: $0, start: transition.time, end: transition.time, content: .timeZone(transition)) }
        }
        var warning: String?
        do {
            var contexts = try RecallPhotoEpisodeContext.sources(in: workspace, reviews: store.snapshot?.trips.reviews ?? [], reviewedMap: store.recallMapState,
                                                                 landmarks: store.recallLandmarkVisits)
            // A ticket's flight: the airport it left, the flight, the airport it came down at, each its own group.
            if !store.ticketFlights.isEmpty {
                let catalog = store.recallAirportCatalog
                let times = Dictionary(photos.compactMap { photo in photo.time.map { (photo.id, $0) } }, uniquingKeysWith: { first, _ in first })
                contexts += RecallPhotoEpisodeContext.ticketFlights(store.ticketFlights, times: times) { code in
                    catalog?.airport(iata: code)?.displayName ?? code
                }
            }
            // Grouped at the places the map shows; each group still holds the photos as recorded.
            let original = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let grouped = photos.map { moment in
                placed[moment.id].map { TripPhotoMoment(photoID: moment.photoID, time: moment.time, coordinate: $0, locationBasis: moment.locationBasis,
                    clockRevisionID: moment.clockRevisionID, locationRevisionID: moment.locationRevisionID, manualAnchor: moment.manualAnchor) } ?? moment
            }
            let fromNeighbours = Set(photos.filter { $0.coordinate == nil && placed[$0.id] != nil }.map(\.id))
            let episodes = try RecallPhotoEpisodes.groups(
                grouped, timeZoneID: workspace.revision.trip.timeZoneID, contexts: contexts, days: [day], placed: fromNeighbours)
            result += episodes.map { episode in .photographs(episode.photos.map { original[$0.id] ?? $0 }, episode: episode) }
            if !movedHere.isEmpty {
                result += try RecallPhotoEpisodes.groups(movedHere, timeZoneID: workspace.revision.trip.timeZoneID).map { .photographs($0.photos, episode: $0) }
            }
        } catch {
            // Keep every photograph reachable even if grouping cannot be validated.
            result += (photos + movedHere).map { .photographs([$0]) }
            warning = String(localized: "위치별 묶음을 만들지 못해 사진을 한 장씩 표시합니다. \(String(describing: error.localizedDescription))")
        }
        return (result.sorted(by: RecallEvent.inDayOrder), warning)
    }
}

/// A time zone as the owner reads it: its main city in Korean where Foundation names one ("파리"),
/// otherwise its offset from UTC at that moment.
@MainActor enum RecallZoneName {
    private static let cityFormatter: DateFormatter = {
        let formatter = DateFormatter(); formatter.locale = AppLanguage.locale; formatter.dateFormat = "VVV"
        return formatter
    }()
    private static func city(_ zone: TimeZone, at date: Date) -> String? {
        cityFormatter.timeZone = zone
        let city = cityFormatter.string(from: date)
        cityFormatter.timeZone = TimeZone(identifier: "UTC")
        // Foundation answers a zone with no city (UTC, Etc/GMT+3) with its word for an unknown place.
        let unknown = cityFormatter.string(from: date)
        return city.isEmpty || city == unknown || city.contains("/") ? nil : city
    }
    static func offset(seconds: Int) -> String {
        guard seconds != 0 else { return "UTC" }
        let minutes = abs(seconds) / 60
        return "UTC" + (seconds < 0 ? "−" : "+") + String(minutes / 60) + (minutes % 60 == 0 ? "" : String(format: ":%02d", minutes % 60))
    }
    static func city(_ identifier: String, at date: Date) -> String {
        guard let zone = TimeZone(identifier: identifier) else { return identifier }
        return city(zone, at: date) ?? offset(seconds: zone.secondsFromGMT(for: date))
    }
    /// How far the clock moves going into the new zone: "−8시간", "+5시간 30분", "시차 없음".
    nonisolated static func shift(seconds: Int) -> String {
        let minutes = abs(seconds) / 60
        guard minutes > 0 else { return String(localized: "시차 없음") }
        let hours = minutes / 60, rest = minutes % 60
        return (seconds < 0 ? "−" : "+") + (hours > 0 ? String(localized: "\(String(describing: hours))시간") : "") + (hours > 0 && rest > 0 ? " " : "") + (rest > 0 ? String(localized: "\(String(describing: rest))분") : "")
    }
}

private struct RecallEvent: Identifiable {
    enum Content { case photos([TripPhotoMoment], RecallPhotoEpisode?), timeZone(TripTimeZoneTransition) }
    let sourceID: UUID
    var id: String {
        if case .timeZone(let transition) = content { return "zone:" + transition.id }
        return owner.map { "block:" + $0.uuidString } ?? sourceID.uuidString
    }
    let start: Date
    let end: Date
    let content: Content
    /// The owner's photo block these photos are, when they are one (see `JournalPhotoRuns`).
    var owner: UUID? = nil
    var isTimeZoneTransition: Bool {
        if case .timeZone = content { return true }
        return false
    }
    var isPhotos: Bool {
        if case .photos = content { return true }
        return false
    }
    var placeChapter: (id: String, title: String)? {
        guard case .photos(_, let episode) = content, let episode else { return nil }
        if let context = episode.context, context.basis == .reviewedVisit || context.basis == .stationVicinity || context.basis == .landmarkVisit {
            return (context.id.uuidString, context.shownTitle)
        }
        if let name = episode.placeName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (episode.id.uuidString, name)
        }
        return nil
    }
    var photoContextID: UUID? {
        if case .photos(_, let episode) = content { episode?.context?.id } else { nil }
    }
    var symbol: String {
        switch content {
        case .timeZone: "globe"
        case .photos(_, let episode): owner != nil ? "photo.stack" : episode?.context?.basis == .ticketFlight && episode?.context?.mode == .flight ? "airplane" : "photo"
        }
    }
    /// By time; a time zone change before photos taken at the same moment.
    static func inDayOrder(_ first: Self, _ second: Self) -> Bool {
        if first.start != second.start { return first.start < second.start }
        if first.isTimeZoneTransition != second.isTimeZoneTransition { return first.isTimeZoneTransition }
        return first.id < second.id
    }
    static func photographs(_ photos: [TripPhotoMoment], episode: RecallPhotoEpisode? = nil) -> Self {
        Self(sourceID: photos[0].id, start: photos[0].time!, end: photos.last!.time!, content: .photos(photos, episode))
    }
}

/// The pieces of a day's itinerary the lazy list has built. A plain object: writing it redraws nothing.
@MainActor private final class RecallBuiltPieces {
    var ids: Set<RecallRowSlot> = []
}

/// One piece of a day's lazily built itinerary (see `RecallRowSlot`): the row at `index`, or the day's end.
private struct RecallRowSlotItem: Identifiable {
    let id: RecallRowSlot
    let index: Int?
}
private struct RecallReadingRow: Identifiable {
    var events: [RecallEvent]
    let placeHeading: String?
    let airport: AirportPlace?
    /// The place the row is at, carried on from the row above while it continues that place.
    var placeID: String? = nil
    /// The own (local) name of the place the heading names, read after it where it is another name.
    var placeOriginal: String? = nil
    var id: String { events[0].id }
    var start: Date { events.map(\.start).min() ?? .distantPast }
    var end: Date { events.map(\.end).max() ?? .distantPast }
    /// The first photo of a photo-group row: the anchor a block inserted before this row goes in front of.
    var firstPhotoID: UUID? {
        guard case .photos(let photos, _) = events.first?.content else { return nil }
        return photos.first?.id
    }
    var photoCount: Int {
        events.reduce(0) { count, event in if case .photos(let photos, _) = event.content { count + photos.count } else { count } }
    }
    func contains(_ photoID: UUID) -> Bool {
        events.contains { if case .photos(let photos, _) = $0.content { photos.contains { $0.id == photoID } } else { false } }
    }
}

/// What a day of the itinerary works out from the trip, kept from one drawing to the next with what it
/// was worked out from. A plain object, so keeping it redraws nothing.
private final class RecallDayCache {
    struct EventsKey: Equatable {
        let day: TripRecallDay, revisionID: UUID, analysisID: UUID?, stale: Bool, shown: [TripPhotoMoment], placed: [UUID: GeoCoordinate]
        let reviews: Int, lastReview: UUID?, map: Int, changed: Set<UUID>, landmarks: UUID?, flights: [PhotoFixFusion.TicketPhases]
    }
    struct HopsKey: Equatable {
        let day: String, revisionID: UUID, analysisID: UUID, planned: Set<UUID>, partitioned: Set<UUID>, reviews: Int, lastReview: UUID?
    }
    var events: (key: EventsKey, value: (items: [RecallEvent], warning: String?))?
    var openHops: (key: HopsKey, value: [RecallHop])?
    struct BlocksKey: Equatable {
        let groups: RecallItineraryGroups.Layout, rows: [RecallItineraryBlocks.Row]
    }
    var blocks: (key: BlocksKey, value: RecallItineraryBlocks.Table)?
}

/// The owner's pieces of the day's record in the itinerary: where each stands in the record and how they
/// run between the itinerary's own groups, worked out once for all the places of the day.
private struct RecallDayBlocks {
    let layout: JournalItineraryLayout
    let index: [UUID: Int]
    init(cells: [JournalCell], layout: JournalItineraryLayout) {
        self.layout = layout
        index = Dictionary(cells.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }
}

/// The day's photo runs (`JournalPhotoRuns`) with what the blocks' edits read: the day's photos in
/// capture order, the app's groups of them and their times.
struct RecallDayRuns {
    let day: JournalPhotoDay
    let runs: [JournalPhotoRuns.Run]
    /// Each photo's place in `day.photoIDs`, worked out once for every run's 사진 옵션.
    let position: [UUID: Int]
    init(day: JournalPhotoDay, runs: [JournalPhotoRuns.Run]) {
        self.day = day; self.runs = runs
        position = Dictionary(day.photoIDs.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }
    /// Whether the line in front of `anchor` (the day's end without one) names its buttons at rest: the
    /// day's opening line, and the lines on either side of the run holding `selected`, the one in front of
    /// the run's first photo and the one after its last (in front of the next run, or at the day's end). The
    /// extra line a day opening with something other than photos has at its very start (`strip`) is not one
    /// of them, nor is a line in front of a photo this day does not hold.
    func namesButtons(before anchor: UUID?, strip: String?, selected: UUID?) -> Bool {
        let ids = day.photoIDs
        if let anchor, position[anchor] == nil { return false }
        if (anchor.flatMap { position[$0] } ?? ids.count) == 0 { return true }
        guard strip == nil, let selected, let held = runs.firstIndex(where: { $0.photoIDs.contains(selected) }) else { return false }
        if anchor == runs[held].photoIDs.first { return true }
        return held + 1 < runs.count ? anchor == runs[held + 1].photoIDs.first : anchor == nil
    }
    /// Each photo row's run: the run that begins with the row's first photo.
    static func index(_ rowFirstPhotos: [UUID?], runs: [JournalPhotoRuns.Run]) -> [Int: Int] {
        var runOf: [UUID: Int] = [:]
        for (index, run) in runs.enumerated() { if let first = run.photoIDs.first, runOf[first] == nil { runOf[first] = index } }
        var result: [Int: Int] = [:]
        for (row, first) in rowFirstPhotos.enumerated() { if let first, let run = runOf[first] { result[row] = run } }
        return result
    }
    /// The runs' rows in their own order with the time zone changes (in time order) between them: a
    /// change goes before the first run that starts at or after it.
    static func interleave<T>(_ pieces: [T], zones: [T], start: (T) -> Date) -> [T] {
        var result: [T] = [], next = 0
        for piece in pieces {
            while next < zones.count, start(zones[next]) <= start(piece) { result.append(zones[next]); next += 1 }
            result.append(piece)
        }
        return result + zones[next...]
    }
}

/// The owner's memos drawn beside one line of the itinerary: above it, and under it.
struct RecallGapMemos: Equatable {
    var follows: [UUID] = []
    var precedes: [UUID] = []
}

/// A day's gaps while photos are moved (see `ItineraryGap`): in front of each run, by its first photo
/// ("end" for the day's end), between two photos of a run, by the photo after it, and all of them top to
/// bottom for ↑/↓.
struct RecallDayGaps {
    /// Keyed by the first photo of the run after the gap, "end", and "start" for the day's line above a
    /// row without photos.
    var between: [String: ItineraryGap] = [:]
    /// The memos beside each line, keyed as `between`; known while nothing is moved too.
    var memos: [String: RecallGapMemos] = [:]
    var inner: [UUID: ItineraryGap] = [:]
    var order: [String] = []
    var all: [String: ItineraryGap] {
        var result: [String: ItineraryGap] = [:]
        for gap in between.values { result[gap.id] = gap }
        for gap in inner.values { result[gap.id] = gap }
        return result
    }
}

/// Hands the day's gaps to 옮기기 상태 for ↑/↓, and lands the photos when Return is pressed on one of them.
private struct RecallGapKeys: ViewModifier {
    let store: ArchiveStore
    let day: String
    let gaps: RecallDayGaps
    let land: (ItineraryGap, [UUID]) -> Void
    func body(content: Content) -> some View {
        let moving = store.itinerary.moving
        content
            .onChange(of: gaps.order, initial: true) { moving.register(gaps.order, day: day) }
            .onChange(of: moving.commitToken) {
                guard let active = moving.active, let gap = gaps.all[active] else { return }
                land(gap, moving.photoIDs)
            }
    }
}

/// How many of a photo group's photos are ⌘-picked. Its photos themselves are what is dragged; they land
/// in the gaps around and inside the groups.
private struct RecallItineraryPhotoPicking: ViewModifier {
    let photos: [TripPhotoMoment]
    let enabled: Bool
    let store: ArchiveStore
    func body(content: Content) -> some View {
        if enabled {
            let shown = store.itinerary.shownPicked
            let picked = shown.isEmpty ? [] : photos.map(\.id).filter(shown.contains)
            content
                .padding(4)
                .overlay {
                    RoundedRectangle(cornerRadius: 7).stroke(picked.isEmpty ? .clear : Color.accentColor.opacity(0.5), lineWidth: 1)
                }
                .overlay(alignment: .bottomLeading) {
                    if !picked.isEmpty {
                        Text("이 묶음에서 \(picked.count)장 고름").font(ArchiveFont.caption).monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 2).background(.thinMaterial, in: .capsule).padding(6)
                    }
                }
                .help(picked.isEmpty ? String(localized: "끌어서 옮기기 · ⌘-클릭으로 여러 장 고르기") : String(localized: "고른 사진 \(String(describing: picked.count))장 끌어서 옮기기"))
        } else { content }
    }
}

/// The "?" of a hop with no drawn route on the day map: why it is unknown in its help, and a menu to say
/// how it was travelled. A choice routes the hop again with that mode at once and is saved on the hop;
/// 모름으로 두기 takes an earlier choice back. Without a move to save on (or on a past version of the
/// trip) it only says why. The hop's row in the itinerary offers the same choices in its own mode menu.
struct RecallUnknownHopMenu: View {
    let store: ArchiveStore
    let movementID: UUID?
    let request: RecallOnlineRoadPlan.Request?
    let reason: String
    let editable: Bool
    /// Why this "?" takes no mode, said after its reason.
    var unavailable: String? = nil
    /// One click opens its choices by hand, or, when it takes no mode, shows the hop in the itinerary, as
    /// a double click always does.
    let reveal: () -> Void
    enum Click: Equatable { case chooseMode, reveal }

    /// What a map's "?" saves a chosen mode on, or why it takes none. The hop's request when the
    /// directions have one; else the move the plan left out, when a mode saved on it is drawn
    /// (`acceptsMode`). A faint link has no move of its own (the move it overlaps most is not it). While
    /// photos are taken out and the route worked out again, the choice is saved on the move shown and lands
    /// on the same move of the new analysis (`saveHopMode`, `saveSegmentMode`).
    static func target(_ badge: RecallUnknownHops.Badge, request: RecallOnlineRoadPlan.Request?, historical: Bool)
        -> (movementID: UUID?, request: RecallOnlineRoadPlan.Request?, unavailable: String?) {
        if historical { return (nil, nil, String(localized: "지난 버전의 여행이라 이동 수단을 고를 수 없습니다")) }
        if let request { return (request.movementID, request, nil) }
        if badge.acceptsMode, let movement = badge.movementID { return (movement, nil, nil) }
        if case .connector = badge.reason { return (nil, nil, String(localized: "이 연결은 사진 순서로만 이어져 이동 수단을 저장할 곳이 없습니다")) }
        return (nil, nil, String(localized: "이 구간은 이동 수단을 골라도 다시 그릴 수 없습니다"))
    }
    /// One click on the map's "?" opens its choices: when it may be edited and has a move or request to
    /// save on, also while the route is worked out again, as the hop's row in the itinerary does.
    static func opensMenu(editable: Bool, movementID: UUID?, request: RecallOnlineRoadPlan.Request?) -> Bool {
        editable && (movementID != nil || request != nil)
    }
    /// What one click on the map's "?" does: never nothing.
    static func click(canEdit: Bool) -> Click { canEdit ? .chooseMode : .reveal }
    static func help(reason: String, canEdit: Bool, unavailable: String?) -> String {
        reason + (canEdit ? String(localized: " · 클릭해 이동 수단을 고르고, 두 번 클릭해 일정에서 봅니다")
            : (unavailable.map { " · " + $0 } ?? "") + String(localized: " · 클릭해 일정에서 봅니다"))
    }
    var body: some View {
        let canEdit = Self.opensMenu(editable: editable, movementID: movementID, request: request)
        mark
            .onTapGesture(count: 2, perform: reveal)
            .onTapGesture {
                switch Self.click(canEdit: canEdit) {
                case .chooseMode: popUpChoices(reveal)
                case .reveal: reveal()
                }
            }
            .help(Self.help(reason: reason, canEdit: canEdit, unavailable: unavailable))
            .accessibilityElement(children: .ignore).accessibilityLabel(String(localized: "이동 수단 미확인 · \(String(describing: reason))"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: Text("일정에서 보기"), reveal)
    }
    /// The same choices as the menu, shown at the pointer.
    private func popUpChoices(_ reveal: @escaping () -> Void) {
        // A move of a ride or of a run the owner joined: the choice is its line's, as on that line.
        let current = store.lineHopMode(movementID: movementID, request: request)
        let choices = RecallUnknownHopText.choices
        let menu = NSMenu()
        menu.autoenablesItems = false
        let title = NSMenuItem(title: reason, action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())
        func add(_ name: String, symbol: String, on: Bool, run: @escaping () -> Void) {
            let target = RecallMenuAction(run)
            let item = NSMenuItem(title: name, action: #selector(RecallMenuAction.fire), keyEquivalent: "")
            item.target = target
            item.representedObject = target
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        let store = store, movementID = movementID, request = request
        for mode in choices {
            add(RecallUnknownHopText.choiceTitle(mode), symbol: RecallStageText.symbol(mode), on: current == mode) {
                if current != mode { store.chooseLineMode(mode, movementID: movementID, request: request) }
            }
        }
        add(String(localized: "모름으로 두기"), symbol: "questionmark", on: current == nil) {
            store.chooseLineMode(nil, movementID: movementID, request: request)
        }
        // 기타: the names used before in this library, one click each; 기타… writes a new one in the hop's
        // row, which the itinerary shows.
        if store.lineTakesOther(movementID: movementID, request: request), let move = movementID ?? request?.movementID {
            menu.addItem(.separator())
            let name = current == .unknown ? store.lineHopName(movementID: move, request: request) : nil
            for recent in store.recentOtherNames {
                add(recent, symbol: RecallOtherMode.symbol, on: name == recent) {
                    store.chooseLineOther(recent, movementID: move, request: request)
                }
            }
            add(String(localized: "기타…"), symbol: RecallOtherMode.symbol, on: false) {
                // Shown first: another day chosen on the way clears a field asked for before it. A ride's field
                // opens in the row of the move heading it.
                reveal()
                store.itinerary.namingOther = store.otherFieldMove(movementID: move, request: request)
            }
        }
        menu.addItem(.separator())
        add(String(localized: "일정에서 보기"), symbol: "list.bullet", on: false, run: reveal)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
    private var mark: some View {
        Image(systemName: "questionmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(Color.secondary, in: .circle)
            .overlay { Circle().stroke(.background, lineWidth: 1.5) }
            .contentShape(.circle)
    }
}

/// A menu item's action, kept alive by the item.
private final class RecallMenuAction: NSObject {
    private let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @MainActor @objc func fire() { run() }
}

/// Where a day's hops stand in its itinerary: each in front of the photo group it leads to, from the
/// group before. A hop that came from an earlier day stands in front of the group it reaches (the day's
/// first when it reaches none), and one from no group of this one in front of the day's first group; one that leaves the day's last group for a later day, or for no group, after
/// it, as does one to a later day that left an earlier group. A hop across midnight so has a line, and
/// its mode choices, on both of its days, never two on one.
enum RecallHopPlacement {
    struct Run<Hop> {
        /// The index of the group the run leaves from; nil in front of the day's first group.
        let from: Int?
        /// Each hop in time order, with the group it itself leaves: the run's `from`, except for a hop that
        /// passed over groups of the day, which leaves an earlier one.
        let placed: [(hop: Hop, from: Int?)]
        var hops: [Hop] { placed.map(\.hop) }
        init(from: Int?, hops: [Hop]) { self.from = from; placed = hops.map { ($0, from) } }
        init(from: Int?, placed: [(hop: Hop, from: Int?)]) { self.from = from; self.placed = placed }
    }
    struct Result<Hop> {
        /// The hops in front of each group, by the group's index among the day's rows.
        var before: [Int: Run<Hop>] = [:]
        /// The hops after the day's last group.
        var after: Run<Hop>?
        var all: [Hop] { before.sorted { $0.key < $1.key }.flatMap(\.value.hops) + (after?.hops ?? []) }
    }
    /// How far a hop may start before the group it leaves, or end after the group it reaches.
    static let slack: TimeInterval = 300
    /// `groups`: the day's photo groups in time order, with their index among the day's rows. `spans`:
    /// the rows that are a block of the owner's, which can take in several of the app's groups and the
    /// hops between them; a hop that starts inside one comes right after it.
    static func place<Hop>(_ hops: [Hop], groups: [(index: Int, start: Date, end: Date)], day: DateInterval, spans: Set<Int> = [],
                           id: (Hop) -> String, start: (Hop) -> Date, end: (Hop) -> Date) -> Result<Hop> {
        var result = Result<Hop>(), used = Set<String>()
        // The group a hop reaches: the first that has not ended before the hop does, with slack.
        func reaches(_ group: (index: Int, start: Date, end: Date), _ hop: Hop) -> Bool { group.end.addingTimeInterval(slack) >= end(hop) }
        func take(_ wanted: (Hop) -> Bool) -> [Hop] {
            let joined = hops.filter { !used.contains(id($0)) && wanted($0) }.sorted { start($0) < start($1) }
            used.formUnion(joined.map(id))
            return joined
        }
        var previous: (index: Int, start: Date, end: Date)?
        for group in groups {
            let arrives = group.start.addingTimeInterval(slack)
            let joined: [Hop]
            if let previous {
                let leaves = spans.contains(previous.index) ? previous.start : previous.end.addingTimeInterval(-slack)
                joined = take { start($0) >= leaves && start($0) < group.start && end($0) <= arrives }
            } else {
                // The day's first group: a hop from an earlier day that reaches it (it may end inside the
                // group, where its positions show the new place), or one from no group that ends at this one.
                joined = take { start($0) < group.start && end($0) > day.start
                    && (start($0) < day.start ? reaches(group, $0) : end($0) <= arrives) }
            }
            if !joined.isEmpty { result.before[group.index] = Run(from: previous?.index, hops: joined) }
            previous = group
        }
        // A hop from an earlier day that ends later in this one stands in front of the group it reaches, so
        // the photos taken on the way (aboard a night flight) come after its line; it leaves no group of the
        // day. One that reaches none (it ends after the day's last group, or on a later day) stays in front
        // of the day's first group.
        for hop in hops.sorted(by: { start($0) < start($1) }) where !used.contains(id(hop)) && start(hop) < day.start && end(hop) > day.start {
            guard let target = groups.first(where: { reaches($0, hop) }) ?? groups.first else { continue }
            used.insert(id(hop))
            let existing = result.before[target.index]
            result.before[target.index] = Run(from: existing?.from ?? nil, placed: ([(hop, nil)] + (existing?.placed ?? [])).sorted { start($0.hop) < start($1.hop) })
        }
        // A hop that spans a group of the day (the move's own positions passed that group's photos by: a
        // rough reading set aside), or ends inside a later group (photos placed from their neighbours joined
        // it), is no adjacent pair's: it stands in front of the group it reaches, the first after its start
        // that has not ended before it does, and names the group it left, so it never goes missing and the
        // rows read in time order. One that reaches no group is the day's last.
        // A hop made inside one group stays out of the rows, as it does between two adjacent ones.
        for hop in hops.sorted(by: { start($0) < start($1) }) where !used.contains(id(hop)) && start(hop) < day.end && end(hop) > day.start
            && !groups.contains(where: { $0.start <= start(hop) && end(hop) <= $0.end }) {
            guard let target = groups.first(where: { reaches($0, hop) && $0.start > start(hop) }) else { continue }
            used.insert(id(hop))
            // It leaves the group it left, even when it joins the run of hops that leave a later one.
            let left = groups.last { $0.start <= start(hop) && $0.index < target.index }
            if let existing = result.before[target.index] {
                result.before[target.index] = Run(from: existing.from, placed: (existing.placed + [(hop, left?.index)]).sorted { start($0.hop) < start($1.hop) })
            } else {
                result.before[target.index] = Run(from: left?.index, hops: [hop])
            }
        }
        if let last = previous {
            // Also a hop to a later day that left before the last group, which was taken on its way: it
            // names the group it left.
            let leaves = spans.contains(last.index) ? last.start : last.end.addingTimeInterval(-slack)
            let joined = take { start($0) < day.end && (start($0) >= leaves || end($0) > day.end) }
            func left(_ hop: Hop) -> Int { (start(hop) >= leaves ? last : groups.last { $0.start <= start(hop) } ?? last).index }
            if let first = joined.first { result.after = Run(from: left(first), placed: joined.map { ($0, left($0)) }) }
        }
        return result
    }
}

/// A hop between two photo groups: one the road directions draw, one they leave out, or a route the owner
/// drew where the app found no move (`RecallDrawnRoute.unclaimed`), which is no move of the analysis.
private enum RecallHop: Identifiable {
    case planned(RecallOnlineRoadPlan.Request)
    /// `drawn`: the modes that, once saved, put the move on the map; `ends`: where it leaves and arrives.
    case open(MovementCandidate, meters: Double, drawn: Set<TravelMode>, ends: (departs: GeoCoordinate, arrives: GeoCoordinate)?)
    case drawn(RecallDrawnRoute)
    var id: String {
        switch self {
        case .planned(let request): request.id
        case .open(let movement, _, _, _): "open:" + movement.id.uuidString
        case .drawn(let route): "drawn:" + route.routeID.uuidString
        }
    }
    var start: Date {
        switch self { case .planned(let request): request.start; case .open(let movement, _, _, _): movement.start; case .drawn(let route): route.span.start }
    }
    var end: Date {
        switch self { case .planned(let request): request.end; case .open(let movement, _, _, _): movement.end; case .drawn(let route): route.span.end }
    }
    /// The move of the analysis behind the hop; nil for a route the owner drew, which stands for none.
    var movementID: UUID? {
        switch self { case .planned(let request): request.movementID; case .open(let movement, _, _, _): movement.id; case .drawn: nil }
    }
    /// Where the hop leaves and arrives, when known.
    var ends: (departs: GeoCoordinate, arrives: GeoCoordinate)? {
        switch self {
        case .planned(let request): request.points.first.flatMap { first in request.points.last.map { (first.coordinate, $0.coordinate) } }
        case .open(_, _, _, let ends): ends
        case .drawn: nil
        }
    }
    /// The hop's line in the itinerary, for scrolling to it.
    var rowKey: String { "hop:" + id }
    /// The plan's request for the hop; nil for a move the plan left out.
    var request: RecallOnlineRoadPlan.Request? {
        if case .planned(let request) = self { return request }
        return nil
    }
    /// The route the owner drew, for a hop that is one.
    var drawnRoute: RecallDrawnRoute? {
        if case .drawn(let route) = self { return route }
        return nil
    }
    /// The owner's saved choice for this hop is a review of the move (not a saved stage),
    /// so its history and revert live in the hop's own row.
    var keepsModeInReview: Bool {
        switch self {
        case .planned(let request): request.stageID == nil
        case .open: true
        case .drawn: false
        }
    }
}

/// A hop's line in the itinerary: "07:20 → 07:51 · 가 → 나 · 7.8km".
enum RecallHopCaption {
    /// When the hop leaves and arrives; one time when both fall in the same minute.
    static func times(_ start: Date, _ end: Date, zoneID: String, endZoneID: String? = nil) -> String {
        let from = RecallText.time(start, zoneID: zoneID), to = RecallText.time(end, zoneID: endZoneID ?? zoneID)
        return from == to ? from : "\(from) → \(to)"
    }
    static func text(times: String, places: String, distance: String) -> String {
        [times, places, distance].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// The row's distance, after a 기타 move's name (`RecallOtherMode`): "케이블카 · 1.2km". The name
    /// says how the move was travelled where a mode's icon says it for the others.
    static func distance(_ distance: String, other: String?) -> String {
        other.map { RecallOtherMode.text($0) + " · " + distance } ?? distance
    }
    /// A ride's legs with their modes and distances, in order: "도보 160m → 차량 3.0km → 도보 400m".
    static func legs(_ legs: [AccessLegs.Leg], mode: TravelMode) -> String {
        legs.map { RecallStageText.mode($0.walks ? .walking : mode) + " " + PlannedRouteText.distance($0.meters) }.joined(separator: " → ")
    }
}

/// The name of a 기타 mode, written in its hop's row: focused as it opens, Return saves it, Escape
/// (or leaving it) closes it without a change. Nothing is saved for a name with nothing in it.
private struct RecallOtherNameField: View {
    let initial: String
    let save: (String) -> Void
    /// Closes the field unsaved: `true` from the keyboard (Escape, Return with no name), which gives the
    /// row its focus back; `false` when the focus went elsewhere or the field went away.
    let cancel: (_ fromKeyboard: Bool) -> Void
    /// Hears the text as it is typed, so the row shown anew for a new analysis starts from it.
    var edited: (String) -> Void = { _ in }
    @State private var text = ""
    @FocusState private var focused: Bool
    @State private var wasFocused = false

    var body: some View {
        TextField("이동 수단 이름", text: $text, prompt: Text("케이블카, 곤돌라…"))
            .textFieldStyle(.roundedBorder)
            .frame(width: 150)
            .focused($focused)
            .onSubmit {
                if RecallOtherMode.normalized(text) != nil { save(text) } else { cancel(true) }
            }
            .onExitCommand { cancel(true) }
            .onChange(of: focused) { _, now in
                if now { wasFocused = true } else if wasFocused { cancel(false) }
            }
            .onChange(of: text) { _, now in edited(now) }
            .onAppear {
                text = initial
                focused = true
            }
            // Closed by another day, trip or a row scrolled away: the name is not asked for later.
            .onDisappear { cancel(false) }
            .help("기타 · 이동 수단의 이름을 적고 Return으로 저장합니다 · Esc로 취소")
            .accessibilityLabel("기타 이동 수단 이름")
    }
}

/// One hop in the itinerary between the two photo groups it joins: its mode, when, where and how far.
/// The mode's icon (or "?") is the hop's one menu, also on a right click: the modes it takes, 기타 and
/// 모름으로 두기, 경로 그리기 and 자동 경로로 되돌리기. A choice there is saved at once.
private struct RecallHopRow: View {
    let hop: RecallHop
    let store: ArchiveStore
    let zone: String
    /// The local zone where the hop ends, for its arrival time.
    var endZone: String? = nil
    /// The names of the two photo groups' places the hop joins, such as 강변 and 중앙역 ("전날" or "다음 날"
    /// for a group on another day; nil for 장소 미확인).
    let places: () -> (from: String?, to: String?)
    /// The own (local) names of those two places, read after them where they are other names; nil for an
    /// end with one name (and for 전날, 다음 날 and 장소 미확인).
    var originals: () -> (from: String?, to: String?) = { (nil, nil) }
    /// What changing one end works on (출발/도착 위치 바꾸기), read when the change starts; nil on a past
    /// version of the trip, which is only read.
    var endTarget: ((RecallHopEnd) -> RecallHopEndTarget)? = nil
    /// The row's key in the day's itinerary, the one the map lights.
    let key: String
    /// The move behind this hop can be drawn by hand.
    var drawsRoute = false
    /// The run this line stands for: flights that meet (`AppleRecallDirections.joinedFlights`), whose line
    /// says the distance between the run's ends, or a ride (`RecallItineraryGroups.rides`), whose line says
    /// the legs' modes when they agree ("?" when not), the least certain leg's line and the legs' whole
    /// distance. It says the run's time, and a mode chosen on it is saved for every move of the run; 기타 and
    /// 경로 그리기 on a ride's line are for all of its legs.
    var run: RecallMoveRun? = nil
    /// The other hops of that run shown on this day, which have no line of their own.
    var legs: [RecallHop] = []
    /// How many photos were taken during the move, when its line heads them as one block.
    var photos: Int? = nil
    /// The block's strip of photos to put in is open.
    var stripOpen = false
    /// The block's 사진 추가, where photos can be put in.
    var addPhotos: (() -> Void)? = nil
    /// The map's line beside the mode: left out where the row heads a block whose rail draws it.
    var swatch = true
    /// 다음 이동과 합치기: this line and the next one of the day become one; nil where they cannot.
    var joinNext: (() -> Void)? = nil
    /// 이동 나누기: each move this line stands for gets its own line back; nil on a line of one move or of flights.
    var split: (() -> Void)? = nil
    /// Zooms the day map to this hop and makes its line glow once.
    let showOnMap: () -> Void
    @Environment(\.undoManager) private var undoManager
    /// Where the keyboard is in the row: its mode menu, or its words.
    private enum Focus: Hashable { case menu, caption }
    @FocusState private var focus: Focus?
    /// What a hop's row and its group's rule say about it: its distance and modes (chosen, saved, drawn,
    /// not yet saved), the map's "?" for it, the mode it shows, the ride it names, and the map's line for it.
    private struct Reading {
        let meters: Double
        let current: TravelMode?, unsaved: TravelMode?, saved: TravelMode?, drawn: TravelMode?
        let unknown: (badge: RecallUnknownHops.Badge, request: RecallOnlineRoadPlan.Request?)?
        let mode: TravelMode
        /// The owner's name when the move is 기타 (`RecallOtherMode`): said in place of a mode.
        let other: String?
        let ride: String?
        let look: RecallHopLook
        /// A ride's legs show different modes: its line says "?".
        var mixed = false
    }
    /// A hop's modes: chosen (or shown), not yet saved, saved and drawn on the map; with the owner's
    /// earlier choices for a hop kept in review.
    private struct Modes {
        let current: TravelMode?, unsaved: TravelMode?, saved: TravelMode?, drawn: TravelMode?
    }
    private static func modes(_ hop: RecallHop, store: ArchiveStore) -> Modes {
        // A route the owner drew says the mode its legs agree on: nothing is chosen or saved on its line.
        if let route = hop.drawnRoute { return Modes(current: route.mode, unsaved: nil, saved: nil, drawn: route.mode) }
        guard let movementID = hop.movementID else { return Modes(current: nil, unsaved: nil, saved: nil, drawn: nil) }
        let directions = store.appleRecallDirections
        let history = hop.keepsModeInReview ? store.hopModeHistory(movementID: movementID) : nil
        // Just named 기타: the name stands while the plan that draws it is made.
        if case .planned = hop, store.hopModeSaves.saving(movementID)?.name != nil {
            return Modes(current: .unknown, unsaved: nil, saved: .unknown, drawn: .unknown)
        }
        let current: TravelMode?, unsaved: TravelMode?, saved: TravelMode?, drawn: TravelMode?
        switch hop {
        case .planned(let request):
            // A move's own choice is read from its saved history, which a save changes at once; the plan's
            // request says whether the owner chose only as of the plan it was made in.
            saved = directions.savingMode(request.id)
                ?? (request.stageID == nil ? history?.current : (request.humanSelectedMode ? request.mode : nil))
            if let saving = directions.savingMode(request.id), directions.modeOverrides[request.id] ?? saving == saving {
                // Just saved: the new mode stands while the plan that carries it is made.
                current = saving
                drawn = saving
            } else if directions.modeOverrides[request.id] == nil, Self.isRoad(request.mode) {
                // Only a road saved on this Mac draws a walk, drive or ride: the row says its
                // mode, or "?" without one, rather than the guess the plan opened the hop with.
                drawn = store.savedRoadMode(request)
                current = saved ?? drawn
            } else {
                current = directions.modeOverrides[request.id] ?? directions.drawnMode(request.id) ?? request.mode
                drawn = current
            }
            unsaved = directions.unsavedMode(request)
        case .open, .drawn:
            // Just saved: the new mode stands while the save is written.
            if let saving = store.hopModeSaves.saving(movementID) { saved = saving.mode } else { saved = history?.current }
            current = saved
            drawn = current
            unsaved = nil
        }
        return Modes(current: current, unsaved: unsaved, saved: saved, drawn: drawn)
    }
    /// The map's line for a hop, as its row and its group's rule show it: the "?" (`unknown`) unless a mode
    /// was picked; else what the map draws over it, while the mode chosen is the one it draws; else the
    /// mode chosen and drawn, inferred; else unconfirmed.
    private static func look(modes: Modes, unknown: Bool, shown: (mode: TravelMode, look: RecallHopLook)?) -> RecallHopLook {
        ArchiveStore.hopRow(current: modes.current, drawn: modes.drawn, shown: shown, guess: nil, unconnected: unknown).look
    }
    /// The map's line for a hop alone, without the row's words: what its group's rule is drawn with.
    static func look(_ hop: RecallHop, store: ArchiveStore) -> RecallHopLook {
        // A route the owner drew is drawn with the least certain of its legs' lines.
        guard let movementID = hop.movementID else { return hop.drawnRoute?.look ?? .unknown }
        let table = store.unknownHops().table
        let unknown = switch hop {
        case .planned(let request): table.hop(request: request.id) != nil
        case .open, .drawn: table.hop(movement: movementID) != nil
        }
        let shown = store.drawnHop(movementID: movementID, start: hop.start, end: hop.end).map { (mode: $0.mode, look: $0.look) }
        return look(modes: modes(hop, store: store), unknown: unknown, shown: shown)
    }
    private static func reading(_ hop: RecallHop, store: ArchiveStore) -> Reading {
        // A route the owner drew reads as it is drawn: its mode, its line and how far it runs. No "?" list,
        // ride or 기타 name speaks for it.
        if let route = hop.drawnRoute {
            return Reading(meters: route.meters, current: route.mode, unsaved: nil, saved: nil, drawn: route.mode,
                           unknown: nil, mode: route.mode, other: nil, ride: nil, look: route.look)
        }
        guard let movementID = hop.movementID else {
            return Reading(meters: 0, current: nil, unsaved: nil, saved: nil, drawn: nil, unknown: nil, mode: .unknown, other: nil, ride: nil, look: .unknown)
        }
        let directions = store.appleRecallDirections
        let modes = modes(hop, store: store)
        let current = modes.current
        // How far the road the map draws runs; without one, how far apart the move's points are.
        let apart = switch hop {
        case .planned(let request): zip(request.points, request.points.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0.coordinate, $1.1.coordinate) }
        case .open(_, let distance, _, _): distance
        case .drawn(let route): route.meters
        }
        // The same "?" the maps show, from the same list: a hop the directions could not connect or left out.
        let hops = store.unknownHops().table
        let unknown: (badge: RecallUnknownHops.Badge, request: RecallOnlineRoadPlan.Request?)?
        switch hop {
        case .planned(let request): unknown = hops.hop(request: request.id).map { ($0, request) }
        case .open, .drawn: unknown = hops.hop(movement: movementID).map { ($0, nil) }
        }
        // Every move says how it was travelled: the mode chosen or drawn, else what the map draws over it
        // (a stored route, a train ride, a flight), else the app's first guess from its speed, except a walk,
        // drive or ride with no road drawn, which shows "?" (`AppleRecallDirections.rowGuess`). The line
        // beside it is the map's for that move: solid confirmed, dashed inferred, faint unconfirmed (`ArchiveStore.hopRow`).
        let shown = store.drawnHop(movementID: movementID, start: hop.start, end: hop.end)
        let guess: TravelMode? = switch hop {
        case .planned(let request): directions.rowGuess(request)
        case .open(let movement, _, _, _): directions.rowGuess(movement.modeAlternatives.first { $0 != .unknown })
        case .drawn(let route): route.mode
        }
        let (mode, look) = ArchiveStore.hopRow(current: current, drawn: modes.drawn, shown: shown, guess: guess, unconnected: unknown != nil)
        let other = mode == .unknown ? store.ownerHopName(movementID: hop.movementID, request: hop.request) : nil
        // A train or bus ride the place store named says its line and stops in place of the two places, a flight its airports.
        // Under a route the owner drew, the map draws no train or bus line, so the row names none either.
        let drawnByOwner = store.ownerRoute(covering: hop.start, end: hop.end) != nil
        let ride = drawnByOwner && mode != .flight ? nil : mode == .rail ? store.recallRailLines.first { $0.movementID == movementID && $0.end > $0.start }?.line?.text
            : mode == .road ? store.recallTransitLabels.first { $0.movementID == movementID }?.label.text
            : mode == .flight ? store.flightHopText(movementID: movementID, start: hop.start, end: hop.end) : nil
        // The road the map draws for the row's own mode says how far it runs.
        let meters = store.drawnRoadMeters(movementID: movementID, start: hop.start, end: hop.end, mode: mode) ?? apart
        return Reading(meters: meters, current: current, unsaved: modes.unsaved, saved: modes.saved, drawn: modes.drawn,
                       unknown: unknown, mode: mode, other: other, ride: ride, look: look)
    }
    /// A ride's line as its legs read together: the mode and 기타 name they agree on, else "?" (`mixed`);
    /// the least certain line of theirs; the whole distance; a "?" that one of them says.
    private static func ride(_ legs: [Reading]) -> Reading? {
        guard let lead = legs.first else { return nil }
        func agreed<Value: Equatable>(_ value: (Reading) -> Value?) -> Value? {
            legs.allSatisfy { value($0) == value(lead) } ? value(lead) : nil
        }
        let mode = agreed(\.mode) ?? .unknown
        return Reading(meters: legs.reduce(0) { $0 + $1.meters }, current: lead.current, unsaved: lead.unsaved, saved: lead.saved, drawn: lead.drawn,
                       unknown: legs.lazy.compactMap(\.unknown).first, mode: mode,
                       other: mode == .unknown ? agreed(\.other) : nil, ride: agreed(\.ride),
                       look: RecallItineraryLook.weakest(legs.map(\.look)) ?? .unknown, mixed: agreed(\.mode) == nil)
    }
    var body: some View {
        // A ride's line reads every leg it stands for.
        let reading = run?.isGround == true ? Self.ride(([hop] + legs).map { Self.reading($0, store: store) }) ?? Self.reading(hop, store: store)
            : Self.reading(hop, store: store)
        // A run's line reads its modes off every move it stands for.
        let combined = runModes()
        let meters = reading.meters
        let unsaved = combined.map(\.unsaved) ?? reading.unsaved, saved = combined.map(\.saved) ?? reading.saved
        let unknown = reading.unknown
        let mode = reading.mode, ride = reading.ride, look = reading.look
        // On the line of joined flights only a flight is chosen: 기타 is a move's own, or every leg's of a ride.
        let other = run?.kind == .flights ? nil : reading.other
        // A route the owner drew where the app found no move is no move of the trip's: no mode is saved on it.
        let takesOther = run?.kind != .flights && hop.drawnRoute == nil && ([hop] + legs).allSatisfy { ArchiveStore.takesOther($0.request) }
        let naming = takesOther && store.itinerary.namingOther == hop.movementID
        let names = self.places()
        let places = RecallHopPlaces.text(from: names.from, to: names.to)
        let times = RecallHopCaption.times(run?.start ?? hop.start, run?.end ?? hop.end, zoneID: zone, endZoneID: endZone)
        // A flight hop whose positions are a fix the phone held aboard says no distance: how far the aircraft
        // flew is not in them (`TaxiHops.heldInAir`).
        let held = run == nil && mode == .flight && TaxiHops.heldInAir(meters: meters, seconds: hop.end.timeIntervalSince(hop.start))
        // A ride drawn with a walk at an end tells each leg: "도보 160m → 차량 3.0km → 도보 400m".
        let legs = run == nil && other == nil && mode != .walking ? hop.movementID.flatMap { store.accessLegs(movementID: $0, start: hop.start, end: hop.end) } : nil
        let distance = held ? "" : legs.map { RecallHopCaption.legs($0, mode: mode) }
            ?? RecallHopCaption.distance(PlannedRouteText.distance(run?.flight.map { GeoMath.distance($0.from, $0.to) } ?? meters), other: other)
        let route = ride ?? (mode == .flight ? RecallHopPlaces.flown(places) : places)
        let menu = MenuState(saved: saved, other: saved == .unknown ? other : nil, takesOther: takesOther,
            leavesUnknown: (saved ?? unsaved) != nil && (run != nil || hop.keepsModeInReview),
            // A run's line has nothing drawn of its own to take back: 모름으로 두기 takes its flights back.
            reverts: run == nil && hop.movementID.flatMap { store.hopRevert(movementID: $0, request: hop.request, start: hop.start, end: hop.end) } != nil)
        // A past version of the trip is only read: its mode is shown, never offered.
        let editable = store.tripWorkspace?.isHistorical == false
        let editingEnd = store.itinerary.editingHopEnd.flatMap { $0.rowKey == key ? $0 : nil }
        let placingEnd = if case .hopEnd(let placing)? = store.placeStopState.placing { placing.rowKey == key } else { false }
        // The two places' own names follow them when the line's words are the places and no end is being
        // changed; an end without a name has none.
        let originals = ride == nil && route == places && editingEnd == nil && !placingEnd ? self.originals() : (from: nil, to: nil)
        let fromOriginal = names.from == nil ? nil : originals.from, toOriginal = names.to == nil ? nil : originals.to
        // While an end's field is open its list grows below it: the row stays on the field's line, as a
        // place block's header does with its name field.
        return HStack(alignment: editingEnd == nil ? .center : .firstTextBaseline, spacing: 8) {
            // The hop's mode first, with the map's icon and color for it, and the map's line for the move.
            // The icon is the hop's one menu, always there, so nothing slides out under the pointer.
            HStack(spacing: 4) {
                let unknownMark = (unknown != nil || reading.mixed) && mode == .unknown && other == nil
                let said = unknownMark ? unknown.map { String(localized: "이동 수단 미확인 · \(String(describing: $0.badge.sentence))") } ?? String(localized: "이동 수단 미확인")
                    : String(localized: "이 구간의 이동 수단 · \(String(describing: RecallStageText.spokenMode(mode, other: other)))") + (saved == mode ? String(localized: " · 직접 저장함") : "")
                        + (ride.map { " · " + $0 } ?? "") + String(localized: " · 지도에 \(String(describing: look.title)) 선") + (unknown.map { " · " + $0.badge.sentence } ?? "")
                // At a place heading's size: a move reads at the same rank as a place.
                let icon = Group {
                    if unknownMark {
                        Image(systemName: "questionmark.circle").foregroundStyle(ArchiveTheme.supportingText)
                    } else {
                        Image(systemName: RecallStageText.symbol(mode, other: other)).foregroundStyle(RecallStageText.color(mode))
                            .opacity(look == .unknown ? 0.55 : 1)
                    }
                }.font(ArchiveFont.title3)
                let spoken = unknownMark ? String(localized: "이동 수단 미확인") : RecallStageText.spokenMode(mode, other: other) + " · " + look.title
                if editable {
                    Menu { items(menu) } label: {
                        HStack(spacing: 2) {
                            icon
                            Image(systemName: "chevron.down").font(.system(size: 7, weight: .semibold)).foregroundStyle(ArchiveTheme.supportingText)
                        }
                        .contentShape(.rect)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help(hop.drawnRoute == nil ? String(localized: "\(String(describing: said)) · 클릭해 이동 수단을 바꾸거나 경로를 그립니다")
                          : String(localized: "\(String(describing: said)) · 클릭해 경로를 고치거나 지웁니다"))
                    .accessibilityLabel(String(localized: "이동 수단 · \(String(describing: spoken))"))
                    .focused($focus, equals: .menu)
                } else {
                    icon.help(said).accessibilityLabel(spoken)
                }
                if swatch { look.swatch }
            }
            .frame(width: 52, alignment: .leading)
            // The hop's own words: when, between which places and how far. One click shows it on the map.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // When and how far always show whole; a long pair of place names gives way at its end.
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(times + " · ").fixedSize()
                    // The two names are each the place of their end: one click shows that end on the map,
                    // a double click or Return changes it in place. A ride's or a stay's words stay whole.
                    if editable, endTarget != nil, RecallHopEnd.showsEnds(from: names.from, to: names.to, wordsArePlaces: ride == nil && route == places,
                                                                         changing: editingEnd != nil || placingEnd) {
                        if fromOriginal != nil || toOriginal != nil {
                            // Both original names show where the line has room for them; where it has not,
                            // both go together before either place's name is cut short.
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .firstTextBaseline, spacing: 0) {
                                    endName(.start, names.from, original: fromOriginal, editing: nil)
                                    Text(" → ").fixedSize()
                                    endName(.end, names.to, original: toOriginal, editing: nil)
                                }
                                HStack(alignment: .firstTextBaseline, spacing: 0) {
                                    endName(.start, names.from, editing: nil)
                                    Text(" → ").fixedSize()
                                    endName(.end, names.to, editing: nil)
                                }
                            }
                        } else {
                            endName(.start, names.from, editing: editingEnd)
                            Text(" → ").fixedSize()
                            endName(.end, names.to, editing: editingEnd)
                        }
                    } else if fromOriginal != nil || toOriginal != nil {
                        // Words that are only read (a stay inside one place, or a past version's two places):
                        // the same pairs in one text, and the plain words where the line is too short for them.
                        ViewThatFits(in: .horizontal) {
                            pairedRoute(names, from: fromOriginal, to: toOriginal, plain: route).lineLimit(1)
                            Text(route).lineLimit(1).truncationMode(.tail)
                        }
                    } else {
                        Text(route).lineLimit(1).truncationMode(.tail)
                    }
                    if editingEnd == nil, !placingEnd {
                        Text(([""] + [distance].filter { !$0.isEmpty } + (photos.map { [AppLanguage.photos($0, prefixed: true)] } ?? [])).joined(separator: " · ")).fixedSize()
                    }
                }
                .monospacedDigit()
                Spacer(minLength: 8)
            }
            // One click shows the hop's line on the map, lit until another is chosen; its route is drawn from
            // its menu (경로 그리기). While an end's field is open, clicks are the field's own.
            .contentShape(.rect)
            .gesture(TapGesture().onEnded(showOnMap), including: editingEnd == nil ? .all : .subviews)
            .help(String(localized: "\(String(describing: RecallHopCaption.text(times: times, places: route, distance: distance))) · 클릭: 지도에서 보기"))
            // With the keyboard (all controls, as for the buttons): Tab comes to the mode menu, where Space opens
            // it, and on to the row's words, where Return shows the hop on the map. A click does not take focus,
            // so it leaves no ring.
            .focusable(interactions: .activate).focused($focus, equals: .caption)
            // While an end's field is open, Return is the field's.
            .onKeyPress(.return) {
                guard editingEnd == nil else { return .ignored }
                showOnMap(); return .handled
            }
            if let addPhotos {
                Button(stripOpen ? String(localized: "사진 추가 닫기") : String(localized: "사진 추가"), systemImage: stripOpen ? "photo.fill" : "photo.badge.plus", action: addPhotos)
                    .labelStyle(.iconOnly).font(ArchiveFont.callout).foregroundStyle(.secondary)
                    .help(stripOpen ? String(localized: "사진 넣기 닫기") : String(localized: "이 이동 중에 찍은 사진 넣기: 여행에서 뺀 사진과 이 시간에 찍은 보관함 사진"))
            }
            if naming {
                // 기타…: the name is written here, in the row; Return saves it at once, Escape leaves the row as it was.
                // Closed from the keyboard, the focus goes back to the row's mode menu.
                // The text typed before the move was worked out again comes back in its row shown anew.
                let draft = store.itinerary.otherDraft.flatMap { $0.movementID == hop.movementID ? $0.text : nil }
                RecallOtherNameField(initial: draft ?? other ?? "") { name in
                    chooseOther(name)
                    if store.itinerary.namingOther == hop.movementID { store.itinerary.namingOther = nil }
                    focus = .menu
                } cancel: { fromKeyboard in
                    if store.itinerary.namingOther == hop.movementID { store.itinerary.namingOther = nil }
                    if fromKeyboard { focus = .menu }
                } edited: { text in
                    if let movementID = hop.movementID, store.itinerary.namingOther == movementID { store.itinerary.otherDraft = (movementID, text) }
                }
            }
        }
        .contentShape(.rect)
        // A right click offers the same menu as the mode's icon, and the two ends' places.
        .contextMenu {
            if editable {
                items(menu)
                if endTarget != nil {
                    Divider()
                    Button(RecallHopEnd.start.actionName) { editEnd(.start) }
                    Button(RecallHopEnd.end.actionName) { editEnd(.end) }
                }
            }
        }
        .font(ArchiveFont.callout).foregroundStyle(.primary)
        .buttonStyle(.borderless).controlSize(.small)
        .accessibilityElement(children: .contain).accessibilityLabel("이동 구간 · \(places)")
    }
    /// One end's name in the header: its place field while it is being changed, the hint while one click
    /// on the map is to place it, else the name, which one click shows on the map (with the move lit,
    /// its end pins draggable there) and a double click or Return changes in place. The place's own
    /// (local) name follows the name more quietly when one is given.
    @ViewBuilder private func endName(_ side: RecallHopEnd, _ name: String?, original: String? = nil, editing: RecallHopEndTarget?) -> some View {
        if let editing, editing.end == side {
            RecallPlaceSearchField(store: store, prompt: side.noun, initial: editing.name ?? "", unchanged: editing.name,
                near: editing.searchPoint, byFlight: Self.reading(hop, store: store).mode == .flight || store.placeStopIsByFlight(at: editing.time),
                lists: { editing.lists($0.origin, query: $1) },
                trailing: (title: String(localized: "지도에서 고르기"), detail: String(localized: "지도를 한 번 클릭해 정하기"), action: { store.pickHopEndOnMap(editing) })) { candidate in
                store.chooseHopEnd(editing, candidate, undoManager: undoManager)
                focus = .caption
            } typed: { text in
                if store.nameHopEnd(editing, text, undoManager: undoManager) { focus = .caption }
            } cancel: {
                store.cancelEditingHopEnd()
                focus = .caption
            }
            .font(ArchiveFont.body)
        } else if case .hopEnd(let placing)? = store.placeStopState.placing, placing.rowKey == key, placing.end == side {
            Text(side.placingHint).foregroundStyle(Color.accentColor).lineLimit(1).truncationMode(.tail).layoutPriority(1)
        } else {
            let shown = name ?? RecallHopPlaces.unknown
            let words = RecallText.pairedWords(shown, original: original)
            Button { showEnd(side) } label: {
                RecallText.paired(shown, original: original).lineLimit(1).truncationMode(.tail).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture(count: 2).onEnded { editEnd(side) })
            .onKeyPress(.return) { editEnd(side); return .handled }
            .help(words + " · " + side.help)
            .accessibilityLabel(side.noun + " · " + words)
            .accessibilityHint("지도에서 보기")
            .accessibilityAction(named: Text(side.actionName)) { editEnd(side) }
        }
    }
    /// A line's words that are only read, with the places' own (local) names after them: "X 안에서" and
    /// the one place's name after the phrase, or each end and its name on either side of the arrow.
    private func pairedRoute(_ names: (from: String?, to: String?), from: String?, to: String?, plain: String) -> Text {
        // The names as `RecallHopPlaces.text` reads them: trimmed, and 장소 미확인 for none.
        func shown(_ name: String?) -> String {
            name.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } ?? RecallHopPlaces.unknown
        }
        let start = shown(names.from), end = shown(names.to)
        // One place at both ends (the words say "안에서"): its own name once, after the words.
        if start == end { return RecallText.paired(plain, original: from ?? to) }
        return Text("\(RecallText.paired(start, original: from)) → \(RecallText.paired(end, original: to))")
    }
    /// One click on an end's name: the move is shown and lit as a click on its row does, and the map
    /// closes in on that end, where its pin can be dragged.
    private func showEnd(_ side: RecallHopEnd) {
        showOnMap()
        guard let target = endTarget?(side), let point = target.coordinate else { return }
        store.showPlaceOnMap(markID: "hop-end:" + key, coordinate: point)
    }
    /// 출발/도착 위치 바꾸기: the move is shown and lit (its day chosen first, which would close a field
    /// opened before), and that end's place field opens in its name's place.
    private func editEnd(_ side: RecallHopEnd) {
        guard let target = endTarget?(side) else { return }
        showOnMap()
        store.beginEditingHopEnd(target)
    }
    /// What the hop's menu offers, read once for the row.
    private struct MenuState {
        /// The mode the owner saved, checked in the menu; with its 기타 name.
        let saved: TravelMode?, other: String?
        let takesOther: Bool
        /// 모름으로 두기 has a choice of the move's own to take back.
        let leavesUnknown: Bool
        /// The owner drew, pinned or staged something on the move that 자동 경로로 되돌리기 hands back (with
        /// its saved mode); a mode alone is taken back by 모름으로 두기.
        let reverts: Bool
    }
    /// The hop's one menu, from its mode's icon and from a right click: the modes it takes, the 기타 names
    /// used before and 기타…, 모름으로 두기; then 경로 그리기 (a new drawing, or the route drawn over the hop
    /// opened again) and 자동 경로로 되돌리기 when the owner drew, pinned or staged something on the move; then
    /// 다음 이동과 합치기 and 이동 나누기 where they apply. On the line of a route the owner drew where the app
    /// found no move, only 경로 그리기, which opens it again, and 경로 지우기: its mode is its legs'.
    @ViewBuilder private func items(_ menu: MenuState) -> some View {
        if let route = hop.drawnRoute {
            Button("경로 그리기", systemImage: "pencil.and.scribble") { store.editOwnerRoute(routeID: route.routeID) }
            Button("경로 지우기", systemImage: "trash") { store.eraseOwnerRoute(routeID: route.routeID, undoManager: undoManager) }
        } else {
            moveItems(menu)
        }
    }
    @ViewBuilder private func moveItems(_ menu: MenuState) -> some View {
        // Choosing the checked mode again is still a choice: it drops a preview, or searches its road once more.
        ForEach(RecallUnknownHopText.choices, id: \.self) { mode in
            Toggle(isOn: Binding(get: { menu.saved == mode }, set: { _ in choose(mode) })) {
                Label(RecallUnknownHopText.choiceTitle(mode), systemImage: RecallStageText.symbol(mode))
            }
        }
        if menu.takesOther {
            ForEach(store.recentOtherNames, id: \.self) { name in
                Toggle(isOn: Binding(get: { menu.other == name },
                    set: { _ in chooseOther(name) })) {
                    Label(name, systemImage: RecallOtherMode.symbol)
                }
            }
            // A mode the app has no word for, named in place in the row.
            Button("기타…", systemImage: RecallOtherMode.symbol) { if let movementID = hop.movementID { store.itinerary.namingOther = movementID } }
        }
        Button("모름으로 두기", systemImage: "questionmark") {
            if run != nil { store.chooseRunMode(nil, moves: members, undoManager: undoManager) }
            else { store.chooseHopMode(nil, movementID: hop.movementID, request: hop.request, undoManager: undoManager) }
        }
        .disabled(!menu.leavesUnknown)
        if drawsRoute || menu.reverts { Divider() }
        // The line of joined flights draws no one move: its drawing stays on the map and in 여행 > 선택한 이동.
        if drawsRoute {
            Button("경로 그리기", systemImage: "pencil.and.scribble", action: draw)
        }
        if menu.reverts, let movementID = hop.movementID {
            Button("자동 경로로 되돌리기", systemImage: "arrow.uturn.backward") {
                store.revertHop(movementID: movementID, request: hop.request, start: hop.start, end: hop.end, undoManager: undoManager)
            }
        }
        // Which moves are one line: the owner's word, kept over every new reading of the trip.
        if joinNext != nil || split != nil { Divider() }
        if let joinNext { Button("다음 이동과 합치기", systemImage: "arrow.triangle.merge", action: joinNext) }
        if let split { Button("이동 나누기", systemImage: "arrow.triangle.branch", action: split) }
    }
    /// 경로 그리기: a new drawing of the move, or the route drawn over it opened again; on a ride's line, of
    /// the ride's whole time, in the mode its legs agree on.
    private func draw() {
        if let run, run.isGround {
            store.drawSpan(start: run.start, end: run.end, mode: runModes()?.current)
        } else if let route = hop.drawnRoute {
            store.editOwnerRoute(routeID: route.routeID)
        } else if let movementID = hop.movementID {
            store.drawHop(movementID: movementID, start: hop.start, end: hop.end, mode: drawingMode)
        }
    }
    /// 기타 with a name: saved for the move, or on a ride's line for every leg of it as one ⌘Z step.
    private func chooseOther(_ name: String) {
        if run?.isGround == true { store.chooseRunOther(name, moves: members, undoManager: undoManager) }
        else { store.chooseHopOther(name, movementID: hop.movementID, request: hop.request, undoManager: undoManager) }
    }
    /// The mode a drawing from this hop starts in: the one chosen or drawn for it, else the app's guess.
    private var drawingMode: TravelMode? {
        switch hop {
        case .planned(let request): request.mode
        case .open(let movement, _, _, _): store.hopModeHistory(movementID: movement.id)?.current ?? movement.modeAlternatives.first { $0 != .unknown }
        case .drawn(let route): route.mode
        }
    }
    private static func isRoad(_ mode: TravelMode) -> Bool { [.walking, .road, .cycling].contains(mode) }
    /// The moves a choice on this line is saved for: its own; on a ride's line every leg of it; on the line
    /// of joined flights the moves of the run the owner chose as flights (as `AppleRecallDirections` joins
    /// them), among the legs shown on this day and the plan's moves of the run's other day. The moves between
    /// them the owner never chose stay unsaved.
    private var members: [(movementID: UUID, request: RecallOnlineRoadPlan.Request?)] {
        let shown: [(movementID: UUID, request: RecallOnlineRoadPlan.Request?)] = ([hop] + legs).compactMap { leg in
            if case .planned(let request) = leg { (request.movementID, request) } else { leg.movementID.map { ($0, nil) } }
        }
        guard let flight = run?.flight else { return shown }
        return store.runMoves(flight, including: shown)
    }
    /// On a run's line, the modes of every move it stands for together (`RecallRunModes.combine`); nil elsewhere.
    private func runModes() -> RecallRunModes? {
        guard run != nil else { return nil }
        let shown = [hop] + legs
        return .combine(members.compactMap { move in
            let leg: RecallHop? = if let request = move.request { .planned(request) } else {
                shown.first { if case .open = $0 { $0.movementID == move.movementID } else { false } }
                    ?? store.tripWorkspace?.analysis?.movements.first { $0.id == move.movementID }.map { .open($0, meters: 0, drawn: [], ends: nil) }
            }
            guard let leg else { return nil }
            let modes = Self.modes(leg, store: store)
            return RecallRunModes(current: modes.current, unsaved: modes.unsaved, saved: modes.saved, drawn: modes.drawn)
        })
    }
    /// A mode chosen in the row is saved at once, as the "?" menu saves it: there is no separate 저장.
    private func choose(_ mode: TravelMode) {
        // A run's line: the mode is saved for every move of it at once, so the run is never left half chosen.
        if run != nil { store.chooseRunMode(mode, moves: members, undoManager: undoManager); return }
        switch hop {
        case .planned(let request): store.choosePlannedHopMode(mode, request: request, undoManager: undoManager)
        case .open(let movement, _, _, _):
            if mode != store.hopModeHistory(movementID: movement.id)?.current { store.saveHopMode(movementID: movement.id, mode: mode, undoManager: undoManager) }
        // Never offered: a route the owner drew says its legs' mode.
        case .drawn: break
        }
    }
}

private extension View {
    /// The row the map just sent the owner to, behind a soft accent for a moment.
    func recallLit(_ row: String, store: ArchiveStore) -> some View {
        background { RecallLitMark(row: row, store: store) }
    }
}

/// At the start of the day, between photo groups and at the end: a gap's idle state (`ItineraryGapRow`).
/// At rest it is a faint rule with its icons set close together in a quiet colour, with no room
/// held for words, so every place something can go is seen without searching for it; under the pointer
/// or keyboard focus the icons open out to 글 · 사진 · 장소 · 경로 at full strength. 경로 stands only where a
/// photo with a place is on both sides of the gap, as a drawing needs. A memo dragged over it lands there. It is never transparent: a view at zero opacity
/// takes no hit tests, so its own hover could never show it.
struct RecallInsertionIcons: View {
    /// A dragged memo is over this place.
    var targeted = false
    /// What letting go here would do, while a drag is over this place.
    var dropText = String(localized: "여기에 놓기")
    /// The 사진 strip of this gap is open, so the line stays shown.
    var photosOpen = false
    /// The day's opening line or the one beside the selected row: a little stronger at rest.
    var named = false
    /// 텍스트: a memo written right here.
    let text: () -> Void
    /// 사진: opens (or closes) the strip of photos that can go in here.
    let photos: () -> Void
    /// 위치: a place without a photo put in here.
    let place: () -> Void
    /// 경로: a route drawn by hand from the photo before the gap to the one after it; nil where it cannot be.
    var route: (() -> Void)? = nil
    @State private var hovered = false
    @FocusState private var focus: Choice?
    private enum Choice: Hashable { case text, photos, place, route }
    var body: some View {
        let look = RecallGapLines.Look(hovered: hovered, focused: focus != nil, targeted: targeted, photosOpen: photosOpen, named: named)
        HStack(spacing: 6) {
            rule(look)
            if targeted {
                Text(dropText).monospacedDigit().fixedSize()
            } else {
                // Icons only at rest, tight together; the titles take their room only while the line is open.
                HStack(spacing: look.showsTitles ? 14 : 6) {
                    Button("글", systemImage: "text.alignleft", action: text).help("여기에 글 쓰기")
                        .accessibilityLabel("글").focused($focus, equals: .text)
                    Button("사진", systemImage: photosOpen ? "photo.fill" : "photo", action: photos)
                        .help(photosOpen ? String(localized: "사진 넣기 닫기") : String(localized: "여기에 사진 넣기: 여행에서 뺀 사진과 이 시간에 찍은 보관함 사진"))
                        .accessibilityLabel("사진").focused($focus, equals: .photos)
                    Button("장소", systemImage: "mappin.and.ellipse", action: place)
                        .help("사진 없이 들른 곳을 여기에 넣기 · 이름을 쓰거나 지도를 클릭해 정하기")
                        .accessibilityLabel("장소").focused($focus, equals: .place)
                    if let route {
                        let title = String(localized: "gap.route", defaultValue: "경로")
                        Button(title, systemImage: "point.topleft.down.to.point.bottomright.curvepath", action: route)
                            .help("여기서 경로 그리기 · 지도를 눌러 지나간 점을 더하고 Return으로 저장합니다")
                            .accessibilityLabel(title).focused($focus, equals: .route)
                    }
                }
            }
            rule(look)
        }
        // The titles are not laid out at rest, so the icons stand close together; the line keeps its
        // height, so nothing below it moves when they open.
        .labelStyle(RecallGapLabelStyle(showsTitle: look.showsTitles))
        .frame(minHeight: 22)
        .contentShape(.rect)
        .buttonStyle(.borderless).font(ArchiveFont.caption)
        .foregroundStyle(look.isOpen ? AnyShapeStyle(ArchiveTheme.supportingText) : look.named ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: look.showsTitles)
        .accessibilityElement(children: .contain).accessibilityLabel("이 자리에 넣기")
    }
    private func rule(_ look: RecallGapLines.Look) -> some View {
        Rectangle().fill(look.ruleColor).frame(height: targeted ? 3 : 1)
    }
}

/// A gap's button: its icon alone at rest, with no room kept for the title, and the icon with its title
/// beside it while the line is open.
struct RecallGapLabelStyle: LabelStyle {
    let showsTitle: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            if showsTitle { configuration.title.fixedSize().transition(.opacity) }
        }
        .contentShape(.rect)
    }
}

/// The day's bar, pinned above its content while it scrolls: day number, date with weekday, the day's
/// photo count and the day's … menu. The itinerary is always where the day is written, so the menu also
/// holds what writing needs beyond the blocks themselves: putting the photos back in capture order and
/// going back to an earlier save (undo, redo and save are in the menu bar). Photos dropped on the bar
/// are moved in this day (일정에서 옮기기): the day becomes the selected one and its gaps show where they
/// can land. While photos are moved, the selected day's bar says so (`ItineraryMoveBar`), once.
struct RecallDayHeader: View {
    let workspace: TripWorkspace
    let day: TripRecallDay
    let store: ArchiveStore
    var isSelectedDay = true
    /// How far the opaque background reaches past the sides, to cover the padding around the day.
    var bleed: CGFloat = 0
    /// Makes this day the selected one, for photos dropped on the bar.
    var select: (() -> Void)? = nil
    @AppStorage(RecallItineraryPhotoLayout.defaultsKey) private var photoLayout = RecallItineraryPhotoLayout.preview
    @State private var dropTargeted = false
    /// 이날 타지 않은 이동 수단 is open under the bar.
    @State private var choosingModes = false
    private var zone: String { day.timeZoneID(fallback: workspace.revision.trip.timeZoneID) }
    private var editing: JournalEditorDraft? { workspace.isHistorical ? nil : store.inlineJournalDraft(for: day) }
    /// "09:00–21:00 · 사진 120장 · 30 km 이상": the first and last photo times and, while the route is
    /// current, the day's distance as a lower bound.
    private func summary(photos: Int) -> String {
        var parts: [String] = []
        let statistics = store.tripStatistics(for: workspace)?.day(day.id)
        if let first = statistics?.firstPhoto, let last = statistics?.lastPhoto {
            let home = workspace.revision.trip.timeZoneID
            let startZone = day.timeZoneID(at: first, fallback: home), endZone = day.timeZoneID(at: last, fallback: home)
            let start = RecallText.time(first, zoneID: startZone), end = RecallText.time(last, zoneID: endZone)
            var span = start == end ? start : "\(start)–\(end)"
            // Away from home, the home zone's times beside the local ones.
            if RecallText.homeTime(first, zoneID: startZone, home: home) != nil || RecallText.homeTime(last, zoneID: endZone, home: home) != nil {
                let a = RecallText.time(first, zoneID: home), b = RecallText.time(last, zoneID: home)
                span += " (" + RecallText.zoneName(home, at: first) + " " + (a == b ? a : "\(a)–\(b)") + ")"
            }
            parts.append(span)
        }
        parts.append(AppLanguage.photos(TripStatistics.grouped(photos), prefixed: true))
        if workspace.analysis != nil, !workspace.isAnalysisStale, let meters = statistics?.meters, let distance = TripStatistics.distanceText(meters) {
            parts.append(distance)
        }
        return parts.joined(separator: " · ")
    }
    @Environment(\.undoManager) private var undoManager
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(day.number)일차").font(ArchiveFont.title2)
                let hidden = store.hiddenOffRoutePhotoIDs
                let shown = store.itineraryPhotos(of: day, in: workspace).filter { !hidden.contains($0.id) }
                Text(RecallText.date(day.interval.start, zoneID: zone))
                    .font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText)
                    .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                // The town most of the day was spent in, when the place store named the day's spots; it
                // gives way before the date does.
                if let place = store.dayPlace(shown) {
                    Text("· " + place).font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText)
                        .lineLimit(1).truncationMode(.tail)
                }
                let photos = shown.count
                if photos > 0 {
                    Text(summary(photos: photos)).font(ArchiveFont.caption).monospacedDigit().foregroundStyle(ArchiveTheme.supportingText).lineLimit(1)
                }
                if let editing {
                    // Saving happens by itself; the word says where it stands.
                    Text(store.journalSaving ? String(localized: "저장 중…") : editing.isDirty ? "" : String(localized: "저장됨"))
                        .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText).lineLimit(1)
                }
                Spacer(minLength: 8)
                if dropTargeted {
                    Text("\(day.number)일차에서 놓을 자리 고르기")
                        .font(ArchiveFont.caption).monospacedDigit().foregroundStyle(Color.accentColor).lineLimit(1)
                }
                options
            }
            if !workspace.isHistorical, isSelectedDay { ItineraryMoveBar(store: store) }
            if !workspace.isHistorical { ItineraryNewRunBar(store: store, dayID: day.id) }
            if choosingModes, !workspace.isHistorical {
                RecallDayModeChoices(workspace: workspace, day: day, store: store) { choosingModes = false }
            }
            if editing != nil, !store.journalError.isEmpty {
                Label(store.journalError, systemImage: "exclamationmark.triangle").font(ArchiveFont.caption).foregroundStyle(.red)
                    .lineLimit(1).truncationMode(.tail).help(store.journalError)
            }
            // Closing with something unsaved asks here, in the itinerary: on the day being written, or on
            // the day in view when that day is not showing.
            if store.showsJournalCloseConfirmation, editing != nil || isSelectedDay, let draft = store.journalRecoveryDraft {
                let quit = store.journalWantsToQuit
                HStack(spacing: 10) {
                    Label("저장하지 않은 글이 있습니다", systemImage: "exclamationmark.circle").font(ArchiveFont.callout)
                        .help("저장한 내용과 이력은 그대로")
                    Spacer(minLength: 8)
                    Button("계속 편집") { store.showsJournalCloseConfirmation = false; store.journalWantsToQuit = false }
                    Button(quit ? String(localized: "버리고 종료") : String(localized: "버리고 닫기"), role: .destructive) { store.discardJournalEdits() }
                    Button(quit ? String(localized: "저장하고 종료") : String(localized: "저장하고 닫기")) { store.showsJournalCloseConfirmation = false; store.saveJournalEditor(close: true) }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.journalSavesWait || draft.hasInvalidNotebookEdits)
                }.controlSize(.small)
            }
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                Color(nsColor: .windowBackgroundColor)
                if dropTargeted { Color.accentColor.opacity(0.1) }
                Divider()
            }.padding(.horizontal, -bleed)
        }
        .dropDestination(for: JournalDragPayload.self) { payloads, _ in
            let items = payloads.map(\.text)
            guard !workspace.isHistorical, case .photos(let ids)? = try? JournalEditorDraft.dragItem(items) else { return false }
            select?()
            store.startItineraryMove(ids, on: day)
            return true
        } isTargeted: { targeted in
            dropTargeted = targeted && !workspace.isHistorical && !JournalDragDiagnostics.draggedPhotoIDs.isEmpty
        }
    }
    /// The day's record, open here or saved.
    private var hasRecord: Bool {
        editing != nil || store.journalState?.days.contains { $0.tripID == workspace.revision.trip.id && $0.day == day.id } == true
    }
    private var options: some View {
        Menu {
            Picker("사진 보기", selection: $photoLayout) {
                ForEach(RecallItineraryPhotoLayout.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.inline)
            if !workspace.isHistorical {
                Divider()
                // Modes not taken this day: no hop of the day opens with one, and its route is worked out again.
                // A menu closes on every choice, so the choices open under the bar and stay there.
                Button("이날 타지 않은 이동 수단…") { choosingModes = true }
                Button("사진 묶음 처음대로 되돌리기 (글은 남김)") { realign() }.disabled(!hasRecord || store.journalOpening)
                if let draft = editing, draft.notebook != nil { restoreMenu(draft) }
            }
        } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("이날 기록 옵션")
            .accessibilityLabel("이날 기록 옵션")
    }
    /// 사진 묶음 처음대로 되돌리기 (글은 남김): the day's photo blocks are rebuilt from the app's own grouping
    /// in capture order. Blocks the owner made come apart (one with writing stays as a note) and every note
    /// stays in front of the photo it was with. Photo times, places, day placements and routes are not
    /// touched. Undoable.
    private func realign() {
        store.startInlineJournal(day, insert: nil, before: nil, undoManager: undoManager) { draft in
            Task { @MainActor in
                let timeline = await store.journalTimeline(photoIDs: draft.photoIDs, zoneID: draft.day.timeZoneID)
                // The record closed or another opened meanwhile: that one is left as it is.
                guard store.journalEditorDraft === draft else { return }
                do { try draft.resetToTimeline(timeline, undoManager: undoManager); store.journalError = "" }
                catch { store.journalError = error.localizedDescription }
            }
        }
    }
    /// 원래대로 복원: the day as it first was and as it was before this writing began, then earlier saves
    /// (thinned, newest first). Choosing one goes on writing from it.
    private func restoreMenu(_ draft: JournalEditorDraft) -> some View {
        let points = store.journalRestorePoints
        let named = points.filter { $0.role != .saved }, saved = points.filter { $0.role == .saved }
        let now = Date()
        func item(_ point: (revision: JournalRevision, role: JournalRestorePoints.Role)) -> some View {
            let time = JournalRestorePoints.timeText(point.revision.createdAt, now: now)
            let title = switch point.role {
            case .first: String(localized: "처음 상태 · \(String(describing: time))")
            case .beforeSession: String(localized: "이번 편집을 시작하기 전 · \(String(describing: time))")
            case .saved: "\(time) · \(JournalText.origin(point.revision.origin))"
            }
            return Button(title) { store.restoreJournalInItinerary(point.revision, undoManager: undoManager) }
        }
        return Menu("원래대로 복원") {
            ForEach(named, id: \.revision.id) { item($0) }
            if !named.isEmpty, !saved.isEmpty { Divider() }
            ForEach(saved, id: \.revision.id) { item($0) }
        }
        .disabled(points.isEmpty || draft.isDirty || store.journalSaving)
    }
}

/// A day's hop lines where the itinerary shows them (`RecallShownHops`).
private typealias ShownHops = RecallShownHops<RecallHop>

/// One piece of an itinerary block (`RecallItineraryBlocks`): the block's container is drawn piece by
/// piece, each reaching down over the list's spacing to the next, so a block reads as one unit. A box means
/// stayed, a line means moved (`RecallItineraryLook`): a place's block is a quiet rounded card; a move's has
/// no card, only a rail down its leading edge in the map's line for the move, recorded, inferred or
/// unconfirmed, so its header needs no swatch. One shape whether in a block or not (`piece` nil), so a row
/// joining or leaving a block keeps its identity and state. Photos dragged over any piece light the whole block.
struct RecallBlockBox: ViewModifier {
    /// The itinerary's spacing between pieces, which the container bridges.
    static let spacing: CGFloat = 24
    let piece: RecallItineraryBlocks.Piece?
    /// The block, for the drag over it.
    let key: String?
    let store: ArchiveStore
    /// A place's block or a move's; nil outside a block.
    let kind: RecallItineraryBlocks.Kind?
    /// A move's line on the map, read where the rail is drawn, so a line that changes redraws only the rail.
    var look: (@MainActor () -> RecallHopLook)? = nil
    func body(content: Content) -> some View {
        let top = piece == .whole || piece == .top, bottom = piece == .whole || piece == .bottom
        content
            .padding(.horizontal, piece == nil ? 0 : 10)
            .padding(.top, top ? 10 : 0)
            .padding(.bottom, bottom ? 10 : 0)
            .background(alignment: .top) {
                RecallBlockFill(piece: piece, key: key, store: store, kind: kind, look: look)
                    .padding(.bottom, piece == nil || bottom ? 0 : -Self.spacing)
            }
    }
}

/// A block piece's card or rail, read in a view of its own so a drag coming and going, or a move's line
/// changing, redraws only these. A drag over a block tints it whichever kind it is.
private struct RecallBlockFill: View {
    let piece: RecallItineraryBlocks.Piece?
    let key: String?
    let store: ArchiveStore
    let kind: RecallItineraryBlocks.Kind?
    let look: (@MainActor () -> RecallHopLook)?
    var body: some View {
        let top: CGFloat = piece == .whole || piece == .top ? 10 : 0, bottom: CGFloat = piece == .whole || piece == .bottom ? 10 : 0
        let over = key.map { key in store.itinerary.blockDrop.contains { $0.hasPrefix(key + "#") } } ?? false
        let decoration = piece == nil ? nil : kind.map { RecallItineraryLook.decoration($0, look: $0 == .move ? look?() : nil) }
        ZStack(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top)
                .fill(over ? Color.accentColor.opacity(0.14) : decoration == .fill ? Color.primary.opacity(0.04) : .clear)
            if case .rail(let line)? = decoration {
                // As the legend's swatch draws the line: an unconfirmed one faint.
                RecallBlockRail()
                    .stroke(Color.primary.opacity(line == .unknown ? 0.45 : 0.8), style: RecallItineraryLook.railStroke(line))
                    .frame(width: RecallItineraryLook.railWidth)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A move block's rail: one straight line down the middle of its frame, from top to bottom.
private struct RecallBlockRail: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.move(to: CGPoint(x: rect.midX, y: rect.minY)); $0.addLine(to: CGPoint(x: rect.midX, y: rect.maxY)) }
    }
}

/// Photos let go anywhere on a block's piece go into the block (`drop`); while they are over it, the whole
/// block is lit. A block's own gaps and strips inside it keep their own landing.
private struct RecallBlockDrop: ViewModifier {
    /// The block and this piece of it; nil outside a block.
    let key: String?
    let store: ArchiveStore
    let enabled: Bool
    let drop: ([UUID]) -> Bool
    /// One shape in a block or not, so a row joining or leaving a block keeps its state: outside one it
    /// takes nothing.
    func body(content: Content) -> some View {
        content.dropDestination(for: JournalDragPayload.self) { payloads, _ in
            guard enabled, key != nil, case .photos(let ids)? = try? JournalEditorDraft.dragItem(payloads.map(\.text)) else { return false }
            store.itinerary.blockDrop = []
            let landed = drop(ids)
            JournalDragDiagnostics.result(accepted: landed)
            return landed
        } isTargeted: { over in
            guard let key else { return }
            if over, enabled, !JournalDragDiagnostics.draggedPhotoIDs.isEmpty { store.itinerary.blockDrop.insert(key) }
            else if store.itinerary.blockDrop.contains(key) { store.itinerary.blockDrop.remove(key) }
        }
    }
}

/// What the pieces of a day's itinerary read, worked out once per drawing of the day.
private struct RecallDayPieces {
    let rows: [RecallReadingRow]
    let runs: RecallDayRuns
    let runOfRow: [Int: Int]
    let groups: RecallItineraryGroups.Layout
    let table: RecallItineraryBlocks.Table
    let shown: ShownHops
    /// The day's runs the owner joined and its rides (`RecallItineraryGroups.ownerRuns`, `rides`): each one
    /// line, as joined flights are.
    let rides: [RecallMoveRun]
    /// The day's hops and rows as the rides read them, and the stays the analysis found in the day, for the
    /// owner's 합치기 and 나누기.
    let legs: [RecallItineraryGroups.Leg]
    let reading: [RecallItineraryGroups.Row]
    let visits: [DateInterval]
    let places: [Int: [RecallPlaceItem]]
    let placements: (before: [Int: [JournalCell]], end: [JournalCell])
    let blocks: RecallDayBlocks
    let gaps: RecallDayGaps
    let stageable: Set<UUID>
    /// The photos a route drawn in each gap runs between (`RecallGapRoute.Table`).
    let gapEnds: RecallGapRoute.Table
    /// The rows' landmark guesses and which rows ask about them (`RecallLandmarkRuns`).
    let landmarks: RecallDayLandmarks
}

/// The soft accent behind the row the map just sent the owner to. Read in a view of its own, so the
/// accent coming and going redraws the one row and not the whole day.
private struct RecallLitMark: View {
    let row: String
    let store: ArchiveStore
    var body: some View {
        if store.itinerary.litRow == row {
            RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.18)).padding(-6)
                .allowsHitTesting(false).accessibilityHidden(true).transition(.opacity)
        }
    }
}

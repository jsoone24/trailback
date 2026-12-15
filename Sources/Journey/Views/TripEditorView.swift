import SwiftUI
import JourneyCore

struct TripDraft: Identifiable {
    let id = UUID()
    let existingTripID: UUID?
    let title: String
    let start: Date
    let end: Date
    /// The trip's own zone: where it set out from, and the clock of a photo with no zone of its own.
    /// It is kept as saved; the days themselves follow where the traveller was.
    let zone: String
    /// The zones the first and last dates are read in: where the first day and the last day were spent,
    /// once the open trip's days are worked out (`localDays`); otherwise the trip's own zone.
    let startZone: String
    let endZone: String
    let localDays: Bool
    let photoIDs: Set<UUID>
    let sourceIDs: Set<UUID>
    let destinationNavigation: String
    let periodProposal: RecallPeriodProposal?
    /// False for a new trip with no evidence-based period: the editor starts with no dates
    /// instead of quietly proposing today.
    let periodKnown: Bool
    /// Modes the owner says were not used on this trip, as saved; nil when they are not loaded
    /// (the editor then leaves them as they are).
    let unusedModes: Set<TravelMode>?
    /// The saved modes of the trip being edited, known only when it is the trip that is open. For
    /// any other trip they are not loaded (nil): the editor hides the row and writes nothing, so a
    /// change of name or period never clears what was saved.
    static func loadedUnusedModes(editing tripID: UUID?, workspace: TripWorkspace?) -> Set<TravelMode>? {
        guard let tripID, let workspace, workspace.revision.trip.id == tripID else { return nil }
        return workspace.unusedModes
    }
    init(existing: TripRevision?, start: Date, end: Date, zone: String? = nil, periodZones: (start: String, end: String)? = nil, photos: [UUID], sources: [UUID], destinationNavigation: String = "trips", periodProposal: RecallPeriodProposal? = nil, periodKnown: Bool = true, unusedModes: Set<TravelMode>? = nil) {
        self.unusedModes = existing == nil ? [] : unusedModes
        self.destinationNavigation = destinationNavigation
        self.periodKnown = existing != nil || periodKnown
        self.periodProposal = existing == nil ? periodProposal : nil
        existingTripID = existing?.trip.id; title = existing?.trip.title ?? ""
        self.start = existing?.trip.start ?? start; self.end = existing?.trip.end ?? end
        // A saved zone this system does not know would refuse every save, and nothing here can change it.
        self.zone = [existing?.trip.timeZoneID, zone].compactMap { $0 }.first { TimeZone(identifier: $0) != nil } ?? TimeZone.current.identifier
        startZone = periodZones?.start ?? self.zone; endZone = periodZones?.end ?? self.zone; localDays = periodZones != nil
        photoIDs = Set(existing?.trip.photoIDs ?? photos); sourceIDs = Set(existing?.trip.evidenceSourceIDs ?? sources)
    }
}

struct TripEditorView: View {
    let draft: TripDraft
    let store: ArchiveStore
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var start: Date
    @State private var end: Date
    @State private var selection: TripEditorPhotoSelection
    @State private var sourceIDs: Set<UUID>
    @State private var periodEntered: Bool
    @State private var unusedModes: Set<TravelMode>
    /// The library read once in the background, so moving a date only compares times.
    @State private var catalog: TripPhotoPeriodCatalog?
    /// Off once the photo times are read, or when there is no library to read them from.
    @State private var counting = true
    /// The grid's photos in library order: the period's, the trip's and those the owner picked.
    @State private var shownPhotos: [PhotoRecord] = []
    /// This editor asked for its save; until then, work under way is someone else's.
    @State private var saving = false
    init(draft: TripDraft, store: ArchiveStore) {
        self.draft = draft; self.store = store
        _periodEntered = State(initialValue: draft.periodKnown)
        _unusedModes = State(initialValue: draft.unusedModes ?? [])
        _title = State(initialValue: draft.title); _start = State(initialValue: draft.start); _end = State(initialValue: draft.end)
        _selection = State(initialValue: TripEditorPhotoSelection(saved: draft.photoIDs)); _sourceIDs = State(initialValue: draft.sourceIDs)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.existingTripID == nil ? String(localized: "새 여행") : String(localized: "여행 편집")).font(ArchiveFont.title2)
            Form {
                TextField("이름", text: $title)
                if periodEntered {
                    DatePicker("시작", selection: $start, displayedComponents: .date)
                        .environment(\.timeZone, startTimeZone)
                    DatePicker("종료", selection: $end, displayedComponents: .date)
                        .environment(\.timeZone, endTimeZone)
                    if let periodNote {
                        Text(periodNote).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                    }
                    // What the dates do to the trip's photos, as they are moved.
                    if let summary = selection.summary ?? (counting ? String(localized: "사진 세는 중…") : nil) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(summary).font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText).monospacedDigit()
                            Spacer(minLength: 0)
                            if selection.isChanged { Button("선택 되돌리기", action: revertSelection) }
                        }
                    }
                } else {
                    LabeledContent("기간") { Button("날짜 입력") { periodEntered = true } }
                }
                if draft.unusedModes != nil {
                    LabeledContent("이 여행에서 타지 않은 이동 수단") {
                        HStack(spacing: 12) {
                            ForEach(TripTravelFacts.choices, id: \.self) { mode in
                                Toggle(RecallUnknownHopText.choiceTitle(mode), isOn: $unusedModes[contains: mode])
                            }
                        }
                    }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    DisclosureGroup("위치 기록 · \(sourceIDs.count)개") {
                        VStack(alignment: .leading, spacing: 12) {
                            if store.evidenceSources.isEmpty { Text("가져온 위치 기록 없음").font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText) }
                            ForEach(store.evidenceSources) { source in
                                Toggle("\(ArchiveText.evidenceTitle(source.title)) · \(source.pointCount)개", isOn: $sourceIDs[contains: source.id])
                            }
                        }.padding(.top, 8)
                    }
                    Divider().padding(.vertical, 8)
                    HStack {
                        Text("사진 \(selection.photoIDs.count)장").font(ArchiveFont.headline).monospacedDigit()
                        Spacer()
                        Button("선택 해제", action: clearSelection).disabled(selection.photoIDs.isEmpty)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 200), spacing: 12, alignment: .top)], spacing: 16) {
                        ForEach(shownPhotos) { photo in
                            PhotoTileView(photo: photo, store: store, selectionOverride: selection.photoIDs.contains(photo.id), showsSelectionMark: true) {
                                selection.toggle(photo.id)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 200, idealHeight: 310, maxHeight: 340)
            HStack {
                if saving, store.isBusy {
                    ProgressView().controlSize(.small)
                    Text("저장 중…").font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText)
                } else if store.isBusy {
                    // Other work, such as the route being worked out, runs first.
                    Text("앞 작업 진행 중").font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText)
                } else if let saveBlocker {
                    Text(saveBlocker).font(ArchiveFont.callout).foregroundStyle(ArchiveTheme.supportingText)
                }
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(draft.existingTripID == nil ? String(localized: "만들기") : String(localized: "저장"), action: save)
                    .keyboardShortcut(.defaultAction).disabled(saveBlocker != nil || store.isBusy)
            }
        }.padding(24).frame(width: 620)
        // A save that failed leaves the editor open: whatever runs next is not this editor's save.
        .onChange(of: store.isBusy) { if !store.isBusy { saving = false } }
        .onChange(of: periodInput) { applyPeriod() }
        .task { await loadCatalog() }
    }
    /// Beside the disabled save button: what is still missing.
    private var saveBlocker: String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(localized: "이름 없음") }
        if !periodEntered { return String(localized: "기간 없음") }
        if end < start { return String(localized: "종료가 시작보다 빠름") }
        return nil
    }

    private var startTimeZone: TimeZone { TimeZone(identifier: draft.startZone) ?? TimeZone(identifier: draft.zone) ?? .gmt }
    private var endTimeZone: TimeZone { TimeZone(identifier: draft.endZone) ?? TimeZone(identifier: draft.zone) ?? .gmt }
    /// The whole days picked: the first date where the trip began, the last where it ended.
    private var savedPeriod: (start: Date, end: Date) {
        TripPeriodDays.period(start: start, end: end, startZone: startTimeZone, endZone: endTimeZone, saved: (draft.start, draft.end))
    }
    /// The dates as entered; nil before there are any.
    private var periodInput: [Date]? { periodEntered ? [start, end] : nil }

    private func save() {
        let period = savedPeriod
        saving = true
        store.saveTrip(draft, title: title, start: period.start, end: period.end, zone: draft.zone, photoIDs: selection.photoIDs,
            sourceIDs: sourceIDs, unusedModes: draft.unusedModes == nil ? nil : unusedModes)
    }
    private func revertSelection() { selection.revert() }
    private func clearSelection() { selection.clear(Set(shownPhotos.map(\.id))) }

    /// Reads every photo's time once, away from the screen, then applies the dates.
    private func loadCatalog() async {
        guard let snapshot = store.snapshot else { counting = false; return }
        let saved = draft.photoIDs
        shownPhotos = snapshot.photos.filter { saved.contains($0.id) }
        let tripID = draft.existingTripID
        let zones = [TimeZone(identifier: draft.zone), .current].compactMap { $0 }
        let made = await Task.detached(priority: .userInitiated) {
            TripPhotoPeriodCatalog.make(photos: snapshot.photos, temporal: snapshot.temporal, trips: snapshot.trips, tripID: tripID,
                members: saved, zones: zones)
        }.value
        guard !Task.isCancelled else { return }
        catalog = made
        counting = false
        applyPeriod()
    }
    /// The dates as they stand now decide which photos join and leave; the grid shows the period's photos.
    private func applyPeriod() {
        guard let catalog, let photos = store.snapshot?.photos else { return }
        let period = savedPeriod
        let previous = draft.existingTripID == nil ? nil : DateInterval(start: draft.start, end: max(draft.start, draft.end))
        selection.periodChanged(periodEntered && end >= start
            ? catalog.delta(members: draft.photoIDs, previous: previous, start: period.start, end: period.end) : nil)
        shownPhotos = photos.filter { selection.shows($0.id) }
    }

    /// Where the suggested period came from, while it is still as suggested; otherwise how the days are
    /// counted, when the dates are read that way (the open trip, its days worked out).
    private var periodNote: String? {
        let counting = draft.localDays ? String(localized: "날짜는 그날 있던 곳의 시각으로 세고, 사진마다 시간대는 자동으로 읽습니다.") : nil
        guard let proposal = draft.periodProposal, start == draft.start, end == draft.end else { return counting }
        switch proposal.basis {
        case .photoClocks: return String(localized: "제안: 사진 \(String(describing: proposal.knownPhotoCount))장의 촬영 기간")
        case .locationEvidence: return String(localized: "제안: 위치 기록 기간")
        case .noKnownTimes, .rangeTooWide: return counting
        }
    }
}

private extension Set {
    /// Membership as a value a toggle can bind to.
    subscript(contains element: Element) -> Bool {
        get { contains(element) }
        set { if newValue { insert(element) } else { remove(element) } }
    }
}

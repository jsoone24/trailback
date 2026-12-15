import SwiftUI
import JourneyCore

/// A place field written in the itinerary itself: the places that match as the owner types, the best first
/// (the airports around a flight, then the offline place store, Apple only when allowed, then the point
/// itself). Return takes the first, ↑/↓ move between them (and to a last entry such as 지도에서 고르기),
/// Esc stops. What a choice does is the caller's: a 위치's name (`RecallPlaceStopNameField`) or a move's
/// end (the move header's 출발/도착 위치).
struct RecallPlaceSearchField: View {
    let store: ArchiveStore
    var prompt = String(localized: "위치 이름")
    /// The text the field opens with.
    let initial: String
    /// The name the place has now: Return on it, unchanged, closes the field and changes nothing.
    let unchanged: String?
    /// Where the places are searched around.
    let near: GeoCoordinate?
    let byFlight: Bool
    /// Which of the places found the list shows.
    var lists: (RecallPlaceStopCandidate, _ query: String) -> Bool = { _, _ in true }
    /// A last entry after the places found, which the list always shows.
    var trailing: (title: String, detail: String, action: () -> Void)? = nil
    /// A place taken from the list.
    let take: (RecallPlaceStopCandidate) -> Void
    /// A name typed with no place taken for it.
    let typed: (String) -> Void
    /// Esc, or Return on the name unchanged or on nothing.
    let cancel: () -> Void
    /// The field went away, however it closed.
    var disappeared: () -> Void = {}
    @State private var query = ""
    @State private var candidates: [RecallPlaceStopCandidate] = []
    /// The text `candidates` were found for: Return never takes a place found for earlier text.
    @State private var candidatesQuery: String?
    @State private var highlighted = 0
    /// ↑/↓ chose one of the entries shown.
    @State private var picked = false
    /// Return came before the places for this text: it is answered once they are found.
    @State private var submitted = false
    @FocusState private var focused: Bool

    private var shown: [RecallPlaceStopCandidate] { Array(candidates.prefix(6)) }
    private var entries: Int { shown.count + (trailing == nil ? 0 : 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(prompt, text: $query)
                .textFieldStyle(.roundedBorder).font(ArchiveFont.body).frame(maxWidth: 280)
                .focused($focused)
                .onSubmit(choose)
                .onExitCommand(perform: cancel)
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .accessibilityLabel(prompt)
            if entries > 0 {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, candidate in
                        entry(candidate.name == RecallHopEndTarget.mapPointName ? String(localized: "지도에서 찍은 자리") : candidate.name, original: candidate.original,
                              detail: candidate.detail, lit: index == highlighted) { take(candidate) }
                    }
                    if let trailing {
                        entry(trailing.title, detail: trailing.detail, lit: picked && highlighted == shown.count, action: trailing.action)
                    }
                }.frame(maxWidth: 280, alignment: .leading)
            }
        }
        .onAppear { query = initial }
        // Focus once the row is laid out: set while the control that opened it still holds it, it does not take.
        .task {
            try? await Task.sleep(for: .milliseconds(80))
            focused = true
        }
        .onDisappear(perform: disappeared)
        .onChange(of: query) { picked = false; submitted = false }
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let found = await store.placeStopCandidates(query, near: near, byFlight: byFlight)
            guard !Task.isCancelled else { return }
            candidates = found.filter { lists($0, query) }; candidatesQuery = query; highlighted = 0; picked = false
            if submitted { submitted = false; choose() }
        }
    }

    /// One entry of the list: its name, the place's own (local) name after it more quietly, and its detail.
    private func entry(_ name: String, original: String? = nil, detail: String, lit: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                RecallText.paired(name, original: original).font(ArchiveFont.callout).lineLimit(1)
                Text(detail).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(lit ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 4))
            .contentShape(.rect)
        }.buttonStyle(.plain)
    }
    private func move(_ step: Int) -> KeyPress.Result {
        guard entries > 0 else { return .ignored }
        highlighted = min(max(0, highlighted + step), entries - 1)
        picked = true
        return .handled
    }
    private func choose() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // The name it has, unchanged: it stays as it is.
        if let unchanged, text == unchanged.trimmingCharacters(in: .whitespacesAndNewlines), !picked { cancel(); return }
        // The last entry, when ↑/↓ went to it.
        if picked, highlighted == shown.count, let trailing { trailing.action(); return }
        // The first place found for this very text, or the one picked with ↑/↓; else the typed name.
        if picked || candidatesQuery == query, shown.indices.contains(highlighted) { take(shown[highlighted]); return }
        guard !text.isEmpty else { cancel(); return }
        // Typed faster than the search: Return waits for the places found for this text.
        if !picked, candidatesQuery != query { submitted = true; return }
        typed(text)
    }
}

/// The name field of a 위치: the places that match as the owner types. Esc stops (a stop made a moment
/// ago goes again).
struct RecallPlaceStopNameField: View {
    let stop: TripPlaceStop
    let store: ArchiveStore
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let provisional = store.placeStopState.provisional.contains(stop.id)
        // A map click's saved name ("지도에서 찍은 자리") opens in the reader's language, and Return on it changes nothing.
        let name = stop.name.trimmingCharacters(in: .whitespacesAndNewlines) == "지도에서 찍은 자리" ? stop.title : stop.name
        RecallPlaceSearchField(store: store, initial: provisional ? "" : name, unchanged: provisional ? nil : name,
            near: stop.coordinate, byFlight: stop.kind == .airportTerminal || store.placeStopIsByFlight(at: stop.time)) { candidate in
            store.choosePlaceStopCandidate(candidate, for: stop.id, undoManager: undoManager)
        } typed: { text in
            store.placeStopState.provisional.remove(stop.id)
            store.placeStopState.naming = nil
            store.renamePlaceStop(stop.id, to: text, undoManager: undoManager)
        } cancel: {
            store.cancelNamingPlaceStop(stop.id, undoManager: undoManager)
        } disappeared: {
            // Closed without a name or a place: a stop kept on screen only goes.
            store.discardUnsavedPlaceStop(stop.id)
        }
    }
}

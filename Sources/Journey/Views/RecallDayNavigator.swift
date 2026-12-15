import SwiftUI
import JourneyCore

struct RecallDayNavigator: View {
    let days: [TripRecallDay]
    let journalDays: Set<String>
    let selected: TripRecallDay
    let select: (TripRecallDay) -> Void
    /// Photos each day shows, by day id.
    var photoCounts: [String: Int] = [:]
    /// The store takes photos dropped on a day, when the app provides it. A trip's chapters stay stored
    /// but are not shown in 1.0.
    @Environment(ArchiveStore.self) private var store: ArchiveStore?
    @FocusState private var hasFocus: Bool
    /// Folded days opened by photos dragged over them, so each can take the drop; they fold again once
    /// another day is chosen.
    @State private var unfolded: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            writingCount.padding(.vertical, 4)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 4) {
                        ForEach(entries) { entry in
                            switch entry {
                            case .day(let day):
                                dayButton(day) {
                                    VStack(spacing: 1) {
                                        Text("\(day.number)일차").font(ArchiveFont.headline)
                                        dateLine(day)
                                        photoCount(day)
                                    }.frame(maxWidth: .infinity).padding(.vertical, 6)
                                    // Clear of the day's colour bar, which would otherwise cover the first digit.
                                    .padding(.leading, 6)
                                }
                                .id(day.id)
                            case .empty(let run):
                                emptyRun(run) {
                                    Text(emptyTitle(run)).font(ArchiveFont.caption).frame(maxWidth: .infinity).padding(.vertical, 4)
                                }
                            }
                        }
                    }.padding(.vertical, 4).padding(.horizontal, 8)
                }
                .scrollIndicators(.hidden)
                .mask { edgeFade }
                .onChange(of: selected.id, initial: true) { proxy.scrollTo(selected.id, anchor: .center) }
            }
        }
        .frame(width: 96)
        .focusable().focused($hasFocus).focusEffectDisabled()
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .accessibilityElement(children: .contain).accessibilityLabel("여행 일차 선택")
        .onChange(of: selected.id) { unfolded = [] }
    }
    // MARK: Days

    /// A day in the strip, or a run of three or more days with nothing in them, shown as one.
    private enum Entry: Identifiable {
        case day(TripRecallDay)
        case empty([TripRecallDay])
        var id: String {
            switch self {
            case .day(let day): day.id
            case .empty(let run): "empty:" + (run.first?.id ?? "")
            }
        }
    }
    /// Days without photos or writing fold into one entry three at a time or more. The selected day and
    /// the strip of a trip still opening (no counts yet) never fold.
    private var entries: [Entry] {
        guard !photoCounts.isEmpty else { return days.map { .day($0) } }
        var result: [Entry] = [], run: [TripRecallDay] = []
        func flush() {
            if run.count >= 3 { result.append(.empty(run)) } else { result += run.map { .day($0) } }
            run = []
        }
        for day in days {
            let folds = photoCounts[day.id] == 0 && !journalDays.contains(day.id) && day.id != selected.id
                && !unfolded.contains(day.id)
            if folds { run.append(day) } else { flush(); result.append(.day(day)) }
        }
        flush()
        return result
    }
    private func emptyTitle(_ run: [TripRecallDay]) -> String {
        String(localized: "\(String(describing: run.first?.number ?? 0))–\(String(describing: run.last?.number ?? 0))일차")
    }
    /// A folded run opens on its first day. Photos dragged over it unfold it, so they can go to any of its days.
    private func emptyRun(_ run: [TripRecallDay], @ViewBuilder _ content: () -> some View) -> some View {
        Button { if let first = run.first { select(first); hasFocus = true } } label: {
            content().foregroundStyle(ArchiveTheme.supportingText).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(emptyTitle(run)), 사진 없음")
        .dropDestination(for: JournalDragPayload.self) { _, _ in false } isTargeted: { over in
            if over, store != nil { unfolded.formUnion(run.map(\.id)) }
        }
    }
    /// A day, with a bar in the colour its lines and photos have on the maps.
    private func dayButton(_ day: TripRecallDay, @ViewBuilder _ content: () -> some View) -> some View {
        Button { select(day); hasFocus = true } label: {
            content()
                .overlay(alignment: .leading) {
                    Capsule().fill(RecallMapStyle.color(day: day.number))
                        .frame(width: 3).padding(.vertical, 8).padding(.leading, 3)
                        .accessibilityHidden(true)
                }
                .background(selected.id == day.id ? Color.teal.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(selected.id == day.id ? Color.teal : .clear, lineWidth: hasFocus && selected.id == day.id ? 3 : 2) }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label(day))
        .accessibilityAddTraits(selected.id == day.id ? [.isSelected] : [])
        .modifier(RecallDayStripDrop(day: day, store: store) { select(day) })
    }
    /// "6.17 수", with a dot when the day has the owner's writing.
    private func dateLine(_ day: TripRecallDay) -> some View {
        let date = RecallText.stripDate(day.displayDate)
        return HStack(spacing: 3) {
            Text(date.weekday.isEmpty ? date.day : "\(date.day) \(date.weekday)")
            if journalDays.contains(day.id) {
                Circle().fill(Color.teal).frame(width: 5, height: 5).accessibilityHidden(true)
            }
        }.font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText).lineLimit(1).minimumScaleFactor(0.75)
    }
    /// "120장": the day's photo count, as words.
    @ViewBuilder private func photoCount(_ day: TripRecallDay) -> some View {
        if let count = photoCounts[day.id] {
            Text(count > 0 ? AppLanguage.photos(count.formatted()) : String(localized: "사진 없음"))
                .font(ArchiveFont.caption).monospacedDigit().foregroundStyle(ArchiveTheme.supportingText).lineLimit(1)
                .minimumScaleFactor(0.75)
                .accessibilityHidden(true)
        }
    }
    /// "일기 3/7일": days written of the days with something to write about, as a count only. Not
    /// "기록", which on this screen also means a recorded location.
    @ViewBuilder private var writingCount: some View {
        if !photoCounts.isEmpty {
            let writing = TripStatistics.writing(days: days, photoCounts: photoCounts, writtenDayIDs: journalDays)
            Text("일기 \(writing.written)/\(AppLanguage.days(writing.of))")
                .font(ArchiveFont.caption).monospacedDigit().foregroundStyle(ArchiveTheme.supportingText).fixedSize()
                .accessibilityLabel("일기를 쓴 날 \(AppLanguage.days(writing.of)) 중 \(writing.written)일")
        }
    }
    /// The column's ends fade, so a column that scrolls on says so.
    private var edgeFade: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 14)
        }
    }
    private func label(_ day: TripRecallDay) -> String {
        String(localized: "\(String(describing: day.number))일차, \(String(describing: day.displayDate))") + (photoCounts[day.id].map { String(localized: ", 사진 \(String(describing: $0))장") } ?? "")
            + (journalDays.contains(day.id) ? String(localized: ", 일기 있음") : "")
    }
    private func move(_ delta: Int) {
        let index = selected.number - 1 + delta
        if days.indices.contains(index) { select(days[index]); hasFocus = true }
    }
}

/// A day in the strip takes photos dragged from the itinerary: letting go there makes it the selected
/// day and moves them in it (일정에서 옮기기), where its gaps show where they can land.
private struct RecallDayStripDrop: ViewModifier {
    let day: TripRecallDay
    let store: ArchiveStore?
    let select: () -> Void
    @State private var targeted = false
    func body(content: Content) -> some View {
        if let store {
            content
                .overlay { if targeted { RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.15)).allowsHitTesting(false) } }
                .dropDestination(for: JournalDragPayload.self) { payloads, _ in
                    guard case .photos(let ids)? = try? JournalEditorDraft.dragItem(payloads.map(\.text)) else { return false }
                    select()
                    store.startItineraryMove(ids, on: day)
                    return true
                } isTargeted: { targeted = $0 }
        } else {
            content
        }
    }
}

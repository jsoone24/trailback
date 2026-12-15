import SwiftUI
import JourneyCore

struct RecallVerticalTimelineView: View {
    let workspace: TripWorkspace
    let days: [TripRecallDay]
    let selectedDayID: String
    let scrollTarget: String?
    let scrollRequest: UUID
    let store: ArchiveStore
    let showAirportComparison: (AirportPhotoClockComparison, TripRecallDay) -> Void
    let inspectMovement: (UUID, TripRecallDay) -> Void
    let visibleDay: (TripRecallDay)->Void
    /// The day whose content is under the top of the list, measured from each day's own frame.
    @State private var topDayID: String?
    /// Where each built day's content begins in the list, read without redrawing the list.
    @State private var dayStarts = RecallDayStarts()
    /// The day last handed to `visibleDay`, and the pending hand-over while the list still moves.
    @State private var reportedDayID: String?
    @State private var reporting: Task<Void, Never>?
    /// Each day's pinned header height, so a row revealed in that day clears its header.
    @State private var headerHeights: [String: CGFloat] = [:]
    /// The days the owner can see part of now: a photo the map asks for in one of them needs no jump to
    /// its day, only (if it is off screen) to its row.
    @State private var daysOnScreen = RecallOnScreen()
    /// When the list last jumped to a day for the map (or was built), so the list settling there is not
    /// taken for the owner scrolling.
    @State private var jumpedAt = Date.now
    @State private var jumping: Task<Void, Never>?
    /// The list begins at this day. A far day chosen in the strip or on the map starts the list there:
    /// a lazy list estimates the days before a far target and lands short, so it is not asked to.
    @State private var startDayID: String?
    /// A new list for each jump: it opens at the top of its first day, wherever the old one had scrolled.
    @State private var listKey = 0
    /// This list of days, for which of the map's requests its days still answer: a list built anew
    /// (another trip, coming back to the trip, the other layout) does not answer one already answered.
    @State private var revealHost = UUID().uuidString
    /// The day before is joining the list: the list is not shown, and reports no day, until it rests
    /// again where the owner was.
    @State private var rejoining = false
    /// Whether the pointer is over the list, and the scroll-wheel watch that opens the day before.
    @State private var wheel = RecallWheelWatch()
    /// Hands each day the way to become the selected one; the same object on every redraw, so a day
    /// whose own inputs did not change is not drawn again.
    @State private var daySelector = RecallDaySelector()
    init(workspace: TripWorkspace, days: [TripRecallDay], selectedDayID: String, scrollTarget: String?, scrollRequest: UUID,
         store: ArchiveStore, showAirportComparison: @escaping (AirportPhotoClockComparison, TripRecallDay) -> Void,
         inspectMovement: @escaping (UUID, TripRecallDay) -> Void, visibleDay: @escaping (TripRecallDay) -> Void) {
        self.workspace = workspace; self.days = days; self.selectedDayID = selectedDayID
        self.scrollTarget = scrollTarget; self.scrollRequest = scrollRequest; self.store = store
        self.showAirportComparison = showAirportComparison; self.inspectMovement = inspectMovement; self.visibleDay = visibleDay
        // The list opens on the day the trip was left on. It begins at that day, so nothing before it
        // is measured; scrolling up past its top brings the day before into the list.
        let opensLater = days.first?.id != selectedDayID && days.contains { $0.id == selectedDayID }
        _startDayID = State(initialValue: opensLater ? selectedDayID : nil)
        _topDayID = State(initialValue: opensLater ? selectedDayID : nil)
        _reportedDayID = State(initialValue: selectedDayID)
    }
    private var startIndex: Int { startDayID.flatMap { id in days.firstIndex { $0.id == id } } ?? 0 }
    private var shownDays: ArraySlice<TripRecallDay> { days[min(startIndex, max(days.count - 1, 0))...] }
    /// The day at the top of the list.
    private var shownDayID: String? { topDayID }
    /// How far below the top of the list a day's content must reach to count as the day shown there:
    /// just under its pinned header.
    private static let topLine: CGFloat = 72
    /// The selected day, when it is there for a photo the map asked the itinerary for that is still the
    /// selected photo and that the list has not brought into view yet.
    private var pendingFocusDay: TripRecallDay? {
        guard let focus=store.itineraryPhotoFocus, focus.photoID == store.selectedPhotoID, focus.token != store.itinerary.answeredDayFocus,
              let day=store.recallDay(ofPhoto:focus.photoID,in:workspace,days:days), day.id == selectedDayID else { return nil }
        return day
    }
    /// Brings a day to the top of the list. Days not built yet are only estimated, so one jump to a
    /// far day lands short: jump again, a few times at most, until that day is the one at the top.
    private func jump(to dayID: String, _ proxy: ScrollViewProxy) {
        jumping?.cancel()
        reportedDayID = dayID
        jumpedAt = .now
        // Any day but the one shown at the top: the list simply begins at that day. Scrolling there
        // lands short even for the next day, whose start lies past the unbuilt rest of a long day.
        if let target = days.firstIndex(where: { $0.id == dayID }) {
            let top = topDayID.flatMap { id in days.firstIndex { $0.id == id } } ?? startIndex
            // Also the first day itself once the owner has scrolled away from its start.
            let scrolledAway = (dayStarts.minY[dayID]).map { abs($0 - (headerHeights[dayID] ?? 0)) >= 12 } ?? true
            if target < startIndex || target != top || (target == startIndex && scrolledAway) {
                // A new scroll view opens at its top: the day's own start.
                startDayID = dayID
                topDayID = dayID
                rejoining = false
                listKey += 1
                RecallDaySwitchTrace.shared.note("itinerary new list")
                return
            }
        }
        settle(on: dayID, proxy)
    }
    /// Scrolls to a built day's start, again until the list rests there. With `via`, by way of that
    /// piece first: one the lazy list finds even where it has not built the rows before it.
    private func settle(on dayID: String, _ proxy: ScrollViewProxy, scrollingTo mark: String? = nil, via piece: RecallRowSlot? = nil) {
        jumping?.cancel()
        jumping = Task { @MainActor in
            defer { if !Task.isCancelled { rejoining = false } }
            // Let the list rebuild from its new first day before scrolling.
            await Task.yield()
            for attempt in 0..<12 {
                if attempt > 0 {
                    try? await Task.sleep(for: .milliseconds(140))
                    guard !Task.isCancelled else { return }
                    if let start = dayStarts.minY[dayID], abs(start - (headerHeights[dayID] ?? 0)) < 12 { return }
                }
                jumpedAt = .now
                if let piece {
                    proxy.scrollTo(piece, anchor: .bottom)
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                }
                proxy.scrollTo(mark ?? dayID, anchor: .top)
            }
        }
    }
    /// The owner scrolls up at the very top of a list that begins after the first day: the day before
    /// joins the list above, and the list stays where it was, so scrolling on runs into that day.
    private func openDayBefore(_ proxy: ScrollViewProxy) {
        guard startIndex > 0, startIndex < days.count, Date.now.timeIntervalSince(jumpedAt) > 0.5 else { return }
        let first = days[startIndex].id, before = days[startIndex - 1].id
        guard let start = dayStarts.minY[first], start >= (headerHeights[first] ?? 0) - 2 else { return }
        jumpedAt = .now
        reportedDayID = first
        // The owner scrolled: the new list must not jump to what the map asked for before.
        store.itinerary.expireRequests(focus: store.itineraryPhotoFocus?.token, reveal: store.recallTimelineRevealRequest)
        var quiet = Transaction()
        quiet.disablesAnimations = true
        // A new list from the day before: one kept across the change scrolls by its old places.
        withTransaction(quiet) { startDayID = before; listKey += 1 }
        // Out of sight, the list is brought to the end of the day before, not to the next day's start.
        // That day builds its rows only near the screen, so where its end lies is first only estimated
        // from the rows it has not built: the list goes by way of the day's last piece, which it always
        // finds and builds with the rows around it, then to the end just after it.
        rejoining = true
        settle(on: first, proxy, scrollingTo: Self.endMark(before), via: RecallRowSlot(day: before, row: nil))
    }
    private static func endMark(_ dayID: String) -> String { "end:" + dayID }
    var body: some View {
        // Always the newest handler; writing to a plain object redraws nothing.
        let _ = (daySelector.select = visibleDay)
        GeometryReader { viewport in
          ScrollViewReader { proxy in
            ScrollView {
                // Each day is a section whose header (N일차, date, options and, while editing, the block
                // toolbar) stays pinned at the top until the next day's header pushes it away.
                LazyVStack(spacing:0,pinnedViews:[.sectionHeaders]) {
                    ForEach(shownDays) { day in
                        // Scrolling to a day lands on this marker, so the header shows above its content
                        // instead of being pinned over the content's first lines.
                        Color.clear.frame(height:0).id(day.id)
                        Section {
                            VStack(spacing:0) {
                                RecallDayTimelineView(workspace:workspace,day:day,store:store,showAirportComparison:showAirportComparison,inspectMovement:inspectMovement,selector:daySelector,isSelectedDay:day.id == selectedDayID,showsHeader:false,pinnedHeaderHeight:headerHeights[day.id] ?? 0,revealList:.init(host:revealHost,generation:listKey)).padding(16)
                                Spacer(minLength:0)
                                Divider()
                                Color.clear.frame(height:0).id(Self.endMark(day.id))
                            }.frame(minHeight:viewport.size.height,alignment:.top)
                                .recallOnScreen(day.id, in: daysOnScreen)
                                .onGeometryChange(for:CGRect.self) { $0.frame(in:.scrollView) } action: { frame in
                                    dayStarts.minY[day.id] = frame.minY.rounded()
                                    if day.id == selectedDayID { RecallDaySwitchTrace.shared.note("itinerary laid out") }
                                    if frame.minY <= Self.topLine && frame.maxY > Self.topLine, topDayID != day.id { topDayID = day.id }
                                }
                                .onDisappear { dayStarts.minY[day.id] = nil }
                        } header: {
                            RecallDayHeader(workspace:workspace,day:day,store:store,isSelectedDay:day.id == selectedDayID,bleed:16,select:{ visibleDay(day) }).padding(.horizontal,16)
                                .onGeometryChange(for:CGFloat.self) { $0.size.height.rounded() } action: { height in if headerHeights[day.id] != height { headerHeights[day.id]=height } }
                        }
                    }
                }
            }.id(listKey)
                .opacity(rejoining ? 0 : 1)
                .onHover { wheel.hovered = $0 }
                .onAppear { wheel.watch { openDayBefore(proxy) } }
                .onDisappear { wheel.stop() }
                .task {
                    // The map asked for a photo while the list was not on screen (another tab, or the map
                    // pane enlarged): keep its day and photo selected and go to that day, where the day
                    // reveals the photo's group itself. Only after the list's first layout.
                    if let day=pendingFocusDay {
                        store.itinerary.answeredDayFocus = store.itineraryPhotoFocus?.token
                        reportedDayID = day.id
                        await Task.yield()
                        if shownDayID != day.id { jump(to: day.id, proxy) }
                        return
                    }
                    // Otherwise the list already begins at the selected day (see `init`).
                }
                .onChange(of:scrollRequest) {
                    if let scrollTarget { jump(to: scrollTarget, proxy) }
                }
                .onChange(of:store.itineraryPhotoFocus?.token) {
                    // A photo chosen on the map: bring its day into the list, where the day reveals the
                    // photo's group itself. A day already in view (even in part) is built, so it needs no
                    // scroll here; the day moves only if the photo's group is off screen.
                    guard let focus=store.itineraryPhotoFocus, focus.token != store.itinerary.answeredDayFocus,
                          let day=store.recallDay(ofPhoto:focus.photoID,in:workspace,days:days) else { return }
                    store.itinerary.answeredDayFocus = focus.token
                    reportedDayID = day.id
                    if !daysOnScreen.keys.contains(day.id) { jump(to: day.id, proxy) }
                }
                .onChange(of:topDayID) {
                    // Choosing a day redraws the map and every day's controls, which can move the list
                    // again. Hand the day over once the list has come to rest, and only when it really
                    // changed, so selection and scrolling cannot keep feeding each other.
                    guard !rejoining, let id = shownDayID, id != reportedDayID else { reporting?.cancel(); return }
                    // The owner scrolled to another day: what the map asked for before is answered, so a
                    // day or row built later on the way does not jump to it by itself.
                    if Date.now.timeIntervalSince(jumpedAt) > 1 {
                        store.itinerary.expireRequests(focus: store.itineraryPhotoFocus?.token, reveal: store.recallTimelineRevealRequest)
                    }
                    reporting?.cancel()
                    reporting = Task { @MainActor in
                        try? await Task.sleep(for:.milliseconds(350))
                        guard !Task.isCancelled, let day=days.first(where:{$0.id==id}) else { return }
                        reportedDayID = id
                        if day.id != selectedDayID { visibleDay(day) }
                    }
                }
                .onChange(of:selectedDayID, initial:true) { reportedDayID = selectedDayID }
          }
        }
    }
}

/// Where each built day's content begins in the scroll view. A plain object, so measuring does not
/// redraw the list.
final class RecallDayStarts {
    var minY: [String: CGFloat] = [:]
}

/// Makes a day of the itinerary the selected one, through the list's newest handler. A plain object,
/// so a day's view keeps the same input from one redraw of the list to the next.
@MainActor final class RecallDaySelector {
    var select: (TripRecallDay) -> Void = { _ in }
}

/// Watches the scroll wheel over the itinerary: scrolling up calls back, and the list decides whether
/// it is at its top. A plain object, so hovering does not redraw the list.
@MainActor final class RecallWheelWatch {
    var hovered = false
    private var monitor: Any?
    func watch(_ scrolledUp: @escaping @MainActor () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            if self?.hovered == true, event.scrollingDeltaY > 0 { scrolledUp() }
            return event
        }
    }
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

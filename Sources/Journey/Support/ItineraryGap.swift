import AppKit
import SwiftUI
import JourneyCore

/// 틈 (gap): one place in a day's itinerary where something can go — between two photos of a block,
/// between blocks, or at the start or end of a day. The photos on either side (those being moved left
/// out) give it its times, and `landing` says what letting photos go here does to the day's blocks.
struct ItineraryGap: Identifiable, Equatable {
    let dayID: String
    let before: UUID?
    let beforeTime: Date?
    let after: UUID?
    let afterTime: Date?
    let landing: JournalLanding
    /// The name of the block photos join here, for the landing box ("전망대 묶음에 넣기").
    var blockName: String? = nil
    /// The owner's memos drawn above this gap's line, in front of the photo after it: photos let go here
    /// stand after them. `precedes`: those drawn under it, which stay in front of that photo
    /// (`JournalNotebook.land(following:preceding:next:)`). Lines above and under a memo are two gaps.
    var follows: [UUID] = []
    var precedes: [UUID] = []
    var id: String {
        "gap|\(dayID)|\(before?.uuidString ?? "start")|\(after?.uuidString ?? "end")"
            + (follows.last.map { "|after:\($0.uuidString)" } ?? "") + (precedes.first.map { "|before:\($0.uuidString)" } ?? "")
    }
    /// Whether letting photos go here changes where the owner's memos stand among them.
    var placesMemos: Bool { !follows.isEmpty || !precedes.isEmpty }
    /// This gap with the memos `follows` above its line and `precedes` under it instead.
    func lined(follows: [UUID], precedes: [UUID] = []) -> ItineraryGap {
        var gap = self; gap.follows = follows; gap.precedes = precedes; return gap
    }
    /// This gap as photos `ids` let go in it see it, as a drop's gaps do: a side that is one of them gives
    /// way to the nearest photo of `day` (in the itinerary's order) that is not, with its time; none past
    /// the day's edge. A photo is never its own neighbour, so one put in beside where it stands stays there.
    func leavingOut(_ ids: Set<UUID>, in day: JournalPhotoDay) -> ItineraryGap {
        guard before.map(ids.contains) == true || after.map(ids.contains) == true else { return self }
        func side(_ id: UUID?, step: Int) -> UUID? {
            guard let id, ids.contains(id) else { return id }
            guard var index = day.photoIDs.firstIndex(of: id) else { return nil }
            while true {
                index += step
                guard day.photoIDs.indices.contains(index) else { return nil }
                if !ids.contains(day.photoIDs[index]) { return day.photoIDs[index] }
            }
        }
        let newBefore = side(before, step: -1), newAfter = side(after, step: 1)
        return ItineraryGap(dayID: dayID, before: newBefore, beforeTime: newBefore == before ? beforeTime : newBefore.flatMap { day.times[$0] },
                            after: newAfter, afterTime: newAfter == after ? afterTime : newAfter.flatMap { day.times[$0] },
                            landing: landing, blockName: blockName, follows: follows, precedes: precedes)
    }
    /// Whether `count` photos fit here a second apart from each other and from the photos either side,
    /// so they still sort between them. Photos taken in the same second leave no room between them.
    func fits(_ count: Int) -> Bool {
        guard let beforeTime, let afterTime else { return true }
        return afterTime.timeIntervalSince(beforeTime) >= Double(count + 1) * EditSlot.leastStep
    }

    /// What letting go here does, after the time photos take here: "전망대 묶음에 넣기",
    /// "묶음에 넣기 · 내 묶음이 됩니다", "묶음 사이에 놓기", "이날 처음에 놓기".
    var outcome: String {
        let name = blockName?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyGapName
        switch landing {
        case .owner: return name.map { String(localized: "\(String(describing: $0)) 묶음에 넣기") } ?? String(localized: "이 묶음에 넣기")
        case .app: return name.map { String(localized: "\(String(describing: $0)) 묶음에 넣기 · 내 묶음이 됩니다") } ?? String(localized: "묶음에 넣기 · 내 묶음이 됩니다")
        case .between:
            if before == nil, after != nil { return String(localized: "이날 처음에 놓기") }
            if after == nil, before != nil { return String(localized: "이날 끝에 놓기") }
            return before == nil ? String(localized: "이날에 놓기") : String(localized: "묶음 사이에 놓기")
        }
    }
}

private extension String {
    var nonEmptyGapName: String? { isEmpty ? nil : self }
}

/// 옮기기 상태 in the itinerary: the photos being moved (일정에서 옮기기, or a drag of them), and the gap
/// the landing box opens at — the one under the pointer, or the one ↑/↓ walked to. Return lands there,
/// Esc (or 완료) leaves, and leaving never changes anything. ⌘Z and other shortcuts pass through.
@MainActor @Observable final class ItineraryMoveState {
    private(set) var photoIDs: [UUID] = []
    /// Those of `photoIDs` held by a block of the owner's in their day's record when the move began:
    /// another day's gaps are not offered for them.
    @ObservationIgnored private(set) var held: Set<UUID> = []
    /// The move began with a drag, so the drag let go outside a gap (or cancelled) ends it.
    @ObservationIgnored private(set) var byDrag = false
    /// The day whose gaps ↑/↓ walk: where the move began, then the day of the gap last pointed at.
    private(set) var dayID: String?
    /// The gap the landing box shows at.
    private(set) var active: String?
    /// Counts the Return presses that ask the day of `active` to land there.
    private(set) var commitToken = 0
    var isMoving: Bool { !photoIDs.isEmpty }
    @ObservationIgnored private var order: [String: [String]] = [:]
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var dragWatch: Task<Void, Never>?

    func start(_ ids: [UUID], day: String?, held: Set<UUID> = [], byDrag: Bool = false) {
        guard !ids.isEmpty else { return end() }
        photoIDs = ids; dayID = day; active = nil
        self.held = held.intersection(ids); self.byDrag = byDrag
        installKeys()
        dragWatch?.cancel(); dragWatch = byDrag ? watchDrag() : nil
    }
    func end() {
        if !photoIDs.isEmpty { photoIDs = [] }
        dayID = nil; active = nil; held = []; byDrag = false
        dragWatch?.cancel(); dragWatch = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
    /// Waits for the mouse button to come up, then for the drop (a gap lands the photos; a day's header
    /// or strip goes on moving them there), and ends a move still left to the drag: one let go on the
    /// map, outside the window, or cancelled.
    private func watchDrag() -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            while NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled { return }
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, self.byDrag else { return }
            self.end()
        }
    }
    /// The pointer entered or left `gap`.
    func hover(_ gap: ItineraryGap, inside: Bool) {
        guard isMoving else { return }
        if inside { active = gap.id; dayID = gap.dayID } else if active == gap.id { active = nil }
    }
    /// A day's gaps, top to bottom, for ↑/↓.
    func register(_ gaps: [String], day: String) {
        if gaps.isEmpty { order[day] = nil } else { order[day] = gaps }
    }
    func step(_ offset: Int) {
        guard let dayID, let gaps = order[dayID], !gaps.isEmpty else { return }
        guard let current = active.flatMap({ gaps.firstIndex(of: $0) }) else {
            active = offset > 0 ? gaps.first : gaps.last; return
        }
        active = gaps[min(gaps.count - 1, max(0, current + offset))]
    }

    private func installKeys() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = event.keyCode, modifiers = event.modifierFlags.intersection([.command, .option, .control])
            // AppKit delivers local monitor callbacks on the main thread.
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isMoving, modifiers.isEmpty, !(NSApp.keyWindow?.firstResponder is NSText) else { return false }
                return self.press(code)
            }
            return handled ? nil : event
        }
    }
    /// A key pressed while moving: ↑/↓ walk the gaps, Return lands in the one chosen (or leaves without
    /// one), Esc leaves. Other keys pass.
    func press(_ code: UInt16) -> Bool {
        switch code {
        case 126: step(-1); return true
        case 125: step(1); return true
        case 36, 76:
            if active != nil { commitToken += 1 } else { end() }
            return true
        case 53: end(); return true
        default: return false
        }
    }
}

/// The one line every day's header shows while photos are being moved, so it is always at the top of
/// the itinerary: how many, what to do, and 완료.
struct ItineraryMoveBar: View {
    let store: ArchiveStore
    var body: some View {
        let moving = store.itinerary.moving
        if moving.isMoving {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right").foregroundStyle(.tint).accessibilityHidden(true)
                Text("사진 \(moving.photoIDs.count)장 옮기는 중 · 놓을 + 자리를 누르세요 · ↑↓ 자리 고르기 · Return 놓기")
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Button("완료") { moving.end() }
            }
            .font(ArchiveFont.caption).controlSize(.small)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: 6))
            .accessibilityElement(children: .contain)
        }
    }
}

/// One gap of the itinerary between rows. Idle it shows `idle`, always drawn (a quiet line with the
/// buttons offered there; `idle` is told whether a memo is dragged over it). While photos
/// are moved or dragged it is a faint slot, and the slot under the pointer (or chosen with ↑/↓, or the
/// one a drag is over) opens the landing box; a click or a drop there lands them.
struct ItineraryGapRow<Idle: View>: View {
    let gap: ItineraryGap?
    let store: ArchiveStore
    /// Lands photos here.
    let land: (ItineraryGap, [UUID]) -> Void
    /// Something else (a memo) dropped here.
    var receive: ([String]) -> Bool = { _ in false }
    @ViewBuilder let idle: (_ memoOver: Bool) -> Idle
    @State private var photoOver = false
    @State private var memoOver = false

    var body: some View {
        let moving = store.itinerary.moving
        Group {
            if let gap, moving.isMoving || photoOver {
                if photoOver || moving.active == gap.id {
                    ItineraryLandingBox(gap: gap, store: store, photoIDs: moving.isMoving ? moving.photoIDs : JournalDragDiagnostics.draggedPhotoIDs,
                        compact: false) { land(gap, $0) }
                } else {
                    ItineraryGapSlot(vertical: false)
                }
            } else {
                idle(memoOver)
            }
        }
        .onHover { inside in if let gap { moving.hover(gap, inside: inside) } }
        .dropDestination(for: JournalDragPayload.self) { payloads, _ in
            let items = payloads.map(\.text)
            if let gap, case .photos(let ids)? = try? JournalEditorDraft.dragItem(items) {
                land(gap, ids); JournalDragDiagnostics.result(accepted: true); return true
            }
            return receive(items)
        } isTargeted: { over in
            let photos = !JournalDragDiagnostics.draggedPhotoIDs.isEmpty
            photoOver = over && photos && gap != nil
            memoOver = over && !photos
        }
    }
}

/// A gap between two photos in a group's strip of thumbnails, only while photos are moved: a thin slot
/// that opens into a tile-sized landing box under the pointer.
struct ItineraryStripGap: View {
    let gap: ItineraryGap
    let store: ArchiveStore
    let side: CGFloat
    let land: (ItineraryGap, [UUID]) -> Void
    @State private var photoOver = false
    var body: some View {
        let moving = store.itinerary.moving
        Group {
            if photoOver || moving.active == gap.id {
                ItineraryLandingBox(gap: gap, store: store, photoIDs: moving.isMoving ? moving.photoIDs : JournalDragDiagnostics.draggedPhotoIDs,
                    compact: true) { land(gap, $0) }
                    .frame(width: side, height: side)
            } else {
                ItineraryGapSlot(vertical: true).frame(width: 12, height: side)
            }
        }
        .onHover { moving.hover(gap, inside: $0) }
        .dropDestination(for: JournalDragPayload.self) { payloads, _ in
            guard case .photos(let ids)? = try? JournalEditorDraft.dragItem(payloads.map(\.text)) else { return false }
            land(gap, ids); JournalDragDiagnostics.result(accepted: true); return true
        } isTargeted: { photoOver = $0 && !JournalDragDiagnostics.draggedPhotoIDs.isEmpty }
    }
}

/// The faint mark of a gap photos can land in.
private struct ItineraryGapSlot: View {
    let vertical: Bool
    var body: some View {
        let dash = StrokeStyle(lineWidth: 1, dash: [3, 3])
        Group {
            if vertical {
                Path { $0.move(to: CGPoint(x: 6, y: 6)); $0.addLine(to: CGPoint(x: 6, y: 70)) }.stroke(Color.accentColor.opacity(0.45), style: dash)
            } else {
                // As tall as the idle gap, so the itinerary does not shift when moving starts.
                Path { $0.move(to: CGPoint(x: 0, y: 11)); $0.addLine(to: CGPoint(x: 4000, y: 11)) }.stroke(Color.accentColor.opacity(0.4), style: dash)
                    .frame(height: 22).clipped()
            }
        }
        .contentShape(.rect)
        .accessibilityHidden(true)
    }
}

/// The dashed "+" box photos land in: a ghost of the first photo, and (wide) the time they take here and
/// what happens, "≈14:32 · 전망대 묶음에 넣기". The time is the app's estimate and reads as one.
struct ItineraryLandingBox: View {
    let gap: ItineraryGap
    let store: ArchiveStore
    let photoIDs: [UUID]
    let compact: Bool
    let land: ([UUID]) -> Void
    var body: some View {
        let text = store.landingText(photoIDs, at: gap)
        Button { land(photoIDs) } label: {
            Group {
                if compact {
                    VStack(spacing: 4) {
                        Image(systemName: "plus.circle.fill").font(ArchiveFont.title3).foregroundStyle(.tint)
                        Text(text.time).font(ArchiveFont.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { ItineraryGhost(store: store, photoID: photoIDs.first).opacity(0.35) }
                } else {
                    HStack(spacing: 8) {
                        ItineraryGhost(store: store, photoID: photoIDs.first).frame(width: 34, height: 34).opacity(0.6)
                        Image(systemName: "plus.circle.fill").foregroundStyle(.tint)
                        Text(text.time).monospacedDigit().foregroundStyle(.secondary)
                        Text("· " + text.outcome).lineLimit(1).truncationMode(.tail)
                        if photoIDs.count > 1 { Text("· 사진 \(photoIDs.count)장").monospacedDigit().foregroundStyle(.secondary) }
                        Spacer(minLength: 0)
                    }
                    .font(ArchiveFont.caption)
                    .padding(6)
                }
            }
            .background(Color.accentColor.opacity(0.06), in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])) }
            .clipShape(.rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("\(text.time) · \(text.outcome) · 옮긴 자리로 짐작한 시각")
        .accessibilityLabel("여기에 놓기 · \(text.time) · \(text.outcome)")
    }
}

/// The first photo being moved, faint, in the landing box.
private struct ItineraryGhost: View {
    let store: ArchiveStore
    let photoID: UUID?
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) } else { Color.secondary.opacity(0.15) }
        }
        .clipShape(.rect(cornerRadius: 4))
        .task(id: photoID) {
            guard let photo = store.photo(photoID) else { return }
            let value = await store.itineraryImage(photo, pixels: 128)
            if !Task.isCancelled { image = value }
        }
        .accessibilityHidden(true)
    }
}

/// The gap's 사진: a strip of the photos that can go in here, under the gap's line — those the owner
/// took out of the trip near this time first, then the library's taken between the items either side.
/// One click puts a photo in (`ArchiveStore.insertGapPhoto`, or the tray's landing) and closes the strip;
/// a photo taken outside the gap reads "≈" and takes the gap's time as an estimate. 닫기 closes the
/// strip, and so does Esc unless the day is being written, where Esc belongs to the text.
struct ItineraryGapPhotoStrip: View {
    let store: ArchiveStore
    let gap: ItineraryGap
    /// The gap's span, from the item before to the item after (the day's edge where there is none).
    let window: DateInterval
    let day: TripRecallDay
    let zone: String
    /// The day's text is open for writing.
    let writing: Bool
    /// Lands a photo of the 임시 보관함 in the gap given (일정에서 옮기기's landing): the tray's photos come first.
    var landTray: ((ItineraryGap, UUID) -> Void)? = nil
    /// The gap a photo of the tray lands in, as a drop of it here sees it: its own placeholder left out
    /// of the sides (`ItineraryGap.leavingOut`). `gap` without one.
    var trayGap: ((UUID) -> ItineraryGap)? = nil
    let close: () -> Void
    @Environment(\.undoManager) private var undoManager
    @State private var candidates: [TripGapPhotos.Candidate]?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Group {
                // The tray's photos show at once; the library's once they are read.
                let tray = landTray == nil ? [] : store.trayPhotoIDs.filter(store.tripPhotoIDs.contains)
                if !tray.isEmpty || candidates?.isEmpty == false {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 6) {
                            ForEach(tray, id: \.self) { id in trayTile(id) }
                            ForEach(candidates ?? []) { candidate in tile(candidate) }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollIndicators(.visible)
                } else {
                    Text(candidates == nil ? "넣을 사진을 찾는 중…" : "이 시간 근처에 넣을 사진이 없습니다")
                        .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                }
            }
            Button("닫기", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .keyboardShortcut(writing ? nil : .cancelAction)
                .help(writing ? String(localized: "사진 넣기 닫기") : String(localized: "사진 넣기 닫기 · Esc"))
        }
        .padding(6)
        .background(Color.accentColor.opacity(0.05), in: .rect(cornerRadius: 8))
        .task(id: gap.id + "\(window.start.timeIntervalSince1970):\(window.end.timeIntervalSince1970)") {
            let found = await store.gapPhotoCandidates(window: window)
            if !Task.isCancelled { candidates = found }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("이 자리에 넣을 사진")
    }

    /// A photo of the 임시 보관함: it takes this gap's time as an estimate and its block, as a landing does.
    private func trayTile(_ id: UUID) -> some View {
        let landing = trayGap?(id) ?? gap
        let label = store.landingText([id], at: landing).time
        let help = String(localized: "임시 보관함 사진 · 넣으면 \(String(describing: label))(으)로 짐작합니다")
        return Button {
            landTray?(landing, id)
            close()
        } label: {
            VStack(spacing: 2) {
                GapPhotoThumbnail(store: store, photoID: id)
                    .frame(width: 64, height: 64)
                    .overlay(alignment: .topLeading) {
                        Image(systemName: "tray.full.fill").font(.system(size: 10)).padding(3)
                            .background(.regularMaterial, in: .circle).padding(3).accessibilityHidden(true)
                    }
                Text(label).font(ArchiveFont.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private func tile(_ candidate: TripGapPhotos.Candidate) -> some View {
        let stands = TripGapPhotos.standsInGap(candidate.time, after: window.start, before: window.end)
        let taken = RecallText.time(candidate.time, zoneID: day.timeZoneID(at: candidate.time, fallback: zone))
        let estimate = stands ? nil : store.landingTimes(1, at: gap).first.map {
            "≈" + RecallText.time($0, zoneID: day.timeZoneID(at: $0, fallback: zone))
        }
        let label = estimate ?? taken
        // An estimate replaces a time the owner typed for the photo; ⌘Z puts it back.
        let typed = !stands && store.snapshot?.temporal.clockParameters(for: candidate.id)?.reportedCaptureTime != nil
        let help = (candidate.origin == .takenOut ? String(localized: "여행에서 뺀 사진 · ") : String(localized: "보관함 사진 · "))
            + (stands ? String(localized: "찍은 시각 \(String(describing: taken)) · 클릭해서 여기에 넣기")
                : typed ? String(localized: "찍은 시각 \(String(describing: taken)) · 넣으면 직접 적은 시각 대신 \(String(describing: label))(으)로 짐작합니다")
                : String(localized: "찍은 시각 \(String(describing: taken)) · 넣으면 \(String(describing: label))(으)로 짐작합니다"))
        return Button {
            if store.insertGapPhoto(candidate, at: gap, window: window, in: day, undoManager: undoManager) { close() }
        } label: {
            VStack(spacing: 2) {
                GapPhotoThumbnail(store: store, photoID: candidate.id)
                    .frame(width: 64, height: 64)
                    .overlay(alignment: .topLeading) {
                        if candidate.origin == .takenOut {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                                .symbolRenderingMode(.palette).foregroundStyle(.white, .secondary)
                                .padding(3).accessibilityHidden(true)
                        }
                    }
                Text(label).font(ArchiveFont.caption).monospacedDigit()
                    .foregroundStyle(stands ? AnyShapeStyle(ArchiveTheme.supportingText) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A photo of the strip, decoded at the size it is drawn.
private struct GapPhotoThumbnail: View {
    let store: ArchiveStore
    let photoID: UUID
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) } else { Color.secondary.opacity(0.15) }
        }
        .clipShape(.rect(cornerRadius: 4))
        .task(id: photoID) {
            guard let photo = store.photo(photoID) else { return }
            let value = await store.itineraryImage(photo, pixels: 128)
            if !Task.isCancelled { image = value }
        }
    }
}

/// Where a day's gap lines stand, and how one looks. In front of a row the order is fixed: the day's
/// invitation (first row only), the owner's memos standing before the row, then the line, then the
/// row. The line comes after the memos because a memo written there goes directly in front of the
/// row's photo (`JournalNotebook.itinerarySlot`), so the row following a memo still has its line in
/// front of it, and the gap never has two lines side by side. At the day's end the memos come first
/// and the line last.
enum RecallGapLines {
    enum Piece: Hashable { case invitation, memos, line }

    /// What stands in front of the row `row` (the day's end without one), top to bottom. A row of
    /// photos always has its line; a first row without photos (a time zone change) has the line at
    /// the very start of the day.
    static func pieces(row: Int?, hasPhotos: Bool, invites: Bool) -> [Piece] {
        guard let row else { return [.memos, .line] }
        return (row == 0 && invites ? [.invitation] : []) + [.memos] + (row == 0 || hasPhotos ? [.line] : [])
    }

    /// A gap line's look: quiet at rest, yet always drawn (a view at zero opacity takes no hit tests,
    /// so its hover would never fire), and open with its titles under the pointer, on keyboard focus,
    /// while a memo is dragged over it or while its 사진 strip is open.
    struct Look: Equatable {
        var hovered = false
        var focused = false
        var targeted = false
        var photosOpen = false
        /// The line the owner is most likely to use: the day's opening one and the one beside the selected
        /// row. Its icons are a little stronger at rest; every line is icon-only until it is open.
        var named = false
        var isOpen: Bool { hovered || focused || targeted || photosOpen }
        /// Whether the three titles take their room: only while the line is open.
        var showsTitles: Bool { isOpen }
        /// Never fully transparent.
        var ruleOpacity: Double { targeted ? 0.8 : isOpen ? 0.35 : named ? 0.3 : 0.18 }
        var ruleColor: Color { (isOpen ? Color.accentColor : Color.secondary).opacity(ruleOpacity) }
    }
}

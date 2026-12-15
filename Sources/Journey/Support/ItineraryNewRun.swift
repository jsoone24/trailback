import AppKit
import SwiftUI

/// 새 묶음: the inline step that asks which photos make a new block, before any block is made. The photo
/// the owner started from is the anchor; ↑/↓ or ⇧-click moves the other end along the day's photos.
/// Return (or 만들기) asks the day to make the block; Esc (or 취소) leaves, and leaving changes nothing.
/// A block is never made empty, and never without the owner seeing which photos go in it.
@MainActor @Observable final class ItineraryNewRunStep {
    /// The day whose photos the range runs over.
    private(set) var dayID: String?
    private(set) var anchor: UUID?
    private(set) var end: UUID?
    /// Why the day would refuse the range as a block (set by the day), nil when it would make one.
    var refusal: String?
    /// Counts the Return presses (or 만들기 clicks) that ask the day to make the block.
    private(set) var commitToken = 0
    /// Every photo from the anchor to the other end, in the day's order; worked out when an end moves,
    /// never per thumbnail.
    private(set) var range: [UUID] = []
    /// The same photos, for the checks the itinerary draws.
    private(set) var rangeSet: Set<UUID> = []
    /// The day's photos in capture order, which the range runs over.
    @ObservationIgnored private(set) var order: [UUID] = []
    @ObservationIgnored private var monitor: Any?
    /// The window the step was started in: its keys only ever come from there.
    @ObservationIgnored private weak var window: NSWindow?

    var isActive: Bool { anchor != nil }

    /// Starts asking on `day` with `anchor` to `end` (the anchor alone when nil) of `order` chosen.
    func start(anchor: UUID, end: UUID? = nil, day: String, order: [UUID], in window: NSWindow? = NSApp?.keyWindow) {
        guard order.contains(anchor) else { return cancel() }
        self.order = order; dayID = day; self.anchor = anchor
        self.end = end.flatMap { order.contains($0) ? $0 : nil } ?? anchor
        refusal = nil
        self.window = window
        rework()
        installKeys()
    }
    /// The day's photos changed while asking (a time edit, the tray, a photo out of the trip): the range
    /// runs over them now. The anchor gone ends the step; the other end gone comes back to the anchor.
    func refresh(order: [UUID]) {
        guard isActive, order != self.order else { return }
        guard let anchor, order.contains(anchor) else { return cancel() }
        self.order = order
        if let end, !order.contains(end) { self.end = anchor }
        rework()
    }
    /// ⇧-click on a photo of the day: the range now ends there.
    @discardableResult func extend(to id: UUID) -> Bool {
        guard isActive, order.contains(id) else { return false }
        end = id; rework(); return true
    }
    /// ↑/↓: the end moves one photo earlier or later, never past the day's first or last.
    func step(_ offset: Int) {
        guard isActive, let end, let at = order.firstIndex(of: end) else { return }
        self.end = order[min(order.count - 1, max(0, at + offset))]
        rework()
    }
    /// Asks the day to make the block, unless it would refuse the range.
    func commit() {
        guard isActive, refusal == nil, !range.isEmpty else { return }
        commitToken += 1
    }
    func cancel() {
        guard isActive || monitor != nil else { return }
        anchor = nil; end = nil; dayID = nil; refusal = nil; order = []; window = nil
        if !range.isEmpty { range = []; rangeSet = [] }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
    /// Ends the step when it runs over a day other than `day`.
    func cancel(unlessOn day: String?) {
        if isActive, dayID != day { cancel() }
    }

    private func rework() {
        guard let anchor, let end, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: end) else {
            if !range.isEmpty { range = []; rangeSet = [] }
            return
        }
        let next = Array(order[min(a, b)...max(a, b)])
        if next != range { range = next; rangeSet = Set(next) }
    }

    private func installKeys() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = event.keyCode, modifiers = event.modifierFlags.intersection([.command, .option, .control])
            let from = event.window
            // AppKit delivers local monitor callbacks on the main thread.
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isActive, modifiers.isEmpty, self.takesKeys(in: from) else { return false }
                return self.press(code)
            }
            return handled ? nil : event
        }
    }
    /// Keys go to the step only in its own window (the main one when none was known), and never from a
    /// field or control that edits there (a time being typed, a stepper): those keep Return, Esc and the
    /// arrows. A list there gives them up, as the itinerary's keys did before.
    private func takesKeys(in from: NSWindow?) -> Bool {
        guard let from, from === (window ?? NSApp.mainWindow) else { return false }
        return Self.takesKeys(over: from.firstResponder)
    }
    /// Whether the step takes the keys `responder` would get otherwise.
    static func takesKeys(over responder: NSResponder?) -> Bool {
        guard let responder else { return true }
        if responder is NSText { return false }
        if responder is NSControl { return responder is NSTableView }
        return true
    }
    /// A key pressed while asking: ↑/↓ move the end, Return makes the block, Esc leaves. Other keys pass.
    func press(_ code: UInt16) -> Bool {
        switch code {
        case 126: step(-1); return true
        case 125: step(1); return true
        case 36, 76: commit(); return true
        case 53: cancel(); return true
        default: return false
        }
    }
}

/// The one line the selected day's header shows while a new block's photos are chosen: how many, the
/// keys, and 만들기 / 취소. A range the day would refuse says why, and 만들기 waits.
struct ItineraryNewRunBar: View {
    let store: ArchiveStore
    let dayID: String
    var body: some View {
        let step = store.itinerary.newRun
        if step.isActive, step.dayID == dayID {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.stack.badge.plus").foregroundStyle(.tint).accessibilityHidden(true)
                if let refusal = step.refusal {
                    Text(refusal).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(refusal)
                } else {
                    Text("사진 \(step.range.count)장으로 새 묶음 · Return 만들기 · Esc 취소")
                        .monospacedDigit().lineLimit(1).truncationMode(.tail)
                        .help("↑↓ 또는 ⇧-클릭으로 묶을 사진 범위 바꾸기")
                }
                Spacer(minLength: 4)
                Button("취소") { step.cancel() }
                Button("만들기") { step.commit() }.disabled(step.refusal != nil)
            }
            .font(ArchiveFont.caption).controlSize(.small)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: 6))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("새 묶음 · 사진 \(step.range.count)장")
        }
    }
}

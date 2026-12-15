import AppKit
import SwiftUI

/// 시간 바꾸기 in place: a time in the itinerary that can be typed over. Under the pointer it is
/// underlined with the pointing hand; a click (or `editing` set from a menu) swaps it for a field
/// focused on the hour. Return commits, Esc or a click anywhere else cancels. The day stays the
/// photo's: only the hour, minute and second are typed, in `zoneID`; a photo with no time yet
/// (`withDate`) is given its day too.
struct InlineTimeText: View {
    let text: String
    /// The time the field opens at; nil when it cannot be changed here.
    let time: Date?
    let zoneID: String
    var withDate = false
    @Binding var editing: Bool
    var help = String(localized: "클릭해 시간 바꾸기")
    let commit: (Date) -> Void
    @State private var hovering = false

    var body: some View {
        if editing, let time {
            InlineTimePicker(start: time, timeZone: TimeZone(identifier: zoneID) ?? .current, withDate: withDate,
                commit: { editing = false; if $0 != time { commit($0) } }, cancel: { editing = false })
                .fixedSize()
        } else if time != nil {
            Text(text).underline(hovering)
                .contentShape(.rect)
                .onHover { inside in
                    hovering = inside
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
                .onDisappear { if hovering { NSCursor.pop(); hovering = false } }
                .onTapGesture { editing = true }
                .help(help)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("시간 바꾸기")
                .accessibilityAction { editing = true }
        } else {
            Text(text)
        }
    }
}

/// The field itself: an NSDatePicker of hours, minutes and seconds on a 24-hour clock, which takes the
/// keyboard as soon as it shows.
private struct InlineTimePicker: NSViewRepresentable {
    let start: Date
    let timeZone: TimeZone
    let withDate: Bool
    let commit: (Date) -> Void
    let cancel: () -> Void

    func makeNSView(context: Context) -> InlineDatePicker {
        let view = InlineDatePicker()
        view.datePickerStyle = .textFieldAndStepper
        view.datePickerElements = withDate ? [.yearMonthDay, .hourMinuteSecond] : [.hourMinuteSecond]
        view.calendar = Calendar(identifier: .gregorian)
        // A 24-hour clock with the hour first, as the itinerary writes times; with a day, year-month-day first.
        view.locale = Locale(identifier: withDate ? "sv_SE" : "en_GB")
        view.timeZone = timeZone
        view.dateValue = start
        view.font = NSFont(name: "Pretendard-Regular", size: 13) ?? .systemFont(ofSize: 13)
        view.controlSize = .small
        view.setAccessibilityLabel(String(localized: "바꿀 촬영 시각"))
        let coordinator = context.coordinator
        view.finish = { [weak view] committed in
            if committed, let view { coordinator.commit(view.dateValue) } else { coordinator.cancel() }
        }
        return view
    }
    func updateNSView(_ view: InlineDatePicker, context: Context) {
        context.coordinator.commit = commit; context.coordinator.cancel = cancel
        view.timeZone = timeZone
    }
    func makeCoordinator() -> Coordinator { Coordinator(commit: commit, cancel: cancel) }
    static func dismantleNSView(_ view: InlineDatePicker, coordinator: Coordinator) { view.end() }

    @MainActor final class Coordinator {
        var commit: (Date) -> Void
        var cancel: () -> Void
        init(commit: @escaping (Date) -> Void, cancel: @escaping () -> Void) { self.commit = commit; self.cancel = cancel }
    }
}

/// Ends with Return (commit), Esc (cancel), losing the keyboard or a click outside it (cancel).
final class InlineDatePicker: NSDatePicker {
    var finish: ((Bool) -> Void)?
    private var monitor: Any?
    private var done = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, monitor == nil, !done { DispatchQueue.main.async { [weak self] in self?.begin() } }
    }
    private func begin() {
        guard let window, monitor == nil, !done else { return }
        window.makeFirstResponder(self)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, !self.done else { return event }
            let inside = event.window === self.window && self.bounds.contains(self.convert(event.locationInWindow, from: nil))
            if !inside { self.end(committed: false) }
            return event
        }
    }
    func end(committed: Bool? = nil) {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard !done else { return }
        done = true
        if let committed { finish?(committed) }
    }
    private static func isReturn(_ event: NSEvent) -> Bool { event.keyCode == 36 || event.keyCode == 76 }
    override func keyDown(with event: NSEvent) {
        if Self.isReturn(event) { end(committed: true) }
        else if event.keyCode == 53 { end(committed: false) }
        else { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function]).isEmpty,
              Self.isReturn(event) || event.keyCode == 53 else { return super.performKeyEquivalent(with: event) }
        end(committed: Self.isReturn(event))
        return true
    }
    override func cancelOperation(_ sender: Any?) { end(committed: false) }
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, !done { DispatchQueue.main.async { [weak self] in self?.end(committed: false) } }
        return resigned
    }
}

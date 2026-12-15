import AppKit
import JourneyCore
import SwiftUI

/// 이날 타지 않은 이동 수단, open under the day's bar. Each mode is a toggle that stays where it is while it
/// is set and unset again; the row closes on 완료, Return, Esc or a click anywhere else. Each change shows
/// at once and is one undo step, whatever else is running; the day's route is worked out again once,
/// a moment after the last change. A mode ruled out for the whole trip shows set, and is changed in
/// 여행 편집.
struct RecallDayModeChoices: View {
    let workspace: TripWorkspace
    let day: TripRecallDay
    let store: ArchiveStore
    let close: () -> Void
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let chosen = store.dayUnusedModes(on: day, in: workspace)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { title; toggles(chosen); Spacer(minLength: 8); done }
            VStack(alignment: .leading, spacing: 6) {
                title
                HStack(spacing: 6) { toggles(chosen); Spacer(minLength: 8); done }
            }
        }
        .controlSize(.small)
        .background(RecallOutsideClickWatcher(close: close))
    }

    private var title: some View {
        Text("이날 타지 않은 이동 수단").font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText).lineLimit(1)
    }

    private var done: some View {
        Button("완료", action: close).help("Return 또는 Esc로도 닫습니다")
    }

    private func toggles(_ chosen: Set<TravelMode>) -> some View {
        ForEach(TripTravelFacts.choices, id: \.self) { mode in
            let trip = workspace.unusedModes.contains(mode)
            Toggle(isOn: Binding(get: { trip || chosen.contains(mode) }, set: { unused in
                store.setDayUnusedMode(mode, unused: unused, on: day, undoManager: undoManager)
            })) { Label(RecallStageText.mode(mode), systemImage: RecallStageText.symbol(mode)) }
                .toggleStyle(.button)
                .disabled(trip)
                .help(trip ? String(localized: "여행 편집에서 바꿉니다") : String(localized: "켜 두면 이날의 이동은 이 수단으로 보지 않습니다"))
        }
    }
}

/// Closes an open in-place control when a click lands outside it, or on Return or Esc while no text is
/// being typed. The click itself still goes where it was aimed.
struct RecallOutsideClickWatcher: NSViewRepresentable {
    let close: () -> Void

    func makeNSView(context: Context) -> WatcherView {
        let view = WatcherView()
        view.close = close
        return view
    }

    func updateNSView(_ view: WatcherView, context: Context) { view.close = close }

    static func dismantleNSView(_ view: WatcherView, coordinator: ()) { view.stopWatching() }

    final class WatcherView: NSView {
        var close: () -> Void = {}
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopWatching()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
                // AppKit calls local monitors on the main thread.
                nonisolated(unsafe) let seen = event
                let consumed = MainActor.assumeIsolated { self?.consumes(seen) ?? false }
                return consumed ? nil : event
            }
        }

        func stopWatching() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// Whether the event closes the control and goes no further.
        private func consumes(_ event: NSEvent) -> Bool {
            guard let window else { return false }
            if event.type == .keyDown {
                // Return, Enter or Esc in this window, unless a text field or editor is taking the keys.
                guard event.window === window, [36, 76, 53].contains(event.keyCode),
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.numericPad).isEmpty,
                      !(window.firstResponder is NSText) else { return false }
                finish()
                return true
            }
            if event.window !== window || !bounds.contains(convert(event.locationInWindow, from: nil)) { finish() }
            return false
        }

        private func finish() {
            let close = close
            DispatchQueue.main.async { close() }
        }
    }
}

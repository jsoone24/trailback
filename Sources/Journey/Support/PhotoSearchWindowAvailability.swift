import AppKit
import SwiftUI

/// A scene command needs the actual key window, including AppKit file panels and SwiftUI sheets.
struct PhotoSearchWindowAvailability: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> WindowObserverView { WindowObserverView(onChange: onChange) }
    func updateNSView(_ view: WindowObserverView, context: Context) { view.onChange = onChange }
    static func dismantleNSView(_ view: WindowObserverView, coordinator: ()) { view.stopObserving() }

    final class WindowObserverView: NSView {
        var onChange: (Bool) -> Void
        private var observers: [NSObjectProtocol] = []

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            if let window {
                for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                             NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] {
                    observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                        DispatchQueue.main.async { self?.publishAvailability() }
                    })
                }
            }
            // Publish outside the SwiftUI update that attached this nonvisual view.
            DispatchQueue.main.async { [weak self] in self?.publishAvailability() }
        }

        func stopObserving() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }

        private func publishAvailability() {
            onChange(window.map { $0.isKeyWindow && $0.attachedSheet == nil } ?? false)
        }
    }
}

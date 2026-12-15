#if DEBUG
import AppKit

/// Reproducible visual QA without changing system appearance or user preferences.
/// Enabled only in debug builds by the build script's explicit check modes.
@MainActor
enum ValidationWindow {
    static func configureIfRequested() {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--validation-light") || arguments.contains("--validation-dark") else { return }
        NSApp.appearance = NSAppearance(named: arguments.contains("--validation-light") ? .aqua : .darkAqua)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            window.setContentSize(arguments.contains("--validation-wide") ? NSSize(width: 1260, height: 820) : NSSize(width: 900, height: 620))
            window.center()
        }
    }
}
#endif

import AppKit
import JourneyCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var store: ArchiveStore?
    /// Only one Trailback runs at a time: two copies would write the same library. A second launch
    /// brings the running one forward and quits before it opens any window or library.
    func applicationWillFinishLaunching(_ notification: Notification) {
        // One window: no tab bar and no tab items in the 보기 and 윈도우 menus.
        NSWindow.allowsAutomaticWindowTabbing = false
        // The window opens at the size the owner left it, not filling the screen again.
        Self.forgetWindowTiling()
        guard let running = Self.otherRunningInstance() else { return }
        running.activate(options: [.activateAllWindows])
        exit(0)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        #if DEBUG
        DispatchQueue.main.async { ValidationWindow.configureIfRequested() }
        #endif
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { store?.photoWatching.shutdown(); store?.recallTripViews.flush() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        if store.copyingWork != nil {
            // An import or a backup asks first; asked after AppKit has unwound the termination request.
            DispatchQueue.main.async { store.askBeforeQuittingCopy() }
            return .terminateCancel
        }
        guard store.hasUnsavedEdits else { return .terminateNow }
        // Present after AppKit has unwound the termination request.
        DispatchQueue.main.async { store.requestQuit() }
        return .terminateCancel
    }

    /// Another copy of the app with the same bundle identifier, wherever it was installed or built, or the
    /// app installed before the rename (`AppIdentity.earlierBundleID`), which may have the same library open.
    /// A bare executable without a bundle identifier (a development run) is never stopped.
    private static func otherRunningInstance() -> NSRunningApplication? {
        guard let identifier = Bundle.main.bundleIdentifier else { return nil }
        let current = ProcessInfo.processInfo.processIdentifier
        return Set([identifier, AppIdentity.earlierBundleID]).lazy
            .flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .first { $0.processIdentifier != current && !$0.isTerminated }
    }

    /// The main window's saved frame ("NSWindow Frame archive"). macOS adds to it the tiling the window
    /// last had ("화면 채우기" from the green button or a double click on the title bar) and, when the app
    /// opens, fills the screen again from that, whatever size the owner gave the window since. Only the
    /// tiling is taken away, before the window opens: the size and place saved with it stay.
    static let windowFrameKey = "NSWindow Frame archive"
    static func forgetWindowTiling(in defaults: UserDefaults = .standard) {
        guard let saved = defaults.string(forKey: windowFrameKey) else { return }
        let untiled = untiledFrame(saved)
        if untiled != saved { defaults.set(untiled, forKey: windowFrameKey) }
    }
    /// "0 0 1200 800 0 0 1920 1080 {\"tilingState\":…}" → "0 0 1200 800 0 0 1920 1080 ".
    static func untiledFrame(_ saved: String) -> String {
        guard let brace = saved.firstIndex(of: "{"), saved[brace...].contains("tilingState") else { return saved }
        return String(saved[..<brace])
    }
}

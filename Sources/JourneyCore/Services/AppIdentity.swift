import Foundation

/// The names macOS knows the app by: its bundle identifier, which is also its preferences domain, its
/// Caches folder and its log subsystem, and the file extension of a library.
public enum AppIdentity {
    public static let bundleID = "com.trailback.app"
    /// The identifier the app had while it was called Journey. Its preferences and caches are carried
    /// over once (`EarlierInstallCarryOver`); nothing is written to it.
    public static let earlierBundleID = "com.journey.archive"
    public static let logSubsystem = bundleID

    /// The extension a new library gets.
    public static let libraryExtension = "trailback"
    /// Every extension a library may have: libraries made before the rename keep theirs and still open.
    public static let libraryExtensions: Set<String> = [libraryExtension, "journeylibrary"]
    /// Whether a file or folder name is a library's, so photo searches never read a library's insides.
    public static func isLibraryName(_ name: some StringProtocol) -> Bool {
        libraryExtensions.contains((String(name) as NSString).pathExtension.lowercased())
    }

    /// The app's own folder in Caches. On Windows Foundation's Caches is the temporary folder, which Windows
    /// and its cleaners empty: a trip's roads would then be read all over again (a minute for a long trip)
    /// and downloaded maps lost. There the folder is kept in the user's local app data instead.
    public static var cachesFolder: URL? {
        #if os(Windows)
        windowsCaches
        #else
        cachesFolder(named: bundleID)
        #endif
    }
    public static func cachesFolder(named name: String) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(name, isDirectory: true)
    }

    #if os(Windows)
    private static let windowsCaches: URL? = {
        let temporary = cachesFolder(named: bundleID)
        guard let local = ProcessInfo.processInfo.environment["LOCALAPPDATA"], !local.isEmpty else { return temporary }
        return keptCaches(localAppData: URL(fileURLWithPath: local, isDirectory: true), temporary: temporary)
    }()
    #endif

    /// The caches folder inside `localAppData`. What an earlier version left in `temporary` moves there once,
    /// while the new folder does not exist; if it cannot be moved, the caches are built again.
    static func keptCaches(localAppData: URL, temporary: URL?, fileManager: FileManager = .default) -> URL {
        let own = localAppData.appendingPathComponent(bundleID, isDirectory: true)
        let kept = own.appendingPathComponent("Caches", isDirectory: true)
        if let temporary, !fileManager.fileExists(atPath: kept.path), fileManager.fileExists(atPath: temporary.path) {
            try? fileManager.createDirectory(at: own, withIntermediateDirectories: true)
            try? fileManager.moveItem(at: temporary, to: kept)
        }
        return kept
    }
}

/// On the first launch after the rename, what the app kept under its earlier identifier comes along: the
/// preferences (the last library, Settings, window sizes, registered offline stores) and the Caches folder.
/// Only copied, never moved: the earlier app, if still installed, keeps working with its own.
public enum EarlierInstallCarryOver {
    /// Set in the new domain once the earlier preferences have been copied, and once the earlier caches
    /// have. Each copy happens once: what the app later changes or clears never comes back.
    public static let preferencesMarker = "carryOver.preferences.v1"
    public static let cachesMarker = "carryOver.caches.v1"

    /// Copies the earlier preferences domain into the new one, once, when the earlier one has something.
    /// What the new domain held before (a default a launch set before it quit for the open earlier app, a store
    /// the build tool registered) stays unless the earlier domain has the same key: the earlier value wins,
    /// as the owner chose it. Returns whether it copied.
    @discardableResult
    public static func carryPreferences(from earlier: String = AppIdentity.earlierBundleID, to current: String = AppIdentity.bundleID,
        read: (String) -> [String: Any]? = { UserDefaults.standard.persistentDomain(forName: $0) },
        write: ([String: Any], String) -> Void = { UserDefaults.standard.setPersistentDomain($0, forName: $1) }) -> Bool {
        let present = read(current) ?? [:]
        guard present[preferencesMarker] == nil, let old = read(earlier), !old.isEmpty else { return false }
        var merged = present.merging(old) { _, earlier in earlier }
        merged[preferencesMarker] = true
        write(merged, current)
        return true
    }

    /// Copies each item of the earlier Caches folder that the new folder does not hold yet. On APFS a copy is
    /// a clone: it takes no more disk until one side changes. Folders macOS keeps for itself there
    /// (`com.apple.*`) stay behind. Returns the names copied.
    @discardableResult
    public static func carryCaches(from earlier: URL, to current: URL, fileManager: FileManager = .default) -> [String] {
        guard let items = try? fileManager.contentsOfDirectory(atPath: earlier.path) else { return [] }
        guard (try? fileManager.createDirectory(at: current, withIntermediateDirectories: true)) != nil else { return [] }
        var copied: [String] = []
        for name in items.sorted() where !name.hasPrefix("com.apple.") && !name.hasPrefix(".") {
            let destination = current.appendingPathComponent(name)
            guard !fileManager.fileExists(atPath: destination.path),
                  (try? fileManager.copyItem(at: earlier.appendingPathComponent(name), to: destination)) != nil else { continue }
            copied.append(name)
        }
        return copied
    }

    /// Run at launch, before anything reads or writes the preferences. Only the installed app (one with the
    /// new bundle identifier) does it: a test run or a bare development build leaves every domain alone.
    /// Nothing is copied while the app from before the rename is open: it may still be writing both, and the
    /// renamed app quits at once to leave it the library, so a copy then would be a snapshot. Whatever that
    /// short launch writes does not stop the copy on the next one: each copy is marked done in the new
    /// domain, not judged by the domain being empty. Returns whether it looked for anything to copy.
    @discardableResult
    public static func runAtLaunch(bundleIdentifier: String? = Bundle.main.bundleIdentifier, earlierAppIsRunning: () -> Bool,
        read: (String) -> [String: Any]? = { UserDefaults.standard.persistentDomain(forName: $0) },
        write: ([String: Any], String) -> Void = { UserDefaults.standard.setPersistentDomain($0, forName: $1) },
        earlierCaches: URL? = AppIdentity.cachesFolder(named: AppIdentity.earlierBundleID),
        currentCaches: URL? = AppIdentity.cachesFolder) -> Bool {
        guard bundleIdentifier == AppIdentity.bundleID, !earlierAppIsRunning() else { return false }
        carryPreferences(read: read, write: write)
        if let earlierCaches, let currentCaches, read(AppIdentity.bundleID)?[cachesMarker] == nil,
           FileManager.default.fileExists(atPath: earlierCaches.path) {
            carryCaches(from: earlierCaches, to: currentCaches)
            var present = read(AppIdentity.bundleID) ?? [:]
            present[cachesMarker] = true
            write(present, AppIdentity.bundleID)
        }
        return true
    }
}

import Foundation

/// Whether a folder is a package (an app, a Photos library, a document bundle) that a photo walk leaves
/// closed, as Finder shows it as one file.
///
/// macOS answers from the folder's type. swift-corelibs-foundation calls every folder with a dot in its
/// name a package ("Trip 2024.06" too) and its enumerator ignores `.skipsPackageDescendants`, so off
/// macOS the answer comes from the package extensions a Mac drive or a copied library holds.
enum FolderPackages {
    static let extensions: Set<String> = [
        "app", "appex", "bundle", "framework", "plugin", "kext", "xpc", "qlgenerator", "mdimporter", "prefpane", "saver",
        "photoslibrary", "photolibrary", "aplibrary", "migratedphotolibrary", "imovielibrary", "theater", "fcpbundle",
        "tvlibrary", "musiclibrary", "logicx", "band", "rtfd", "pages", "numbers", "key", "xcodeproj", "xcworkspace",
        "playground", "swiftpm", "dSYM", "lproj", "xcassets", "scriptd", "workflow", "action", "sparsebundle", "photoboothlibrary",
    ].reduce(into: Set<String>()) { $0.insert($1.lowercased()) }

    /// `reported`: the folder's `isPackage` resource value, which macOS answers and is used as is there.
    static func isPackage(_ url: URL, isDirectory: Bool, reported: Bool?) -> Bool {
        #if canImport(Darwin)
        return reported == true
        #else
        return isDirectory && extensions.contains(url.pathExtension.lowercased())
        #endif
    }

    static func isPackage(_ url: URL) -> Bool {
        #if !canImport(Darwin)
        // A package is a folder with one of these extensions: a file with any other name is not one, and needs no look at the disk.
        guard extensions.contains(url.pathExtension.lowercased()) else { return false }
        #endif
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else { return false }
        return isPackage(url, isDirectory: values.isDirectory == true, reported: values.isPackage)
    }

    /// Off macOS the enumerator walks into packages; true when `candidate` is one and was skipped.
    static func skipIfPackage(_ candidate: URL, in enumerator: FileManager.DirectoryEnumerator) -> Bool {
        #if canImport(Darwin)
        return false
        #else
        guard isPackage(candidate) else { return false }
        enumerator.skipDescendants()
        return true
        #endif
    }
}

import Foundation

/// A file written whole and put in place in one step, so that a program killed half way leaves the old file or none, never half of one.
public enum ReplaceableFile {
    /// On the Mac this is `Data.write(options: .atomic)` as before. Elsewhere Foundation's atomic write also flushes the file to
    /// the disk before the rename (a wait of milliseconds on Windows and many file systems, once per file: most of a big import).
    /// Here the rename alone makes the file appear whole; the flush is left out for files the app can make again
    /// (thumbnails), which a power cut may leave empty and the next scan makes again.
    public static func write(_ data: Data, to url: URL, flushing: Bool = true) throws {
        #if canImport(Darwin)
        try data.write(to: url, options: .atomic)
        #else
        if flushing {
            #if os(Linux)
            try data.write(to: url, options: .atomic)
            #else
            // Foundation's atomic write on Windows fails on exFAT and FAT drives ("NSCocoaErrorDomain 512": the swap of its
            // temporary file is not allowed there). Those drives get the file by the plainer ways below.
            do { try data.write(to: url, options: .atomic) } catch { try writeWithoutAtomicSwap(data, to: url) }
            #endif
            return
        }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        do {
            // One open, one write, one close (no `.atomic`: that flushes to the disk at the close). A file made with `createFile`
            // and then opened again, and a move that first looks at both names, were eleven calls a thumbnail, and on Windows
            // every open is a look by Defender.
            try data.write(to: temporary)
            #if os(Linux)
            // `rename` puts the new file over a taken name by itself.
            guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            #else
            // The name may be taken (a thumbnail made again): the new file goes over it.
            try replace(url, with: temporary)
            #endif
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        #endif
    }

    #if !canImport(Darwin) && !os(Linux)
    /// A temporary file in the same folder moved over the name; where that is refused too, the old file removed and the new one moved in,
    /// and as the last way the file written over in place (a program killed in that moment leaves a half file, as on any plain write).
    private static func writeWithoutAtomicSwap(_ data: Data, to url: URL) throws {
        let manager = FileManager.default
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        defer { try? manager.removeItem(at: temporary) }
        if (try? data.write(to: temporary)) != nil {
            if (try? manager.moveItem(at: temporary, to: url)) != nil { return }
            if (try? replace(url, with: temporary)) != nil { return }
        }
        try data.write(to: url)
    }
    #endif

    /// Puts `source` in place of `destination` (which may exist). Foundation's `replaceItemAt` is not implemented on Windows and stops the
    /// whole program there (`fatalError`, which no `try?` catches), so off the Mac it is never called: the old file is removed
    /// and the new one moved in. Every file replacement in the core goes through here (a test reads the sources for a direct call).
    public static func replace(_ destination: URL, with source: URL) throws {
        let manager = FileManager.default
        #if canImport(Darwin)
        if manager.fileExists(atPath: destination.path) { _ = try manager.replaceItemAt(destination, withItemAt: source) }
        else { try manager.moveItem(at: source, to: destination) }
        #else
        if manager.fileExists(atPath: destination.path) { try manager.removeItem(at: destination) }
        try manager.moveItem(at: source, to: destination)
        #endif
    }
}

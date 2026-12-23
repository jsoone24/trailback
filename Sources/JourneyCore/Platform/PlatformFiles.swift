import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#endif

// The few C file calls the core makes, named so that a type's own `open`/`close` never shadows them,
// and spelled once per C library. On a Mac they are exactly the Darwin calls the core made before.

/// `open(2)`: a descriptor, or -1 with `errno` set.
func systemOpen(_ path: String, _ flags: Int32, _ mode: UInt32 = 0) -> Int32 {
    #if os(Windows)
    // The wide-character open, so that a path outside the ANSI code page (a Korean folder name) opens;
    // binary mode, so that no byte is translated; the mode only matters with `O_CREAT`.
    var descriptor: Int32 = -1
    // A network share is written `//host/share/…` inside the core; the system call wants the backslash spelling.
    let mended = WindowsFileGuard.mended(path)
    let path = mended.hasPrefix("//") ? mended.replacingOccurrences(of: "/", with: "\\") : mended
    let failed = path.withCString(encodedAs: UTF16.self) {
        _wsopen_s(&descriptor, $0, flags | _O_BINARY, _SH_DENYNO, mode == 0 ? 0 : _S_IREAD | _S_IWRITE)
    }
    return failed == 0 ? descriptor : -1
    #else
    return open(path, flags, mode_t(mode))
    #endif
}

/// `close(2)`.
@discardableResult
func systemClose(_ descriptor: Int32) -> Int32 {
    #if os(Windows)
    return _close(descriptor)
    #else
    return close(descriptor)
    #endif
}

/// `pread(2)`: up to `count` bytes at `offset`, the number read (0 at the end), or -1 with `errno` set.
/// Off POSIX the descriptor's position moves; every caller opens its own descriptor per read.
func systemPositionalRead(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int, _ offset: Int) -> Int {
    #if os(Windows)
    guard _lseeki64(descriptor, Int64(offset), SEEK_SET) >= 0 else { return -1 }
    return Int(_read(descriptor, buffer, UInt32(min(count, Int(Int32.max)))))
    #else
    return pread(descriptor, buffer, count, off_t(offset))
    #endif
}

/// Whether the plain open of a file for reading works: nil when it does, else the `errno` it gave.
/// macOS holds this call back for a folder the app may not read, so it tells "not allowed" from "absent".
func systemReadProbe(_ path: String) -> Int32? {
    let descriptor = systemOpen(path, O_RDONLY)
    guard descriptor >= 0 else { return errno }
    systemClose(descriptor)
    return nil
}

/// The modification time of a `stat` result, in whole seconds since 1970.
func systemModificationSeconds(_ info: stat) -> Int {
    #if canImport(Darwin)
    return Int(info.st_mtimespec.tv_sec)
    #elseif os(Windows)
    return Int(info.st_mtime)
    #else
    return Int(info.st_mtim.tv_sec)
    #endif
}

#if !canImport(ObjectiveC)
/// Without Objective-C there is no autorelease pool to drain: the body simply runs.
func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result { try body() }
#endif

/// `write(2)`: the number written, or -1 with `errno` set.
func systemWrite(_ descriptor: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int {
    #if os(Windows)
    return Int(_write(descriptor, buffer, UInt32(min(count, Int(Int32.max)))))
    #else
    return write(descriptor, buffer, count)
    #endif
}

/// `truncate(2)`: cuts (or extends) the file at `path` to `length` bytes.
func systemTruncate(_ path: String, _ length: Int) -> Bool {
    #if os(Windows)
    guard let handle = FileHandle(forWritingAtPath: path) else { return false }
    defer { try? handle.close() }
    return (try? handle.truncate(atOffset: UInt64(length))) != nil
    #else
    return truncate(path, off_t(length)) == 0
    #endif
}

/// The first `length` bytes of a file, read-only: mapped where the system maps files (`mmap`),
/// else read into memory. Give the result back to `systemUnmap`.
func systemMapReadOnly(_ path: String, _ length: Int) -> UnsafeRawBufferPointer? {
    guard length > 0 else { return nil }
    #if os(Windows)
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: length), data.count == length else { return nil }
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: length, alignment: 16)
    data.copyBytes(to: buffer)
    return UnsafeRawBufferPointer(buffer)
    #else
    let descriptor = open(path, O_RDONLY)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    guard let pointer = mmap(nil, length, PROT_READ, MAP_PRIVATE, descriptor, 0), pointer != MAP_FAILED else { return nil }
    return UnsafeRawBufferPointer(start: pointer, count: length)
    #endif
}

func systemUnmap(_ map: UnsafeRawBufferPointer) {
    guard let base = map.baseAddress else { return }
    #if os(Windows)
    UnsafeMutableRawPointer(mutating: base).deallocate()
    #else
    munmap(UnsafeMutableRawPointer(mutating: base), map.count)
    #endif
}

/// Sets a file's modification time to now (`utimes(path, NULL)`).
func systemTouch(_ path: String) {
    #if os(Windows)
    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path)
    #else
    utimes(path, nil)
    #endif
}

/// Whether `needle` occurs in `haystack` (`memmem`, or a plain search where there is none).
func systemContains(_ haystack: UnsafeBufferPointer<UInt8>, _ needle: UnsafeBufferPointer<UInt8>) -> Bool {
    guard needle.count > 0 else { return true }
    guard let big = haystack.baseAddress, let small = needle.baseAddress, haystack.count >= needle.count else { return false }
    #if os(Windows)
    let first = small[0], last = haystack.count - needle.count
    var at = 0
    while at <= last {
        if big[at] == first, memcmp(big + at, small, needle.count) == 0 { return true }
        at += 1
    }
    return false
    #elseif os(Linux)
    return gnuMemmem(big, haystack.count, small, needle.count) != nil
    #else
    return memmem(big, haystack.count, small, needle.count) != nil
    #endif
}

/// The whole file, read through `systemOpen` so that a path on a Windows share or drive root (which a URL round trip bends)
/// opens. nil when it cannot be read.
func systemReadWholeFile(_ path: String) -> Data? {
    let descriptor = systemOpen(path, O_RDONLY)
    guard descriptor >= 0 else { return nil }
    defer { systemClose(descriptor) }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 1 << 20)
    var offset = 0
    while true {
        let count = buffer.withUnsafeMutableBytes { systemPositionalRead(descriptor, $0.baseAddress!, $0.count, offset) }
        if count < 0 { return nil }
        if count == 0 { break }
        data.append(buffer, count: count)
        offset += count
    }
    return data
}

#if os(Linux)
// glibc before 2.38 hides memmem unless _GNU_SOURCE is set, which the Swift module does not do (Ubuntu 22.04).
@_silgen_name("memmem")
private func gnuMemmem(_ haystack: UnsafeRawPointer?, _ haystackLength: Int, _ needle: UnsafeRawPointer?, _ needleLength: Int) -> UnsafeMutableRawPointer?
#endif

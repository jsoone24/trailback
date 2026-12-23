import Foundation
#if canImport(zlib)
import zlib
#endif

/// Keep the supplied bytes for identity and export. Only the parser needs XML.
enum OSMFileContents {
    static let maxBytes = 64 * 1024 * 1024
    static func isGzip(_ bytes: Data) -> Bool { bytes.starts(with: [0x1f, 0x8b]) }

    static func xml(_ data: Data) throws -> Data {
        guard !data.isEmpty, data.count <= maxBytes else { throw sizeError }
        guard isGzip(data) else { return data }
        return try inflateMember(data, limit: maxBytes, peek: false)
    }

    /// Advisory metadata for the file chooser; the full import separately verifies the trailer.
    static func declarationPrefix(_ data: Data) throws -> Data {
        guard isGzip(data) else { return Data(data.prefix(65_536)) }
        return try inflateMember(data, limit: 65_536, peek: true)
    }

    private static var sizeError: LibraryError { .temporal(String(localized: "압축 전후 모두 64MiB 이하인 OSM 파일을 선택하세요.")) }
    private static var formatError: LibraryError { .temporal(String(localized: "gzip 지도 파일이 불완전하거나 형식을 읽을 수 없습니다. OSM 파일 하나가 압축된 자료를 선택하세요.")) }

    #if !canImport(zlib)
    private static func inflateMember(_ data: Data, limit: Int, peek: Bool) throws -> Data {
        do {
            return try GzipInflater.member(data, limit: limit, peek: peek)
        } catch GzipInflater.Failure.size {
            throw sizeError
        } catch GzipInflater.Failure.format {
            throw formatError
        }
    }
    #else
    private static func inflateMember(_ data: Data, limit: Int, peek: Bool) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, MAX_WBITS + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw formatError }
        defer { inflateEnd(&stream) }
        var result = Data(), chunk = [UInt8](repeating: 0, count: 64 * 1024)
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            stream.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(raw.count)
            while true {
                try Task.checkCancellation()
                let (status, produced) = chunk.withUnsafeMutableBufferPointer { buffer in
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = uInt(buffer.count)
                    let status = inflate(&stream, Z_NO_FLUSH)
                    return (status, buffer.count - Int(stream.avail_out))
                }
                guard status == Z_OK || status == Z_STREAM_END else { throw formatError }
                guard peek || produced <= limit - result.count else { throw sizeError }
                result.append(contentsOf: chunk.prefix(min(produced, limit - result.count)))
                if peek && result.count == limit { break }
                if status == Z_STREAM_END {
                    guard !result.isEmpty, peek || stream.avail_in == 0 else { throw formatError }
                    break
                }
                // A prefix read can stop before a member's trailer.
                if peek && stream.avail_in == 0 { break }
                guard produced > 0 || stream.avail_in > 0 else { throw formatError }
            }
        }
        return result
    }
    #endif
}

import Compression
import Foundation

extension WorldTimeZoneIndex {
    /// The index from the app's compressed asset and its manifest. A content-addressed expanded cache
    /// permits mmap lookup without keeping the expanded polygon buffer on the Swift heap.
    /// A kept cache's digest and its reading are worked out side by side; the reading is used only when the
    /// digest holds, and set aside with any error it met otherwise, as if it had not been made. `width` 1
    /// reads it only after the digest held, as before.
    public static func expanded(compressed url: URL, manifest manifestURL: URL, width: Int = RoutingTuning.workers) throws -> WorldTimeZoneIndex {
        struct Manifest: Decodable { let indexSHA256: String; let indexBytes: Int }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        guard (1...200_000_000).contains(manifest.indexBytes), manifest.indexSHA256.count == 64 else {
            throw LibraryError.temporal(String(localized: "시간대 자료 명세를 확인할 수 없습니다."))
        }
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-TimeZones-\(manifest.indexSHA256).jtz")
        if let retained = try? Data(contentsOf: cache, options: .mappedIfSafe), retained.count == manifest.indexBytes {
            if width <= 1 {
                if FileDigest.sha256(retained) == manifest.indexSHA256 { return try WorldTimeZoneIndex(url: cache) }
            } else {
                enum Look { case digest(Bool), index(Result<WorldTimeZoneIndex, any Error>) }
                let looks = ParallelWork.mapInOrder([0, 1], width: 2) { look -> Look in
                    look == 0 ? .digest(FileDigest.sha256(retained) == manifest.indexSHA256) : .index(Result { try WorldTimeZoneIndex(url: cache) })
                }
                if case .digest(true) = looks[0], case .index(let index) = looks[1] { return try index.get() }
            }
        }
        let compressed = try Data(contentsOf: url, options: .mappedIfSafe)
        guard compressed.count > 16, compressed.prefix(8) == Data("JTZLZF01".utf8),
              compressed.withUnsafeBytes({ UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self)) }) == UInt64(manifest.indexBytes) else {
            throw LibraryError.temporal(String(localized: "압축 시간대 자료를 확인할 수 없습니다."))
        }
        var expanded = Data(count: manifest.indexBytes)
        let count = expanded.withUnsafeMutableBytes { destination in
            compressed.withUnsafeBytes { source in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, manifest.indexBytes,
                    source.bindMemory(to: UInt8.self).baseAddress!.advanced(by: 16), compressed.count - 16, nil, COMPRESSION_LZFSE)
            }
        }
        guard count == manifest.indexBytes, FileDigest.sha256(expanded) == manifest.indexSHA256 else {
            throw LibraryError.temporal(String(localized: "시간대 경계 자료의 내용 검증에 실패했습니다."))
        }
        try expanded.write(to: cache, options: .atomic)
        return try WorldTimeZoneIndex(url: cache)
    }
}

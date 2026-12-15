import Foundation
import Compression

// Asset preparation only; no user archive or network access.
guard CommandLine.arguments.count == 3 else { fatalError("input.jtz output.jtz.lzfse") }
let source = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]), options: .mappedIfSafe)
let capacity = source.count + 65_536
let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
defer { destination.deallocate() }
let count = source.withUnsafeBytes { bytes in
    compression_encode_buffer(destination, capacity, bytes.bindMemory(to: UInt8.self).baseAddress!, source.count, nil, COMPRESSION_LZFSE)
}
guard count > 0 else { fatalError("Compression failed") }
var result = Data("JTZLZF01".utf8)
var size = UInt64(source.count).littleEndian
withUnsafeBytes(of: &size) { result.append(contentsOf: $0) }
result.append(destination, count: count)
try result.write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
print("Compressed timezone asset: \(source.count) → \(result.count) bytes")

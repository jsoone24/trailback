import Foundation

/// Mends a HEIF whose auxiliary image (a depth map, an alpha plane) points at an item that is not in
/// the file, which some editors leave behind after they strip a portrait photo's depth data. libheif
/// refuses the whole file then ("Non-existing depth image referenced"); ImageIO shows the photo. The
/// mend renames every `auxl` reference to a type no reader knows, in place, so the primary picture
/// reads as it would without its auxiliary images. Nothing moves, so every offset stays valid.
public enum HeifReferences {
    /// Nil when the file has no `meta`/`iref` with an `auxl` reference to rename.
    public static func droppingAuxiliaryLinks(_ bytes: Data) -> Data? {
        var data = Data(bytes)
        var renamed = false
        data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            guard let meta = child("meta", in: raw, from: 0, to: raw.count),
                  let iref = child("iref", in: raw, from: meta.body + 4, to: meta.end) else { return }
            // `iref` is a full box: its references start after version and flags.
            var at = iref.body + 4
            while let box = header(raw, at: at, limit: iref.end) {
                if box.type == "auxl" {
                    raw[at + 4] = UInt8(ascii: "x"); raw[at + 5] = UInt8(ascii: "a")
                    raw[at + 6] = UInt8(ascii: "u"); raw[at + 7] = UInt8(ascii: "x")
                    renamed = true
                }
                at = box.end
            }
        }
        return renamed ? data : nil
    }

    private struct Box { let type: String; let body: Int; let end: Int }

    private static func header(_ raw: UnsafeMutableRawBufferPointer, at: Int, limit: Int) -> Box? {
        guard at + 8 <= limit else { return nil }
        var size = Int(raw[at]) << 24 | Int(raw[at + 1]) << 16 | Int(raw[at + 2]) << 8 | Int(raw[at + 3])
        var body = at + 8
        if size == 1 {
            guard at + 16 <= limit else { return nil }
            size = (0..<8).reduce(0) { $0 << 8 | Int(raw[at + 8 + $1]) }
            body = at + 16
        } else if size == 0 {
            size = limit - at
        }
        guard size >= body - at, at + size <= limit else { return nil }
        let type = String(decoding: [raw[at + 4], raw[at + 5], raw[at + 6], raw[at + 7]], as: UTF8.self)
        return Box(type: type, body: body, end: at + size)
    }

    private static func child(_ type: String, in raw: UnsafeMutableRawBufferPointer, from: Int, to: Int) -> Box? {
        var at = from
        while let box = header(raw, at: at, limit: to) {
            if box.type == type { return box }
            at = box.end
        }
        return nil
    }
}

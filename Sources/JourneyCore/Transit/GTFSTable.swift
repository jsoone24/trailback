import Foundation

/// GTFS CSV subset: UTF-8/BOM, quoted commas/quotes, LF/CRLF; control characters in values reject.
public struct GTFSTable: Sendable {
    public let fields: [String]
    public let rows: [[String: String]]
    public static func parse(_ data: Data) throws -> Self {
        guard data.count <= 64 * 1024 * 1024, var text = String(data: data, encoding: .utf8) else {
            throw LibraryError.temporal("GTFS files must be UTF-8 text no larger than 64 MiB each.")
        }
        if text.first == "\u{feff}" { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        var records: [[String]] = [], record: [String] = [], field = ""
        var quoted = false, closed = false, fieldStarted = false
        let scalars = Array(text.unicodeScalars)
        var index = 0
        func invalid() -> LibraryError { .temporal("Malformed GTFS CSV: check quotes, columns and forbidden control characters.") }
        while index < scalars.count {
            if index % 8192 == 0 { try Task.checkCancellation() }
            let ch = scalars[index]
            if ch == "\t" || ch == "\r" || ch.value < 32 && ch != "\n" { throw invalid() }
            if quoted {
                if ch == "\n" { throw invalid() }
                if ch == "\"" {
                    if index + 1 < scalars.count, scalars[index + 1] == "\"" { field.append("\""); index += 1 }
                    else { quoted = false; closed = true }
                } else { field.unicodeScalars.append(ch) }
            } else if ch == "," || ch == "\n" {
                record.append(field); field = ""; closed = false; fieldStarted = false
                if ch == "\n" {
                    if record != [""] { records.append(record) }
                    record = []
                    guard records.count <= 1_000_000 else { throw LibraryError.temporal("Choose a smaller GTFS extract (at most one million rows per file).") }
                }
            } else if ch == "\"" {
                guard !fieldStarted, !closed else { throw invalid() }
                quoted = true; fieldStarted = true
            } else {
                guard !closed else { throw invalid() }
                field.unicodeScalars.append(ch); fieldStarted = true
            }
            index += 1
        }
        guard !quoted else { throw invalid() }
        if fieldStarted || closed || !record.isEmpty { record.append(field); records.append(record) }
        guard let fields = records.first, fields.allSatisfy({ !$0.isEmpty }), Set(fields).count == fields.count,
              records.dropFirst().allSatisfy({ $0.count == fields.count }) else { throw invalid() }
        return Self(fields: fields, rows: records.dropFirst().map { Dictionary(uniqueKeysWithValues: zip(fields, $0)) })
    }
}

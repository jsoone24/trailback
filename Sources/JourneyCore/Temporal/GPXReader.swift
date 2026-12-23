import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

final class GPXReader: NSObject, XMLParserDelegate {
    private let sourceID: UUID
    private var segment = 0
    private var index = 0
    private var coordinates: [String: String]?
    /// The trimmed text of the point's last `<time>`; it is turned into a date once the whole file is read.
    private var timeText: String?
    private enum Node { case root, track, segment, point, time, other }
    private var stack = [Node]()
    private var rootNamespace = "", times = 0
    private var text = ""
    private var rootSeen = false
    private(set) var points: [TrackObservation] = []
    private(set) var warnings: [String] = []
    /// The points in file order, each either read whole but for its time or set aside with its number.
    private enum Pending { case point(coordinate: GeoCoordinate, segment: Int, index: Int, time: String), skipped(index: Int) }
    private var pending: [Pending] = []
    init(sourceID: UUID) { self.sourceID = sourceID }

    func read(_ data: Data) throws {
        guard let sourceText = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16),
              sourceText.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil else {
            throw LibraryError.temporal(String(localized: "GPX 파일은 UTF-8 또는 UTF-16 XML이어야 하며 외부 정의를 포함할 수 없습니다."))
        }
        let parser = XMLInput.parser(data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        guard parser.parse(), parser.parserError == nil, rootSeen, stack.isEmpty else {
            throw LibraryError.temporal(String(localized: "GPX 문서 구조를 읽지 못했습니다. 파일을 끝까지 내보냈는지 확인하세요."))
        }
        // The points' times are read in runs, all runs side by side, and joined in order; the points and
        // their warnings then follow in file order, as when each time was read as it was met.
        let pending = self.pending
        self.pending = []
        let run = max(256, pending.count / (RoutingTuning.workers * 4) + 1)
        let times = ParallelWork.mapInOrder(Array(stride(from: 0, to: pending.count, by: run))) { first -> [Date?] in
            pending[first..<min(first + run, pending.count)].map { entry -> Date? in
                guard case let .point(_, _, _, time) = entry else { return nil }
                return EvidenceTime.parse(time)
            }
        }.flatMap { $0 }
        for (entry, timestamp) in zip(pending, times) {
            switch entry {
            case let .point(coordinate, segment, index, _):
                guard let timestamp else {
                    warn("트랙 지점 \(index)의 좌표 또는 시각을 확인할 수 없어 건너뛰었습니다.")
                    continue
                }
                points.append(TrackObservation(sourceID: sourceID, segmentID: "gpx-segment-\(segment)", timestamp: timestamp,
                    coordinate: coordinate, accuracyMeters: nil, origin: .recordedTrack, sourcePath: "trkseg/\(segment)/trkpt/\(index)"))
            case let .skipped(index):
                warn("트랙 지점 \(index)의 좌표 또는 시각을 확인할 수 없어 건너뛰었습니다.")
            }
        }
        if points.isEmpty { warn("촬영 시각과 비교할 트랙 지점이 없습니다. 경유지와 계획 경로는 원래 파일에 보존합니다.") }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes fields: [String: String] = [:]) {
        let ns = namespaceURI ?? ""
        if stack.isEmpty {
            guard !rootSeen, name == "gpx", ["", "http://www.topografix.com/GPX/1/0", "http://www.topografix.com/GPX/1/1"].contains(ns) else { parser.abortParsing(); return }
            rootSeen = true; rootNamespace = ns; stack.append(.root); return
        }
        let node: Node
        switch (stack.last!, name, ns == rootNamespace) {
        case (.root, "trk", true): node = .track
        case (.track, "trkseg", true): node = .segment; segment += 1
        case (.segment, "trkpt", true):
            node = .point; coordinates = fields; timeText = nil; times = 0; index += 1
        case (.point, "time", true):
            node = .time; text = ""; times += 1
        default: node = .other
        }
        stack.append(node)
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if stack.last == .time, text.utf8.count <= 128 { text += string }
    }
    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if stack.last == .time, let value = String(data: data, encoding: .utf8) { self.parser(parser, foundCharacters: value) }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let node = stack.popLast()
        if node == .time { timeText = text.trimmingCharacters(in: .whitespacesAndNewlines); text = "" }
        if node == .point {
            defer { coordinates = nil; timeText = nil }
            // The time is read after the whole file (`read`); a point without one is set aside now, in order.
            guard let fields = coordinates, let lat = fields["lat"].flatMap(Double.init), let lon = fields["lon"].flatMap(Double.init),
                  let coordinate = try? GeoCoordinate(latitude: lat, longitude: lon), times == 1, let timeText else {
                pending.append(.skipped(index: index))
                return
            }
            pending.append(.point(coordinate: coordinate, segment: segment, index: index, time: timeText))
        }
    }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { nil }
    private func warn(_ value: String) { if warnings.count < 100 { warnings.append(value) } }
}

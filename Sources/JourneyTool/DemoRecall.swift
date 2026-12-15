import Foundation
import JourneyCore

enum DemoRecall {
    static func make(at root: URL, cameraOnly: Bool) async throws {
        guard !FileManager.default.fileExists(atPath: root.path) else { throw JourneyTool.ToolError.existingDestination }
        let photos = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for index in 0..<4 { try JourneyTool.makePhoto(at: photos.appendingPathComponent("Camera-\(index).jpg"), index: index) }
        try JourneyTool.makePhoto(at: photos.appendingPathComponent(cameraOnly ? "Camera-reference.jpg" : "Phone-GPS.jpg"), index: 0, phone: !cameraOnly)
        try JourneyTool.makePhoto(at: photos.appendingPathComponent("Day-2.jpg"), index: 2, phone: !cameraOnly, capture: "2026:06:15 11:30:00")
        try JourneyTool.makePhoto(at: photos.appendingPathComponent("Day-13.jpg"), index: 3, phone: !cameraOnly, capture: "2026:06:26 18:45:00")
        try JourneyTool.makePhoto(at: photos.appendingPathComponent("Undated.jpg"), index: 1, undated: true)
        try FileManager.default.copyItem(at: photos.appendingPathComponent("Camera-0.jpg"), to: photos.appendingPathComponent("Identical-copy.jpg"))
        let library = try LibrarySession.create(at: root.appendingPathComponent("Demo.journeylibrary"), title: cameraOnly ? "Synthetic Camera Only" : "Synthetic Recall")
        let report = try await library.reference(folder: photos, minimumAge: 0)
        var sources: [UUID] = []
        if !cameraOnly {
            try DemoEvidence.write(to: root)
            let track = """
            <gpx><trk>
            <trkseg>
            <trkpt lat="37" lon="127"><time>2026-06-14T00:00:00Z</time></trkpt>
            <trkpt lat="37.0005" lon="127.0005"><time>2026-06-14T00:01:00Z</time></trkpt>
            <trkpt lat="37.001" lon="127.001"><time>2026-06-14T00:02:00Z</time></trkpt>
            </trkseg><trkseg>
            <trkpt lat="37.001" lon="127.003"><time>2026-06-15T02:28:00Z</time></trkpt>
            <trkpt lat="37.001" lon="127.002"><time>2026-06-15T02:29:00Z</time></trkpt>
            <trkpt lat="37.001" lon="127.001"><time>2026-06-15T02:30:00Z</time></trkpt>
            </trkseg></trk></gpx>
            """
            let file = root.appendingPathComponent("Synthetic-recall-track.gpx")
            try Data(track.utf8).write(to: file, options: .withoutOverwriting)
            sources.append(try await library.importEvidence(at: file).id)
            sources.append(try await library.importEvidence(at: root.appendingPathComponent("Synthetic-semantic.json")).id)
        }
        let iso = ISO8601DateFormatter()
        let trip = try await library.saveTrip(title: cameraOnly ? "합성 카메라 사진만의 여행" : "합성 13일 돌아보기",
            start: iso.date(from: "2026-06-14T00:00:00+09:00")!, end: iso.date(from: "2026-06-26T23:59:59+09:00")!,
            timeZoneID: "Asia/Seoul", photoIDs: try await library.snapshot().photos.map(\.id), evidenceSourceIDs: sources)
        _ = try await library.analyzeTrip(tripID: trip.trip.id)
        for day in ["2026-06-14", "2026-06-15", "2026-06-26"] {
            let journal = try await library.startJournalDay(tripID: trip.trip.id, day: day)
            _ = try await library.saveJournalDay(journalID: journal.day.id, expectedRevisionID: journal.revision.id,
                title: day == "2026-06-14" ? "여행의 첫 페이지" : (day == "2026-06-15" ? "두 번째 날의 기록" : "마지막 날의 기록"),
                narrative: "합성 데이터로 만든 검증용 기록입니다. 실제 여행이나 감정에 대한 진술이 아닙니다.\n날짜를 넘겨도 이 날의 사진과 직접 쓴 문장이 각각 보존되는지 확인합니다.",
                photoIDs: journal.revision.photoIDs, knowledgeIDs: [], visitIDs: [])
        }
        print("Recall trip: \(trip.trip.id.uuidString)")
        print(report.summary)
        print(library.url.path)
    }
}

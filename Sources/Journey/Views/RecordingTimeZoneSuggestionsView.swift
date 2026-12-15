import SwiftUI
import JourneyCore

struct RecordingTimeZoneSuggestionsView: View {
    let photo: PhotoRecord
    let store: ArchiveStore
    var opensImmediately = false
    let use: (RecordingTimeZoneSuggestions.Candidate) -> Void
    @State private var candidates: [RecordingTimeZoneSuggestions.Candidate] = []
    @State private var notice = ""
    @State private var geographicZoneIDs: [String] = []
    @State private var busy = false
    @State private var showsCandidates = false
    @State private var operation: Task<Void, Never>?
    @State private var generation = UUID()

    private var context: TripWorkspace? {
        guard let workspace = store.tripWorkspace, workspace.revision.trip.photoIDs.contains(photo.id) else { return nil }
        return workspace
    }
    private func projectedDay(_ time: Date) -> String? {
        guard let workspace = context, let days = try? store.recallDays(for: workspace) else { return nil }
        let trip = workspace.revision.trip
        guard time >= trip.start && time <= trip.end, let day = days.first(where: { $0.contains(time) }) else { return String(localized: "기존 여행 기간 밖") }
        return String(localized: "기존 일정 기준 \(String(describing: day.number))일차 · 보정하면 일차가 달라질 수 있습니다.")
    }
    var body: some View {
        DisclosureGroup("촬영 시간대 후보", isExpanded: $showsCandidates) {
            VStack(alignment: .leading, spacing: 10) {
                Text("카메라가 출발지(집)의 시간을 그대로 유지했을 수도 있습니다. 현지 시간대와 촬영 기록의 시간대를 따로 비교하며, 선택·저장 전에는 바꾸지 않습니다.")
                    .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                if candidates.isEmpty && !busy {
                    Button("위치·다른 카메라 사진으로 후보 비교") { prepare() }
                }
                if busy { ProgressView("시간대 후보 비교 중…").controlSize(.small) }
                if !notice.isEmpty { Text(notice).font(ArchiveFont.caption) }
                ForEach(candidates) { candidate in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(candidate.usesEmbeddedOffset ? String(localized: "카메라 시각 · 원본 UTC 오프셋 유지") : String(localized: "카메라 시간대: \(String(describing: candidate.equivalentZoneIDs.joined(separator: " · ")))")).font(ArchiveFont.callout)
                        let readings = RecallPhotoClockProjection.localReadings(at: candidate.correctedTime, zoneIDs: geographicZoneIDs)
                        if readings.isEmpty {
                            Text("촬영 위치의 현지 시각 미확인").font(ArchiveFont.caption)
                        } else {
                            ForEach(readings, id: \.self) { local in
                                Text(String(localized: "촬영 위치 기준 \(String(describing: local))")).font(ArchiveFont.headline)
                            }
                        }
                        if let projection = projectedDay(candidate.correctedTime) { Text(projection).font(ArchiveFont.caption) }
                        Text(ArchiveTime.utc(candidate.correctedTime)).font(ArchiveFont.caption)
                        if let seconds = candidate.minimumReferenceTimeDifference {
                            Text("원본 UTC 오프셋이 있는 500m 안의 다른 카메라 사진과 최소 \(Int(seconds.rounded()))초 차이 · 같은 순간이라는 증명은 아닙니다.")
                                .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                        } else { Text("근처의 독립적인 시각 기준 사진을 찾지 못했습니다.").font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText) }
                        // 1.0 keeps the simple time-zone correction; the side-by-side reference photo is out.
                        Button("이 후보로 미리보기") { use(candidate) }
                    }.padding(.vertical, 5)
                }
            }.padding(.top, 8)
        }
        .onAppear { if opensImmediately && !showsCandidates { showsCandidates = true; prepare() } }
        .onDisappear { operation?.cancel(); generation = UUID() }
        .onChange(of: photo.id) { operation?.cancel(); generation = UUID(); candidates = []; notice = "" }
        .onChange(of: store.session.map { ObjectIdentifier($0) }) { operation?.cancel(); generation = UUID(); candidates = []; notice = "" }
    }
    private func prepare() {
        guard !busy, let session = store.session else { return }
        busy = true; notice = ""; candidates = []
        let token = UUID(); generation = token
        let photos = store.photos, revisions = store.snapshot?.temporal.clockRevisions ?? []
        let workspace = context
        let trip = workspace?.revision.trip
        let moment = workspace?.photos.first { $0.id == photo.id }
        let embedded = photo.metadata.latitude.flatMap { lat in photo.metadata.longitude.flatMap { try? GeoCoordinate(latitude: lat, longitude: $0) } }
        let coordinate = embedded ?? moment?.coordinate
        var zones = [trip?.timeZoneID ?? TimeZone.current.identifier]
        if let workspace, let chronology = store.shownRecallChronology(for: workspace) {
            zones += chronology.days.compactMap(\.localTimeZoneID)
            zones += chronology.transitions.flatMap { [$0.fromTimeZoneID, $0.toTimeZoneID] }
        }
        if let current = store.snapshot?.temporal.clockParameters(for: photo.id)?.timeZoneID { zones.append(current) }
        let proposed = Array(Set(zones))
        operation = Task { @MainActor in
            defer { busy = false }
            do {
                let worker = Task.detached(priority: .userInitiated) {
                    let geographic = try coordinate.map { try WorldTimeZoneResource.index.get().timeZoneIDs(at: $0) } ?? []
                    let options = try RecordingTimeZoneSuggestions.candidates(photo: photo, photos: photos, clockRevisions: revisions,
                        proposedZoneIDs: Array(Set(proposed + geographic)), coordinate: embedded, trip: trip)
                    return (options, geographic)
                }
                let values = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                try Task.checkCancellation()
                guard generation == token, store.session === session, context?.revision.id == workspace?.revision.id,
                      store.snapshot?.temporal.clockRevisions == revisions else { return }
                candidates = values.0; geographicZoneIDs = values.1
                if candidates.isEmpty { notice = String(localized: "촬영 시각이나 비교할 근거가 부족합니다. 원래 시계 설정이나 확인한 시각을 직접 입력하세요.") }
            } catch is CancellationError {} catch { if generation == token, store.session === session { notice = OwnerErrorText(error).message } }
        }
    }
}

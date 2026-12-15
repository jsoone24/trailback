import SwiftUI
import JourneyCore

/// 사진 정보: when and where the photo was taken, its camera, and the two fixes, with everything
/// technical folded into 자세한 정보.
struct PhotoInspectorView: View {
    @Environment(\.undoManager) private var undoManager
    let store: ArchiveStore
    @State private var image: NSImage?
    /// The toolbar's height over the panel, kept clear by the panel itself (see `body`).
    @State private var toolbarInset: CGFloat = 0
    /// 자세한 정보 and 이전 고친 기록 stay as the owner left them while the store redraws the panel:
    /// held by the window, not by the disclosure's own state, which a redraw could start over.
    @SceneStorage("inspector.details.expanded") private var showsDetails = false
    @SceneStorage("inspector.history.expanded") private var showsHistory = false
    var body: some View {
        // The panel reaches up under the toolbar and keeps its content below it by itself. Left to the
        // window's safe area, the scrolling information drew its content a toolbar's height lower than
        // where it took clicks, so 자세한 정보 and the other controls did not answer where they showed.
        let trayShown = HoldingTraySection.isShown(store)
        VStack(spacing: 0) {
            // 임시 보관함 at the top, over the photo's information.
            if trayShown { HoldingTraySection(store: store).padding(.top, toolbarInset) }
            information(below: trayShown ? 0 : toolbarInset).frame(maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { toolbarInset = $0 }
    }

    private func information(below top: CGFloat) -> some View {
        Group {
            if let photo = store.selectedPhoto {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if let image {
                            Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 220).accessibilityLabel(photo.filename)
                        }
                        summary(photo)
                        notices(photo)
                        actions(photo)
                        ReceivedPhotoEstimateSection(store: store, photoID: photo.id)
                        DisclosureGroup("자세한 정보", isExpanded: $showsDetails) { details(photo).padding(.top, 8) }
                            .disclosureGroupStyle(InspectorDisclosureStyle())
                    }
                    .padding(20)
                    .padding(.top, top)
                }
                .task(id: "\(photo.id)-\(store.previewRevision)") { image = nil; image = await store.thumbnail(photo) }
            } else {
                ContentUnavailableView("사진을 선택하세요", systemImage: "info.circle", description: Text("찍은 시각과 장소, 카메라를 볼 수 있습니다."))
                    .padding(.top, top)
            }
        }
    }

    // MARK: What shows first

    private func summary(_ photo: PhotoRecord) -> some View {
        // The trip's moment and where the map stands the photo, looked up once per redraw.
        let found = moment(photo)
        let shown = shownCoordinate(photo, found: found)
        return VStack(alignment: .leading, spacing: 6) {
            Text(photo.filename).font(ArchiveFont.headline).textSelection(.enabled)
            Text(captureLine(photo, found: found)).font(ArchiveFont.callout).monospacedDigit().textSelection(.enabled)
            if let place = placeName(photo, shown: shown) { Text(place).font(ArchiveFont.callout).textSelection(.enabled) }
            if let basis = placeBasis(found?.moment, shown: shown) {
                Text(basis).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
            }
            Text(([photo.metadata.camera ?? String(localized: "카메라 정보 없음"), photo.metadata.lens] + [clockDoubt(found?.moment)]).compactMap { $0 }.joined(separator: " · "))
                .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
        }
    }

    /// The inferred words on the camera line when the light doubts this camera's clock; none once
    /// the owner has set the photo's time (시간 고치기 below answers it).
    private func clockDoubt(_ moment: TripPhotoMoment?) -> String? {
        guard let moment, let words = store.photoClockDoubts[moment.id] else { return nil }
        if let id = moment.clockRevisionID, store.snapshot?.temporal.clockRevisions.first(where: { $0.id == id })?.isOwnerCorrection == true { return nil }
        return words
    }

    @ViewBuilder private func notices(_ photo: PhotoRecord) -> some View {
        if store.snapshot?.unavailablePhotoIDs.contains(photo.id) == true {
            VStack(alignment: .leading, spacing: 4) {
                Label("원본 연결 끊김", systemImage: "exclamationmark.triangle").font(ArchiveFont.callout)
                Text("사진 폴더를 다시 연결하고 새로고침하세요. 저장된 사진 정보와 미리보기는 계속 볼 수 있습니다.").font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
            }
        }
        if store.snapshot?.changedPhotoIDs.contains(photo.id) == true {
            VStack(alignment: .leading, spacing: 4) {
                Label("원본 변경됨", systemImage: "exclamationmark.triangle").font(ArchiveFont.callout)
                Text("저장된 정보와 미리보기는 이전에 가져온 사진 기준입니다. 다시 분석하기 전에 원본을 확인하세요.").font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
            }
        }
        if store.snapshot?.temporal.locationIsStale(for: photo.id) == true {
            Label("시간이 바뀌어 위치를 다시 확인해야 합니다", systemImage: "exclamationmark.triangle").font(ArchiveFont.caption)
        }
    }

    private func actions(_ photo: PhotoRecord) -> some View {
        let originalMissing = store.snapshot?.unavailablePhotoIDs.contains(photo.id) == true
        return VStack(alignment: .leading, spacing: 8) {
            Button("지도에서 위치 옮기기", systemImage: "mappin.and.ellipse") { store.beginMapPlacing([photo.id]) }
                .disabled(!store.tripPhotoIDs.contains(photo.id))
                .help("열린 여행의 하루 지도에서 이 사진의 핀을 끌어 옮깁니다")
            Button("Finder에서 보기", systemImage: "folder") { store.reveal(photo) }
                .disabled(originalMissing)
                .help(originalMissing ? String(localized: "원본이 이 위치에 없어 Finder에서 보여 줄 수 없습니다. 사진 폴더를 다시 연결하세요.") : String(localized: "원본 파일을 Finder에서 보여 줍니다."))
        }
    }

    // MARK: 자세한 정보

    @ViewBuilder private func details(_ photo: PhotoRecord) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            info(String(localized: "카메라에 기록된 시각"), value: PhotoInfoText.wallTime(photo.metadata.capturedAt) ?? String(localized: "촬영 날짜 없음"),
                 detail: PhotoInfoText.cameraZone(photo.metadata.timezoneOffset))
            if let time = store.selectedCaptureTime {
                Text(ArchiveText.timeBasis(time, parameters: store.snapshot?.temporal.clockParameters(for: photo.id)))
                    .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
            }
            PhotoClockZoneSection(store: store, photo: photo).id(photo.id)
            if let location = store.snapshot?.temporal.locationRevision(for: photo.id) {
                if let estimate = location.estimate { info(String(localized: "위치를 정한 방법"), value: PhotoInfoText.estimateKind(estimate.kind)) }
                if let anchor = location.manualAnchor {
                    info(anchor.isEstimate ? String(localized: "짐작한 위치") : String(localized: "직접 고른 위치"), value: anchor.placeName.isEmpty ? (anchor.isEstimate ? String(localized: "앞뒤 사진 사이") : String(localized: "지도에서 고른 위치")) : anchor.placeName,
                         detail: anchor.reason.isEmpty ? nil : Self.placeReason(anchor.reason))
                }
            }
            PhotoSubjectControl(store: store, photo: photo).id(photo.id)
            if let description = store.photoContentIndex.document(for: photo.id) {
                info(String(localized: "사진 설명"), value: description.text,
                     detail: String(localized: "직접 확인한 AI 설명 · \(String(describing: description.reviewedAt.formatted(date: .abbreviated, time: .omitted)))"))
            }
            info(String(localized: "사진 크기"), value: String(localized: "\(String(describing: photo.metadata.width)) × \(String(describing: photo.metadata.height)) 픽셀"), detail: ByteCountFormatter.string(fromByteCount: Int64(photo.fingerprint.bytes), countStyle: .file))
            related(String(localized: "함께 촬영한 파일"), ids: store.relationships.companionIDs(for: photo.id), detail: String(localized: "같은 폴더·파일명·카메라·촬영 시각으로 찾은 짝입니다. 원본은 각각 그대로입니다."))
            related(String(localized: "파일 내용이 같은 사진"), ids: store.relationships.duplicateIDs(for: photo.id), detail: String(localized: "원본이나 연결 기록은 지우지 않았습니다."))
            let originalMissing = store.snapshot?.unavailablePhotoIDs.contains(photo.id) == true
            info(String(localized: "원본 파일"), value: store.path(for: photo), detail: originalMissing ? String(localized: "원본을 찾을 수 없음 · 마지막으로 알던 위치") : ArchiveText.label(photo.metadata.provenance))
            if let issue = photo.previewIssue { Text(issue == PhotoRecord.previewUnavailable ? String(localized: String.LocalizationValue(issue)) : issue).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText) }
            history(photo)
        }
    }

    /// Earlier time and place fixes, each one restorable: undo does not reach them after a relaunch.
    @ViewBuilder private func history(_ photo: PhotoRecord) -> some View {
        let clocks = store.snapshot?.temporal.clockRevisions.filter { $0.photoID == photo.id } ?? []
        let places = store.snapshot?.temporal.locationRevisions.filter { $0.photoID == photo.id } ?? []
        if !clocks.isEmpty || !places.isEmpty {
            DisclosureGroup("이전 고친 기록", isExpanded: $showsHistory) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(clocks.reversed()) { revision in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(localized: "시간 · \(String(describing: Self.clockReason(revision.reason)))"))
                            Text(revision.createdAt.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(ArchiveTheme.supportingText)
                            Button("이 시간으로 되돌리기") { store.restoreClock(revision) }
                        }
                    }
                    ForEach(places.reversed()) { revision in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(localized: "위치 · \(String(describing: revision.manualAnchor.map { $0.placeName.isEmpty ? String(localized: "지도에서 고른 위치") : $0.placeName } ?? (revision.estimate == nil ? String(localized: "사진에 기록된 위치") : String(localized: "추정한 위치"))))"))
                            if !revision.reason.isEmpty { Text(Self.placeReason(revision.reason)).textSelection(.enabled) }
                            Text(revision.createdAt.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(ArchiveTheme.supportingText)
                            if let previous = revision.manualAnchor {
                                Button("이 위치로 되돌리기") {
                                    store.setPhotoPlaces([photo.id: PhotoPlaceSetting(anchor: previous)], name: "위치 되돌리기", undoManager: undoManager)
                                }
                            }
                        }
                    }
                }.font(ArchiveFont.caption).padding(.top, 6)
            }
            .disclosureGroupStyle(InspectorDisclosureStyle())
        }
    }

    // MARK: Helpers

    /// The first line of a time fix's stored reason; a restore reads "이전 시간으로 되돌림". The rest
    /// (record ids, the suggestion's details) stays in the stored record.
    private static func clockReason(_ reason: String) -> String {
        let first = reason.split(separator: "\n").first.map(String.init) ?? ""
        if first.hasPrefix("시간 보정 기록 복원") || first == "이전 시간으로 되돌림" { return String(localized: "이전 시간으로 되돌림") }
        // Reasons the app saves word for word, shown in the reader's language; kept in Korean when saved.
        let saved = [LibrarySession.placeholderTimeReason + " 1초 간격으로 이어진 사진 묶음입니다.",
                     LibrarySession.placeholderTimeReason + " 다시 확인해 기록된 시각으로 되돌렸습니다."]
        if saved.contains(first) { return String(localized: String.LocalizationValue(first)) }
        if let shown = savedSentences(first) { return shown }
        return AppLanguage.isEnglish ? zoneReading(first) ?? first : first
    }
    /// A place fix's reason the app wrote itself, in the reader's language; saved as written.
    private static func placeReason(_ reason: String) -> String {
        reason == "지도에서 옮긴 위치" ? String(localized: "지도에서 옮긴 위치") : savedSentences(reason) ?? reason
    }
    /// A reason made only of sentences the app saves word for word in Korean (the received-photo
    /// estimates of `LibrarySession+SharedPhotoRecovery`, `BlockPlacement.reason`), each shown in the
    /// reader's language; nil for any other text. The saved reason is not changed.
    private static func savedSentences(_ reason: String) -> String? {
        let known: Set<String> = [
            "받은 사진의 촬영 시각을 추정했습니다.", "추정을 거두어 사진 자체의 시각으로 되돌렸습니다.", "결정을 되돌렸습니다.",
            "받은 사진의 추정 시각을 직접 확인했습니다.", "받은 사진의 추정 시각을 거두었습니다.",
            "받은 사진의 추정 위치를 직접 확인했습니다.", "받은 사진의 추정 위치 확인을 되돌렸습니다.", "GPS 측정이 아닙니다.",
            "내 사진과 같은 사진의 촬영 시각입니다.", "같은 장면을 찍은 내 사진들의 시각입니다.", "함께 받은 사진들 사이의 시각입니다.",
            "이 Mac의 사진 모델이 고른 장소의 시각입니다.", "사진에 남은 GPS 시각입니다.",
            "사진에 남은 위치에서 찍은 내 사진들의 시각입니다.", "비슷한 내 사진들이 찍힌 머문 동안의 시각입니다.",
            "묶음에 넣은 사진 · 묶음 위치로 맞춤 · 원본 GPS는 그대로"]
        let parts = reason.components(separatedBy: ". ")
        let sentences = parts.indices.map { parts[$0] + ($0 < parts.count - 1 ? "." : "") }
        guard sentences.allSatisfy(known.contains) else { return nil }
        return sentences.map(AppLanguage.shown).joined(separator: " ")
    }
    /// The reason the app wrote when it read a photo's clock in a zone (`LibrarySession.assumedZoneReason`),
    /// for an English reader: it is saved and compared in Korean, with the zone's name in the middle.
    private static func zoneReading(_ reason: String) -> String? {
        let lead = "사진에 시간대 기록이 없어 "
        guard reason.hasPrefix(lead) else { return nil }
        let body = reason.dropFirst(lead.count)
        let readings: [(String, String, (String) -> String)] = [
            ("GPS 시각(UTC)에 맞춰 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 GPS 시각(UTC)에 맞춰 \(String(describing: $0))의 시각으로 읽었습니다.") }),
            ("촬영 위치의 시간대 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 촬영 위치의 시간대 \(String(describing: $0))의 시각으로 읽었습니다.") }),
            ("앞뒤 경로가 이어지는 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 앞뒤 경로가 이어지는 \(String(describing: $0))의 시각으로 읽었습니다.") }),
            ("같은 카메라의 앞뒤 사진과 같은 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 같은 카메라의 앞뒤 사진과 같은 \(String(describing: $0))의 시각으로 읽었습니다.") }),
            ("다른 근거를 찾지 못해 여행 시간대 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 다른 근거를 찾지 못해 여행 시간대 \(String(describing: $0))의 시각으로 읽었습니다.") }),
            ("다른 근거를 찾지 못해 앞서 읽은 ", "의 시각을 그대로 둡니다.", { String(localized: "사진에 시간대 기록이 없어 다른 근거를 찾지 못해 앞서 읽은 \(String(describing: $0))의 시각을 그대로 둡니다.") }),
            ("비행 중에 찍혀 이륙 전 같은 기기의 ", " 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 비행 중에 찍혀 이륙 전 같은 기기의 \(String(describing: $0)) 시각으로 읽었습니다.") }),
            ("기내 화면의 도착지 현지 시각에 맞춰 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 기내 화면의 도착지 현지 시각에 맞춰 \(String(describing: $0))의 시각으로 읽었습니다.") }),
            ("비행기가 내린 뒤 도착지 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 비행기가 내린 뒤 도착지 \(String(describing: $0))의 시각으로 읽었습니다.") }),
        ]
        for (start, end, english) in readings where body.hasPrefix(start) && body.hasSuffix(end) && body.count >= start.count + end.count {
            return english(String(body.dropFirst(start.count).dropLast(end.count)))
        }
        return nil
    }

    /// The open trip's moment for the photo, when the trip holds it.
    private func moment(_ photo: PhotoRecord) -> (workspace: TripWorkspace, moment: TripPhotoMoment)? {
        guard let workspace = store.tripWorkspace, let moment = workspace.photos.first(where: { $0.id == photo.id }) else { return nil }
        return (workspace, moment)
    }

    /// "3월 6일 18:43 (현지) · 2일차" in the open trip; the camera's own reading elsewhere.
    private func captureLine(_ photo: PhotoRecord, found: (workspace: TripWorkspace, moment: TripPhotoMoment)?) -> String {
        let display = store.photoCaptureDisplayIndex.value(for: photo.id)
        let estimated = display?.basis == .inferred
        if let (workspace, moment) = found, let time = moment.time {
            let day = (try? store.recallDays(for: workspace)).flatMap { store.recallDay(ofPhoto: photo.id, in: workspace, days: $0) }
            let reading = RecallText.dayAndTime(time, zoneID: store.recallDisplayZone(at: time, in: workspace))
            return PhotoInfoText.captureLine(reading, isLocal: true, dayNumber: day?.number, estimated: estimated)
        }
        guard let reading = PhotoInfoText.wallTime(display?.localTimestamp) else { return String(localized: "촬영 시각 미확인") }
        return PhotoInfoText.captureLine(reading, isLocal: false, dayNumber: nil, estimated: estimated)
    }

    /// Where the photo stands: on the open trip's map, where a photo without GPS stands at the estimate
    /// made from the photos either side of it, or where its own record puts it.
    private func shownCoordinate(_ photo: PhotoRecord, found: (workspace: TripWorkspace, moment: TripPhotoMoment)?) -> GeoCoordinate? {
        if let moment = found?.moment,
           let coordinate = store.shownCoordinate(of: moment) ?? (store.impossiblePhotoIDs.contains(moment.id) ? nil : store.photoEstimates[moment.id]) {
            return coordinate
        }
        return store.selectedMapLocation
    }

    /// How the place was found; the trip map's estimate when it stands the photo away from its own GPS
    /// or places a photo that has none.
    private func placeBasis(_ moment: TripPhotoMoment?, shown: GeoCoordinate?) -> String? {
        guard let shown else { return nil }
        if let moment, (moment.locationBasis == .embedded && moment.coordinate != shown)
            || (moment.coordinate == nil && store.photoEstimates[moment.id] != nil) {
            return store.flightPathPhotoIDs.contains(moment.id) ? String(localized: "비행 경로 위 추정 위치") : String(localized: "앞뒤 사진으로 추정한 위치")
        }
        return store.selectedMapLocationBasis
    }

    /// The name the owner gave the place, else the area name already known; "위치 정보 없음" without a place.
    private func placeName(_ photo: PhotoRecord, shown: GeoCoordinate?) -> String? {
        if let anchor = store.snapshot?.temporal.locationRevision(for: photo.id)?.manualAnchor, !anchor.placeName.isEmpty { return anchor.placeName }
        guard let coordinate = shown else { return String(localized: "위치 정보 없음") }
        return store.areaNames.name(at: coordinate).map { String(localized: "\(String(describing: $0)) 주변") }
    }

    @ViewBuilder private func related(_ title: String, ids: [UUID], detail: String) -> some View {
        if !ids.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(ArchiveFont.headline)
                Text(detail).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                ForEach(Array(ids.prefix(12)), id: \.self) { id in
                    if let photo = store.photo(id) {
                        Button(photo.relativePath) { store.selectRelated(id) }.buttonStyle(.link)
                    }
                }
                if ids.count > 12 { Text("같은 내용의 사진 \(ids.count - 12)장 더 있음").font(ArchiveFont.caption) }
            }
        }
    }
    private func info(_ label: String, value: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(ArchiveFont.headline)
            Text(value).font(ArchiveFont.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let detail { Text(detail).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText) }
        }
    }
}

/// A disclosure whose whole title row, chevron and words, opens and closes it in one click.
private struct InspectorDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { configuration.isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                    configuration.label
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? String(localized: "펼침") : String(localized: "접힘"))
            if configuration.isExpanded { configuration.content }
        }
    }
}

/// 카메라 시계의 시간대: the zone the photo's camera clock is read in, changed at once (⌘Z undoes it),
/// with the zones the trip suggests and the comparison with other cameras. The time itself is typed
/// over in the itinerary (시간 바꾸기).
private struct PhotoClockZoneSection: View {
    let store: ArchiveStore
    let photo: PhotoRecord
    @Environment(\.undoManager) private var undoManager
    @State private var zones: (likely: [String], others: [String]) = ([], [])
    @State private var zoneNames: [String: String] = [:]
    private var parameters: ClockParameters? { store.snapshot?.temporal.clockParameters(for: photo.id) }
    private var readingTime: Date { store.selectedCaptureTime?.corrected ?? Date() }

    var body: some View {
        // A photo without a camera time has no clock to read in a zone.
        if photo.metadata.capturedAt != nil, parameters?.reportedCaptureTime == nil, parameters?.estimatedCaptureTime == nil {
            VStack(alignment: .leading, spacing: 8) {
                Text("카메라 시계의 시간대").font(ArchiveFont.headline)
                Picker("카메라 시계의 시간대", selection: Binding(get: { parameters?.timeZoneID ?? "" },
                                                            set: { store.changeClockZone(of: photo.id, to: $0.isEmpty ? nil : $0, undoManager: undoManager) })) {
                    Text(photo.metadata.timezoneOffset.map { String(localized: "사진에 기록된 시간대 (\(String(describing: $0)))") } ?? String(localized: "사진에 기록된 시간대")).tag("")
                    Section("이 여행의 시간대") { ForEach(zones.likely, id: \.self) { Text(zoneNames[$0] ?? $0).tag($0) } }
                    Section("다른 시간대") { ForEach(zones.others, id: \.self) { Text(zoneNames[$0] ?? $0).tag($0) } }
                }
                .labelsHidden()
                Text("고르면 바로 바뀌고 ⌘Z로 되돌립니다. 원본 파일은 그대로입니다.")
                    .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                RecordingTimeZoneSuggestionsView(photo: photo, store: store) { candidate in
                    store.changeClockZone(of: photo.id, to: candidate.parameters.timeZoneID, repeated: candidate.parameters.repeatedTime, undoManager: undoManager)
                }
                EditFollowUpRow(store: store, site: .inspector(photo.id))
            }
            .task(id: parameters?.timeZoneID) { loadZones() }
        } else if parameters != nil {
            Button("카메라에 기록된 시각으로 되돌리기") {
                store.setCaptureTimes([photo.id: nil], name: "시간 되돌리기", undoManager: undoManager)
            }
            .buttonStyle(.link).font(ArchiveFont.caption)
            .help("직접 바꾸거나 짐작한 시각 대신 카메라 시각을 씁니다. ⌘Z로 되돌립니다.")
        }
    }

    private func loadZones() {
        let trip = store.trips.first { $0.trip.id == store.selectedTripID }?.trip
        var likely = [trip?.timeZoneID, parameters?.timeZoneID].compactMap { $0 }
        if let workspace = store.tripWorkspace, workspace.revision.trip.photoIDs.contains(photo.id),
           let chronology = store.shownRecallChronology(for: workspace) {
            likely += chronology.days.compactMap(\.localTimeZoneID)
            likely += chronology.transitions.flatMap { [$0.fromTimeZoneID, $0.toTimeZoneID] }
        }
        likely.append(TimeZone.current.identifier)
        let time = readingTime
        zones = PhotoInfoText.zoneChoices(likely: likely, at: time)
        zoneNames = Dictionary(uniqueKeysWithValues: (zones.likely + zones.others).map { ($0, PhotoInfoText.zoneName($0, at: time)) })
    }
}

/// A photo someone else sent, which the app placed at the moment and place of the traveller's own
/// photos of the same scene: why, and the owner's choice to keep or reject it. Shown only while the
/// open trip holds an estimate for the photo.
private struct ReceivedPhotoEstimateSection: View {
    let store: ArchiveStore
    let photoID: UUID
    @State private var record: SharedPhotoEstimateRevision?
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        Group {
            if let record, record.estimate != nil || record.ownerDecision == .rejected {
                VStack(alignment: .leading, spacing: 6) {
                    Text("받은 사진").font(ArchiveFont.headline)
                    Text(record.explanation).font(ArchiveFont.callout).textSelection(.enabled)
                    if let estimate = record.estimate, record.ownerDecision == nil {
                        Text("추정 시각 · 신뢰도 \(Int((estimate.confidence * 100).rounded()))%")
                            .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                        HStack(spacing: 8) {
                            Button("추정 시간 쓰기") { store.decideReceivedPhoto(photoID, .confirm, undoManager: undoManager) }
                                .help("추정한 시각과 지도에 보이는 위치를 이 사진의 값으로 씁니다. 원본 사진은 바꾸지 않습니다.")
                            Button("추정 거두기") { store.decideReceivedPhoto(photoID, .reject, undoManager: undoManager) }
                                .help("이 사진을 추정 전의 시각으로 되돌리고 다시 추정하지 않습니다.")
                        }
                    } else if let decision = record.ownerDecision {
                        HStack(spacing: 8) {
                            Text(decision == .confirmed ? String(localized: "추정 시간을 씀") : String(localized: "추정을 거둠"))
                                .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                            Button("앱 추정으로 되돌리기") {
                                store.decideReceivedPhoto(photoID, .reopen, reopening: decision == .confirmed ? .confirm : .reject, undoManager: undoManager)
                            }.buttonStyle(.link).font(ArchiveFont.caption)
                        }
                    }
                }
            }
        }
        .task(id: refreshKey) { record = await store.receivedPhotoEstimate(photoID) }
    }

    /// Changes whenever a decision or a recovery run wrote a time or a place.
    private var refreshKey: String {
        let temporal = store.snapshot?.temporal
        return "\(photoID)-\(store.selectedTripID?.uuidString ?? "")-\(temporal?.clockRevisions.count ?? 0)-\(temporal?.locationRevisions.count ?? 0)"
    }
}

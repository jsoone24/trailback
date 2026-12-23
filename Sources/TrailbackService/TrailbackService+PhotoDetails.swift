import Foundation
import JourneyCore

// 사진 속 장소 (PhotoSubjectControl) and 촬영 시간대 후보 (RecordingTimeZoneSuggestionsView) of the Mac's photo inspector.

struct SubjectParams: Decodable, Sendable { let photoID: UUID; let subjectID: UUID }
struct RecordSubjectParams: Decodable, Sendable { let photoID: UUID; let name: String }
struct TimeZoneCandidatesParams: Decodable, Sendable {
    let photoID: UUID
    /// The trip the photo is looked at in: its days and window name the day a candidate would fall on.
    let tripID: UUID?
}

struct SubjectReviewRef: Encodable, Sendable { let reviewID: UUID; let model: String }
struct PhotoSubjectValue: Encodable, Sendable {
    let id: UUID
    let name: String
    /// "식당 · 구역 · © OpenStreetMap contributors" for a subject that is a map place.
    let placeLine: String?
    /// The saved review behind a subject an AI proposed and the owner confirmed: its words come from `photo.subjectReview`.
    let review: SubjectReviewRef?
}
struct PhotoSubjectsResult: Encodable, Sendable {
    let subjects: [PhotoSubjectValue]
    /// "사진 속 장소: A, B" as the inspector's line reads; nil when there is none.
    let line: String?
}
struct SubjectReviewResult: Encodable, Sendable { let detail: String }

struct TimeZoneClockParameters: Encodable, Sendable {
    /// Nil keeps the photo's own recorded UTC offset.
    let timeZoneID: String?
    /// "earlier" or "later": which of two repeated local times (a clock set back) is meant.
    let repeatedTime: String
}
struct TimeZoneCandidateValue: Encodable, Sendable {
    let id: String
    let parameters: TimeZoneClockParameters
    let usesEmbeddedOffset: Bool
    /// "카메라 시각 · 원본 UTC 오프셋 유지" or "카메라 시간대: Asia/Tokyo · Asia/Seoul".
    let title: String
    /// The corrected time where the photo was taken, one line per UTC offset there; empty when the place is unknown.
    let localReadings: [String]
    /// Said instead of the readings when the place is not known.
    let noReadingsLine: String?
    /// "기존 일정 기준 2일차 · …" or "기존 여행 기간 밖"; nil without a trip.
    let projectedDay: String?
    let utc: String
    let correctedTime: Date
    let referenceLine: String
    let nearbyReferencePhotoIDs: [UUID]
    let minimumReferenceSeconds: Double?
}
struct TimeZoneCandidatesResult: Encodable, Sendable {
    let candidates: [TimeZoneCandidateValue]
    /// Said when there is nothing to compare.
    let notice: String?
}

extension TrailbackService {
    // MARK: 사진 속 장소

    func photoSubjects(_ photoID: UUID) async throws -> PhotoSubjectsResult {
        let session = try openSession()
        return Self.subjectsResult(try await session.photoSubjects(for: photoID))
    }

    func recordPhotoSubject(_ input: RecordSubjectParams) async throws -> PhotoSubjectsResult {
        let session = try openSession()
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        guard let photo = snapshot.photos.first(where: { $0.id == input.photoID }) else { throw ServiceError.notFound("Photo \(input.photoID)") }
        // As the Mac's sheet saves it: the typed name only (no map place, no AI review).
        try await session.recordPhotoSubject(photo: photo, name: input.name.trimmingCharacters(in: .whitespacesAndNewlines))
        return Self.subjectsResult(try await session.photoSubjects(for: input.photoID))
    }

    func removePhotoSubject(_ input: SubjectParams) async throws -> PhotoSubjectsResult {
        let session = try openSession()
        guard let subject = try await session.photoSubjects(for: input.photoID).first(where: { $0.id == input.subjectID }) else {
            throw ServiceError.notFound("Subject \(input.subjectID)")
        }
        try await session.removePhotoSubject(subject)
        return Self.subjectsResult(try await session.photoSubjects(for: input.photoID))
    }

    /// 피사체로 기록한 근거: the saved review's words, never a new model run.
    func photoSubjectReview(_ input: SubjectParams) async throws -> SubjectReviewResult {
        let session = try openSession()
        guard let reference = try await session.photoSubjects(for: input.photoID).first(where: { $0.id == input.subjectID })?.aiReview else {
            throw ServiceError.notFound("Review of subject \(input.subjectID)")
        }
        do {
            let review = try await session.retainedAIPhotoPlaceReview(reference)
            return SubjectReviewResult(detail: String(localized: "검토한 설명: \(String(describing: review.text))\n검토 이유: \(String(describing: review.reason))"))
        } catch is CancellationError { throw CancellationError() }
        catch { return SubjectReviewResult(detail: String(localized: "저장한 검토 기록을 확인하지 못했습니다.")) }
    }

    private static func subjectsResult(_ subjects: [PhotoSubject]) -> PhotoSubjectsResult {
        let values = subjects.map { subject in
            PhotoSubjectValue(id: subject.id, name: subject.name,
                placeLine: subject.mapPlace.map { "\(PhotoMapPlaceText.type($0)) · \($0.attribution)" },
                review: subject.aiReview.map { SubjectReviewRef(reviewID: $0.reviewID, model: $0.model) })
        }
        let line = subjects.isEmpty ? nil
            : String(localized: "사진 속 장소: \(String(describing: subjects.map(\.name).joined(separator: ", ")))")
        return PhotoSubjectsResult(subjects: values, line: line)
    }

    // MARK: 촬영 시간대 후보

    /// The clock hypotheses for one photo as the inspector lists them: the photo's own UTC offset and every zone the trip
    /// or the photo's place suggests, each with its corrected time, the readings at the place and the closest
    /// independent photo. Nothing is changed by asking.
    func timeZoneCandidates(_ input: TimeZoneCandidatesParams) async throws -> TimeZoneCandidatesResult {
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        guard let photo = snapshot.photos.first(where: { $0.id == input.photoID }) else { throw ServiceError.notFound("Photo \(input.photoID)") }
        // The trip only when it holds the photo (the Mac's `context`).
        var open: OpenTrip?
        if let tripID = input.tripID {
            let trip = try await loadTrip(tripID, reloading: false)
            if trip.workspace.revision.trip.photoIDs.contains(photo.id) { open = trip }
        }
        let trip = open?.workspace.revision.trip
        let moment = open?.workspace.photos.first { $0.id == photo.id }
        let embedded = photo.metadata.latitude.flatMap { lat in photo.metadata.longitude.flatMap { try? GeoCoordinate(latitude: lat, longitude: $0) } }
        let coordinate = embedded ?? moment?.coordinate
        var zones = [trip?.timeZoneID ?? TimeZone.current.identifier]
        if let open {
            zones += open.days.compactMap(\.localTimeZoneID)
            zones += open.days.flatMap(\.transitions).flatMap { [$0.fromTimeZoneID, $0.toTimeZoneID] }
        }
        if let current = snapshot.temporal.clockParameters(for: photo.id)?.timeZoneID { zones.append(current) }
        let proposed = Array(Set(zones))
        let photos = snapshot.photos, revisions = snapshot.temporal.clockRevisions, index = timeZones
        let (options, geographic) = try await Task.detached(priority: .userInitiated) {
            let geographic = try coordinate.flatMap { coordinate in try index?.timeZoneIDs(at: coordinate) } ?? []
            let options = try RecordingTimeZoneSuggestions.candidates(photo: photo, photos: photos, clockRevisions: revisions,
                proposedZoneIDs: Array(Set(proposed + geographic)), coordinate: embedded, trip: trip)
            return (options, geographic)
        }.value
        let days = open?.days
        let values = options.map { candidate -> TimeZoneCandidateValue in
            let readings = ClockReadings.localReadings(at: candidate.correctedTime, zoneIDs: geographic)
            let title = candidate.usesEmbeddedOffset ? String(localized: "카메라 시각 · 원본 UTC 오프셋 유지")
                : String(localized: "카메라 시간대: \(String(describing: candidate.equivalentZoneIDs.joined(separator: " · ")))")
            let reference = candidate.minimumReferenceTimeDifference.map {
                String(localized: "원본 UTC 오프셋이 있는 500m 안의 다른 카메라 사진과 최소 \(String(describing: Int($0.rounded())))초 차이 · 같은 순간이라는 증명은 아닙니다.")
            } ?? String(localized: "근처의 독립적인 시각 기준 사진을 찾지 못했습니다.")
            return TimeZoneCandidateValue(id: candidate.id,
                parameters: TimeZoneClockParameters(timeZoneID: candidate.parameters.timeZoneID, repeatedTime: candidate.parameters.repeatedTime.rawValue),
                usesEmbeddedOffset: candidate.usesEmbeddedOffset, title: title, localReadings: readings,
                noReadingsLine: readings.isEmpty ? String(localized: "촬영 위치의 현지 시각 미확인") : nil,
                projectedDay: Self.projectedDay(candidate.correctedTime, trip: trip, days: days), utc: ClockReadings.utc(candidate.correctedTime),
                correctedTime: candidate.correctedTime, referenceLine: reference, nearbyReferencePhotoIDs: candidate.nearbyReferencePhotoIDs,
                minimumReferenceSeconds: candidate.minimumReferenceTimeDifference)
        }
        return TimeZoneCandidatesResult(candidates: values,
            notice: values.isEmpty ? String(localized: "촬영 시각이나 비교할 근거가 부족합니다. 원래 시계 설정이나 확인한 시각을 직접 입력하세요.") : nil)
    }

    /// Which day of the saved itinerary a corrected time would fall on (`RecordingTimeZoneSuggestionsView.projectedDay`).
    private static func projectedDay(_ time: Date, trip: TravelTrip?, days: [TripRecallDay]?) -> String? {
        guard let trip, let days else { return nil }
        guard time >= trip.start && time <= trip.end, let day = days.first(where: { $0.contains(time) }) else { return String(localized: "기존 여행 기간 밖") }
        return String(localized: "기존 일정 기준 \(String(describing: day.number))일차 · 보정하면 일차가 달라질 수 있습니다.")
    }
}

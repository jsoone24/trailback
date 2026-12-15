import SwiftUI
import JourneyCore

struct PhotoSubjectControl: View {
    let store: ArchiveStore
    let photo: PhotoRecord
    var place: PhotoMapPlaceReference? = nil
    var aiReviewID: UUID? = nil
    var suggestedName: String? = nil
    @State private var editing = false
    @State private var name = ""
    @State private var errorText = ""
    @State private var saving = false

    private var subjects: [PhotoSubject] { store.photoSubjects[photo.id] ?? [] }

    private var subjectName: String { place?.name ?? name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var existingPlace: PhotoSubject? {
        guard let place else { return nil }
        return subjects.first { $0.mapPlace?.id == place.id }
    }

    private var subjectButtonTitle: String {
        if place != nil { return existingPlace == nil ? String(localized: "사진 속 장소로 기록…") : String(localized: "사진 속 장소로 기록됨") }
        return suggestedName == nil ? String(localized: "사진 속 장소 편집…") : String(localized: "이름만 사진 속 장소로 기록…")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if place == nil, !subjects.isEmpty {
                Text(String(localized: "사진 속 장소: \(String(describing: subjects.map(\.name).joined(separator: ", ")))"))
                    .font(ArchiveFont.callout).textSelection(.enabled)
            }
            Button(subjectButtonTitle, systemImage: existingPlace == nil ? "photo.badge.plus" : "checkmark.circle") {
                name = suggestedName ?? ""; errorText = ""; editing = true
            }.font(ArchiveFont.caption)
        }
        .sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 14) {
                Text("사진 속 장소").font(ArchiveFont.title3)
                Text("사진에 보이는 건물이나 장소를 기록합니다. 촬영 위치와 이동 경로는 그대로 유지됩니다.").font(ArchiveFont.callout)
                if let place {
                    if let existingPlace { savedRow(existingPlace) }
                    else { Text(place.name).font(ArchiveFont.headline) }
                }
                else {
                    ForEach(subjects) { subject in
                        savedRow(subject)
                    }
                    TextField("사진에 보이는 장소 이름", text: $name).textFieldStyle(.roundedBorder)
                }
                if !errorText.isEmpty { Text(errorText).font(ArchiveFont.caption) }
                HStack {
                    Spacer(); Button("닫기") { editing = false }.keyboardShortcut(.cancelAction)
                    if existingPlace == nil {
                        Button("저장") { change(removing: nil) }.keyboardShortcut(.defaultAction)
                            .disabled(subjectName.isEmpty)
                    }
                }
            }.padding(24).frame(width: 380).font(ArchiveFont.body).disabled(saving)
                .interactiveDismissDisabled(saving)
        }
    }

    private func savedRow(_ subject: PhotoSubject) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(subject.name).font(ArchiveFont.headline); Spacer()
                Button("기록 해제") { change(removing: subject) }
            }
            if let place = subject.mapPlace {
                Text("\(PhotoMapPlaceText.type(place)) · \(place.attribution)")
                    .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
            }
            if let reference = subject.aiReview, let session = store.session {
                SubjectReviewDisclosure(reference: reference, session: session).id(reference.reviewID)
            }
        }
    }

    private func change(removing subject: PhotoSubject?) {
        guard !saving, let session = store.session else { return }
        saving = true; errorText = ""
        Task { @MainActor in
            defer { saving = false }
            do {
                if let subject { try await session.removePhotoSubject(subject) }
                else { try await session.recordPhotoSubject(photo: photo, name: subjectName, mapPlace: place, aiReviewID: aiReviewID) }
                let updated = try await session.photoSubjects(for: photo.id)
                guard store.session === session else { return }
                store.photoSubjects[photo.id] = updated.isEmpty ? nil : updated
                editing = false
            } catch { errorText = error.localizedDescription }
        }
    }
}

/// Read the verified human review, including after the camera location changes.
/// Never re-runs the model to explain an older decision.
private struct SubjectReviewDisclosure: View {
    let reference: AIPhotoPlaceReference
    let session: LibrarySession
    @State private var expanded = false
    @State private var detail = ""

    var body: some View {
        DisclosureGroup(String(localized: "피사체로 기록한 근거 · \(String(describing: reference.model))"), isExpanded: $expanded) {
            if expanded {
                Text(detail.isEmpty ? String(localized: "저장한 검토 기록을 확인하는 중…") : detail)
                    .textSelection(.enabled)
                    .task(id: reference.reviewID) {
                        do {
                            let review = try await session.retainedAIPhotoPlaceReview(reference)
                            try Task.checkCancellation()
                            detail = String(localized: "검토한 설명: \(String(describing: review.text))\n검토 이유: \(String(describing: review.reason))")
                        } catch is CancellationError {} catch { detail = String(localized: "저장한 검토 기록을 확인하지 못했습니다.") }
                    }
            }
        }.font(ArchiveFont.caption)
    }
}

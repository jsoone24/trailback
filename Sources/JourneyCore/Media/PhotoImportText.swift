import Foundation

/// The words around adding and reading photo folders, the same on every screen (the Mac app's status line,
/// progress bar and import summary).
public enum PhotoImportText {
    /// The task line while a new folder's photos come in, and while a folder is read again.
    public static var adding: String { String(localized: "사진을 가져오는 중…") }
    public static var rescanning: String { String(localized: "새 사진을 가져오는 중…") }
    public static var removing: String { String(localized: "사진 폴더를 보관함에서 빼는 중…") }
    /// After 멈추기.
    public static var cancelled: String { String(localized: "작업을 취소했습니다. 이미 저장된 기록은 유지됩니다.") }

    /// The progress line and how far it is (nil while the folder is still being walked, with no total yet).
    public static func progress(_ update: PhotoImportProgress) -> (activity: String, fraction: Double?) {
        switch update {
        case .discovering(let files, let photos):
            return (String(localized: "폴더 확인 중 · 파일 \(String(describing: files))개 · 사진 후보 \(String(describing: photos))개"), nil)
        case .reading(let completed, let total):
            return (String(localized: "사진 읽는 중 · \(String(describing: total))개 중 \(String(describing: completed))개"),
                    total > 0 ? Double(completed) / Double(total) : 1)
        }
    }

    /// "추가 12 · 유지 300 · 보류 0 · 변경 1 · 실패 0 · 미지원 2".
    public static func summary(_ report: ImportReport) -> String {
        String(localized: "추가 \(String(describing: report.imported)) · 유지 \(String(describing: report.unchanged)) · 보류 \(String(describing: report.deferred)) · 변경 \(String(describing: report.changed)) · 실패 \(String(describing: report.failed)) · 미지원 \(String(describing: report.unsupported))")
    }

    /// The status line after a folder is taken out of the library.
    public static func removed(folder: String, photos: Int) -> String {
        String(localized: "‘\(String(describing: folder))’ 폴더를 보관함에서 뺐습니다 · 사진 \(String(describing: TripStatistics.grouped(photos)))장. ")
            + String(localized: "원본 파일은 그대로이고, 빼기 전 보관함 사본은 14일 동안 보관합니다")
    }

    /// A photo this import added that no trip holds yet: the new trip offered after an import is proposed around it.
    public static func unassignedPhoto(_ report: ImportReport, trips: [TripRevision]) -> UUID? {
        let taken = Set(trips.flatMap(\.trip.photoIDs))
        return report.addedPhotoIDs.first { !taken.contains($0) }
    }
}

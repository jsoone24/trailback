import Foundation

public enum RecallDrawingCoordinateInput {
    public static func parse(_ text: String) throws -> [GeoCoordinate] {
        guard text.utf8.count <= 65_536 else {
            throw LibraryError.temporal(String(localized: "좌표 입력은 64KiB 이하여야 합니다."))
        }
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard (2...512).contains(lines.count) else {
            throw LibraryError.temporal(String(localized: "좌표를 2~512줄 입력하세요."))
        }
        let points: [GeoCoordinate] = try lines.enumerated().map { index, line in
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count == 2,
                  let latitude = Double(fields[0].trimmingCharacters(in: .whitespaces)),
                  let longitude = Double(fields[1].trimmingCharacters(in: .whitespaces)),
                  let point = try? GeoCoordinate(latitude: latitude, longitude: longitude) else {
                throw LibraryError.temporal(String(localized: "\(String(describing: index + 1))번째 좌표를 확인하세요. 위도, 경도 순서로 입력하세요."))
            }
            return point
        }
        guard points.dropFirst().contains(where: { $0 != points[0] }) else {
            throw LibraryError.temporal(String(localized: "서로 다른 두 지점 이상을 입력하세요."))
        }
        return points
    }

    public static func format(_ points: [GeoCoordinate]) -> String {
        points.map { "\($0.latitude), \($0.longitude)" }.joined(separator: "\n")
    }
}

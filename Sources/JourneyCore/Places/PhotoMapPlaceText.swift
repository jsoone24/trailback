import Foundation

public enum PhotoMapPlaceText {
    public static func distance(_ match: NearbyPhotoPlaceSearch.Match) -> String {
        let meters = Int(match.distanceMeters.rounded())
        guard match.place.isArea else { return "\(meters)m" }
        return match.distanceMeters == 0 ? String(localized: "지도 구역 안 또는 경계") : String(localized: "가까운 경계까지 약 \(String(describing: meters))m")
    }

    public static func type(_ place: PhotoMapPlaceReference) -> String {
        let kind: String
        switch place.category {
        case "place=square": kind = String(localized: "광장")
        case "railway=station", "railway=halt": kind = String(localized: "역")
        case "railway=tram_stop": kind = String(localized: "트램 정류장")
        case "tourism=attraction": kind = String(localized: "명소")
        case "tourism=museum": kind = String(localized: "박물관")
        case "tourism=hotel": kind = String(localized: "호텔")
        case "leisure=park": kind = String(localized: "공원")
        case "amenity=restaurant", "amenity=fast_food": kind = String(localized: "식당")
        case "amenity=cafe": kind = String(localized: "카페")
        case "aeroway=aerodrome": kind = String(localized: "공항")
        case "aeroway=terminal": kind = String(localized: "공항 터미널")
        default: kind = place.category
        }
        return place.isArea ? String(localized: "\(String(describing: kind)) · 구역") : kind
    }
}

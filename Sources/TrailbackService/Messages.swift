import Foundation
import JourneyCore

// Params and results of each method. Times are UTC ISO 8601; `localTime` and `timeZoneID` are for display,
// so the screen never works out a time zone itself.

struct HelloParams: Decodable {
    let protocolVersion: Int?
    let locale: String?
    enum CodingKeys: String, CodingKey { case protocolVersion = "protocol", locale }
}
struct HelloResult: Encodable {
    let protocolVersion: Int
    let core: String
    let methods: [String]
    let timeZonesLoaded: Bool
    let airportsLoaded: Bool
    /// Only written when false: the system's time zone files (`/usr/share/zoneinfo`) are missing (a Linux without the tzdata package).
    /// Foundation then cannot read any named zone, so every method but hello answers `timeZoneDataMissing`.
    var systemTimeZoneData: Bool? = nil
    enum CodingKeys: String, CodingKey { case protocolVersion = "protocol", core, methods, timeZonesLoaded, airportsLoaded, systemTimeZoneData }
}

struct OpenLibraryParams: Decodable { let path: String; let deferCheck: Bool? }
/// `current`: the trip as it is held open, or as the read under way gives it, without reading it again (trip.open).
struct TripParams: Decodable { let tripID: UUID; let deferLines: Bool?; let current: Bool? }
/// hop.setMode: `mode` a TravelMode raw value ("Walking", "Road vehicle", "Rail / transit", "Flight", "Ferry",
/// "Cycling", "Unknown" with `name` for 기타) or nil for the automatic choice / 모름으로 두기.
struct HopModeParams: Decodable { let tripID: UUID; let movementID: UUID; let mode: String?; let name: String?; let reverting: Bool? }
struct HopModeEntry: Encodable, Sendable { let mode: String?; let name: String?; let savedAt: Date }
/// The status line, the move the choice now stands on (a new analysis gives it a new id), and the hop's
/// choices oldest first (the last is in force; ⌘Z saves the one before it again).
struct HopModeResult: Encodable, Sendable { let status: String; let movementID: UUID; let history: [HopModeEntry] }
struct LocalAISwitches: Decodable { let sceneReading: Bool? }
struct LocalAISettings: Encodable, Sendable { let sceneReading: Bool; let model: String?; let problem: String? }
/// `day` (a day's id) or `photoIDs`: 이 날 / 이 사진의 이동만 다시 찾기 (the Mac's `analyzeSelectedTrip(day:photoIDs:)`); neither: the whole trip.
struct AnalyzeParams: Decodable { let tripID: UUID; let sendsToPublicServer: Bool?; var day: String? = nil; var photoIDs: [UUID]? = nil }
struct MapParams: Decodable { let tripID: UUID; let day: String?; let photos: Bool? }
struct DayParams: Decodable { let tripID: UUID; let day: String }
struct PreviewParams: Decodable { let photoID: UUID; let maxPixelSize: Int? }
/// photo.thumbs: small JPEGs (long side `size`, default 320) of the photos' stored previews, made once and kept outside the
/// library for lists that show many photos at once. The library's own 640 px thumbnails are not changed.
struct ThumbsParams: Decodable { let photoIDs: [UUID]; let size: Int? }
/// A photo with no thumbnail of the library's own is made from its original; `reason` says why one could not be made:
/// "noOriginal" (the original is not linked, missing, changed, too large or its drive did not answer) or "unreadable".
struct ThumbsResult: Encodable {
    struct Item: Encodable { let photoID: UUID; let path: String?; var reason: String? = nil }
    let thumbs: [Item]
}
/// What `photos.days` lists: 모든 사진 by default; one folder (`sourceID`); one month ("2026-06") or day
/// ("2026-06-14"); only some photos (`photoIDs`, as 이번에 추가한 사진); and the search text.
struct PhotoDaysParams: Decodable {
    var sourceID: UUID? = nil
    var month: String? = nil
    var day: String? = nil
    var photoIDs: [UUID]? = nil
    var search: String? = nil
    /// Photos the last 뜻 검색 matched (photos.semanticSearch result), so they are listed too and a tile can say 뜻이 비슷한 설명.
    var semanticMatches: [SemanticMatchParam]? = nil
    /// RAW+JPEG shown once (the Mac app's setting, on by default).
    var groupsRAWCompanions: Bool? = nil
}

struct CreateLibraryParams: Decodable { let path: String; let title: String? }
struct TripDraftParams: Decodable { var tripID: UUID? = nil; var aroundPhotoID: UUID? = nil }
/// The editor's dates as civil dates ("2025-11-02") in the zones the draft gave, and the selection the screen keeps.
struct PeriodPhotosParams: Decodable {
    var tripID: UUID? = nil
    /// A new trip's photos as drafted (ignored when `tripID` names a saved trip).
    var saved: [UUID]? = nil
    var zone: String? = nil
    var start: String? = nil
    var end: String? = nil
    var startZone: String? = nil
    var endZone: String? = nil
    var included: [UUID]? = nil
    var excluded: [UUID]? = nil
    var followsPeriod: Bool? = nil
    /// The dates were just set or changed: the selection follows them again.
    var datesChanged: Bool? = nil
    /// For a new trip, trip.draft's `start` and `end`, as trip.save takes them.
    var draftStart: Date? = nil
    var draftEnd: Date? = nil
    /// One tap in the grid, 선택 해제, or 선택 되돌리기, applied after the dates.
    var toggle: UUID? = nil
    var clear: Bool? = nil
    var revert: Bool? = nil
}
struct SaveTripParams: Decodable {
    let tripID: UUID?
    let title: String
    let start: String
    let end: String
    let zone: String?
    let startZone: String?
    let endZone: String?
    let photoIDs: [UUID]
    let sourceIDs: [UUID]
    let unusedModes: [String]?
    /// For a new trip, trip.draft's own `start` and `end`: a first or last date left as proposed keeps the
    /// proposal's exact time, as the Mac editor saves it; any other date takes its whole day.
    let draftStart: Date?
    let draftEnd: Date?
}
struct ModeChoice: Encodable { let mode: String; let title: String }
struct EvidenceChoice: Encodable { let id: UUID; let title: String; let pointCount: Int }
struct TripDraftResult: Encodable {
    let existingTripID: UUID?
    /// 새 여행 or 여행 편집, and the save button's 만들기 or 저장.
    let heading: String
    let saveTitle: String
    let title: String
    let start: Date
    let end: Date
    /// The trip's own zone; the dates are read in startZone and endZone (`localDays`: the days' own zones).
    let zone: String
    let startZone: String
    let endZone: String
    let localDays: Bool
    let startDate: String
    let endDate: String
    let periodKnown: Bool
    let periodNote: String?
    let photoIDs: [UUID]
    let sourceIDs: [UUID]
    /// Nil when not loaded (an existing trip that is not open): hide the row and send none back.
    let unusedModes: [String]?
    let modeChoices: [ModeChoice]
    let evidenceSources: [EvidenceChoice]
}
struct PeriodPhotosResult: Encodable {
    /// "기간 안 1,200장 · 새로 들어올 사진 12장 · 빠질 사진 3장"; nil with no dates.
    let summary: String?
    let chosenCount: Int
    /// 선택 되돌리기 shows only when true.
    let isChanged: Bool
    let chosen: [UUID]
    let included: [UUID]
    let excluded: [UUID]
    let followsPeriod: Bool
    let photos: [BrowsedPhoto]
}
struct DeletedTripResult: Encodable {
    let deleted: Bool; let status: String
    /// sources.remove: the open trip lost photos and its route is to be worked out again: call trip.analyze, as the Mac does.
    var analyzesTrip: UUID? = nil
}

/// The question before a removal (`LibraryRemovalText`): title, message and the button that goes ahead.
struct RemovalQuestion: Encodable { let title: String; let message: String; let action: String }
struct PhotoParams: Decodable { let photoID: UUID }
struct InfoNotice: Encodable { let title: String; let detail: String? }
/// One 자세한 정보 row; an empty label continues the row above (the time basis under the camera time).
struct InfoRow: Encodable { let label: String; let value: String; let detail: String? }
struct InfoRelatedPhoto: Encodable { let photoID: UUID; let relativePath: String }
struct InfoRelated: Encodable { let title: String; let detail: String; let photos: [InfoRelatedPhoto]; let more: String? }
/// An earlier time (clock) or place (location) fix; `restore` is the button's title, nil when it cannot be restored.
struct InfoHistory: Encodable { let kind: String; let text: String; let detail: String?; let when: String; let revisionID: UUID; let restore: String? }
struct PhotoInfoResult: Encodable {
    let photoID: UUID
    let filename: String
    let thumbPath: String?
    let captureLine: String
    let place: String?
    let placeBasis: String?
    let cameraLine: String
    let latitude: Double?
    let longitude: Double?
    let notices: [InfoNotice]
    let canPlaceOnMap: Bool
    let tripID: UUID?
    let originalMissing: Bool
    let path: String
    let details: [InfoRow]
    let related: [InfoRelated]
    let previewIssue: String?
    let history: [InfoHistory]
    /// A photo someone else sent that the app placed (받은 사진): why, and the owner's word on it. Nil for any other photo.
    let received: ReceivedEstimateInfo?
}
struct ReceivedEstimateInfo: Encodable, Sendable {
    let explanation: String
    /// confirmed (추정 시간을 씀), rejected (추정을 거둠) or nil while the app's estimate stands: then 추정 시간 쓰기 / 추정 거두기 are offered.
    let decision: String?
    /// The estimate's confidence in percent, while no decision was made.
    let confidence: Int?
}
/// photo.decideEstimate: confirm (추정 시간 쓰기), reject (추정 거두기) or reopen (앱 추정으로 되돌리기; `reopening` is the decision it takes
/// back, so that its undo can make it again).
struct EstimateDecisionParams: Decodable, Sendable { let tripID: UUID; let photoID: UUID; let decision: String; let reopening: String? }
/// photo.choosePlacement: 기록된 위치 쓰기 (`recorded`), 추정 위치 쓰기 (`confirmed`) or 앱 추정으로 되돌리기 (`estimate`, or no `choice`).
/// `previous` is only for undo: the decision this one takes back, as the Mac's ⌘Z remembers it.
struct PlacementChoiceParams: Decodable, Sendable { let tripID: UUID; let photoID: UUID; let choice: String?; let previous: String? }
struct AddSourceParams: Decodable { let path: String }
struct SourceParams: Decodable { let sourceID: UUID }
/// `tripID`: the open trip the edit was made in; with it the Mac's questions follow (its place, the same camera's photos).
/// `estimated` true saves the time as the app's reading of when the photo was taken (`ClockParameters.estimatedCaptureTime`, the
/// off-route photo's 이 시각으로 맞추기) instead of the owner's reported time, and asks no follow-up questions.
struct PhotoTimeParams: Decodable { let photoID: UUID; let time: Date; let zone: String; let tripID: UUID?; var estimated: Bool? = nil }
/// 카메라 시계의 시간대: `timeZoneID` nil reads the clock in the offset the photo recorded; `repeatedTime` ("earlier"/"later") picks which of a repeated wall time.
struct PhotoClockZoneParams: Decodable { let photoID: UUID; let timeZoneID: String?; let repeatedTime: String?; let tripID: UUID? }
struct PhotoClockZonesParams: Decodable { let photoID: UUID; let tripID: UUID? }
struct ClockZoneChoice: Encodable, Sendable { let id: String; let name: String }
/// `available` false: the photo has no camera time to read in a zone (a typed or estimated time), so the choice is not offered.
struct PhotoClockZones: Encodable, Sendable {
    let available: Bool
    let current: String?
    let embeddedLabel: String
    let likely: [ClockZoneChoice]
    let others: [ClockZoneChoice]
}
struct PhotoShiftParams: Decodable { let photoIDs: [UUID]; let seconds: Double; let tripID: UUID? }
/// One photo's new place: a point (with an optional name) or, without coordinates, back to its own GPS or the app's estimate.
struct PhotoPlaceParams: Decodable { let photoID: UUID; let latitude: Double?; let longitude: Double?; let placeName: String?; let reason: String?; let estimated: Bool? }
struct PhotoPlacesParams: Decodable { let places: [PhotoPlaceParams]; let name: String? }
struct RevisionParams: Decodable { let revisionID: UUID }
struct UndoParams: Decodable { let token: UUID }
/// An edit's status line (nil when the Mac shows none) and the token ⌘Z passes to `edit.undo`. The route
/// work the edit needs starts by itself shortly after, as a job (`job.progress` / `job.done`).
struct EditResult: Encodable, Sendable {
    let status: String?
    let undoToken: UUID?
    /// The questions that follow the edit (이어서 묻기), answered by edit.answer.
    var followUps: [FollowUpInfo]? = nil
    /// Said beside the photo after a time change that moved it to another day: "3일차로 옮겨졌습니다".
    var notice: String? = nil
    init(status: String?, undoToken: UUID?) { self.status = status; self.undoToken = undoToken }
}
/// route.draft: between two photos, over a move (`movementID`), or a saved route opened again (`routeID`).
struct RouteDraftParams: Decodable { let tripID: UUID; let startPhotoID: UUID?; let endPhotoID: UUID?; let movementID: UUID?; let routeID: UUID? }
/// The drawing's day and zone, its two end photos (time, where the map shows them), and for a saved route its
/// points and legs, as route.save takes them back.
struct RouteDraft: Encodable, Sendable {
    struct End: Encodable, Sendable { let photoID: UUID; let time: Date; let coordinates: [Double] }
    let dayKey: String; let zoneID: String; let start: End; let end: End
    let waypoints: [[Double]]?; let legs: [RecallOwnerRoute.Leg]?; let editingRouteID: UUID?
}
struct RouteLegParams: Decodable { let tripID: UUID?; let from: [Double]; let to: [Double]; let mode: String }
/// One routed leg: `leg` is passed back to route.save as it came; `coordinates` is its line ([lat, lon] each).
struct RouteLegResult: Encodable, Sendable { let leg: RecallOwnerRoute.Leg; let coordinates: [[Double]] }
struct RouteSaveParams: Decodable {
    let tripID: UUID; let startPhotoID: UUID; let endPhotoID: UUID; let waypoints: [[Double]]; let legs: [RecallOwnerRoute.Leg]
    let routeID: UUID?; let dayKey: String?
}
struct RouteIDParams: Decodable { let routeID: UUID }
/// hop.revert: the hop row's move, its request when the row has one, and its span when it is not the move's own (a ride's line).
struct HopRevertParams: Decodable { let tripID: UUID; let movementID: UUID; let requestID: String?; let start: Date?; let end: Date? }
struct TripPhotosParams: Decodable { let tripID: UUID; let photoIDs: [UUID] }
/// gap.photos: the gap of `day` between two photos of it (either may be missing: the day's edge).
struct GapPhotosParams: Decodable { let tripID: UUID; let day: String; let beforePhotoID: UUID?; let afterPhotoID: UUID? }
/// trip.addPhotos: with `day` (and the photos either side) the photos are put into that gap, as the itinerary's 사진 strip does.
struct TripAddPhotosParams: Decodable { let tripID: UUID; let photoIDs: [UUID]; let day: String?; let beforePhotoID: UUID?; let afterPhotoID: UUID? }
struct GapPhoto: Encodable, Sendable {
    let photoID: UUID; let filename: String?; let time: Date; let localTime: String; let thumbPath: String?
    /// Taken out of the trip by the owner (else a library photo).
    let removedFromTrip: Bool
    /// Its own time lies inside the gap; otherwise it takes an estimated time there.
    let standsInGap: Bool
}
struct GapPhotosResult: Encodable, Sendable { let photos: [GapPhoto] }
/// landmark.answer: `decision` is confirmed (맞아요), rejected (여기가 아니에요) or chose (대신 …, with the visit's `alternativeKey`).
struct LandmarkAnswerParams: Decodable { let tripID: UUID; let visitID: UUID; let decision: String; let alternativeKey: Int64? }
/// A landmark the photos of a group were taken at. An itinerary entry whose `group` is "context" and a map place visit carry its id.
struct LandmarkVisitInfo: Encodable, Sendable {
    let id: UUID
    let title: String
    let shownTitle: String
    let photoIDs: [UUID]
    let start: Date
    let end: Date
    let latitude: Double
    let longitude: Double
    /// The owner said 맞아요 (or chose it); otherwise the visit is a guess.
    let confirmed: Bool
    /// A guess the local model's reading speaks against: shown more quietly.
    let quiet: Bool
    let seenInPhotos: Bool
    let alternatives: [LandmarkAlternativeInfo]
}
struct LandmarkAlternativeInfo: Encodable, Sendable { let key: Int64; let name: String; let shownName: String }
struct LandmarkVisitsResult: Encodable, Sendable { let tripID: UUID; let visits: [LandmarkVisitInfo] }
/// trip.setTray: photos into the trip's 임시 보관함 (`held` true) or back out of it.
struct TraySetParams: Decodable { let tripID: UUID; let photoIDs: [UUID]; let held: Bool }
struct RelinkParams: Decodable { let sourceID: UUID; let path: String }
struct RelinkResult: Encodable, Sendable { let status: String; let matched: Int }
struct JobParams: Decodable { let jobID: UUID }
/// A job that started; or, for `trip.analyze`, no job and `asksBeforeSending`: the run would send the trip's area
/// boxes to the public map server, so the owner is asked first (as on the Mac) and the call is made again with
/// `sendsToPublicServer` true or false. The run goes on either way.
struct JobStarted: Encodable, Sendable {
    let jobID: UUID?
    var asksBeforeSending: Bool? = nil
}
/// job.progress: the task line ("사진 읽는 중 · 120개 중 30개") and how far (nil: not known yet).
struct JobProgress: Encodable, Sendable {
    let jobID: UUID
    let activity: String
    let help: String?
    let fraction: Double?
    let canCancel: Bool
}
/// A failed job: the message, what to do, and the alert's title where the Mac names the work ("백업하지 못했습니다").
struct JobFailure: Encodable, Sendable {
    let message: String; let suggestion: String?; var title: String? = nil
    /// The error as the Mac's alert keeps it under 자세히: the library's reason, the path, or the system error with its code.
    var technical: String? = nil
    /// The one action that can recover (`OwnerErrorText.recovery`): "openAnotherLibrary" or "refreshFolders"; absent when none.
    var recovery: String? = nil
    init(message: String, suggestion: String?, title: String? = nil, technical: String? = nil, recovery: String? = nil) {
        self.message = message; self.suggestion = suggestion; self.title = title; self.technical = technical; self.recovery = recovery
    }
    /// Everything `OwnerErrorText` knows about an error.
    init(_ error: any Error, message: String? = nil, title: String? = nil) {
        let text = OwnerErrorText(error)
        self.init(message: message ?? text.message, suggestion: text.suggestion.isEmpty ? nil : text.suggestion, title: title,
                  technical: text.technical, recovery: OwnerErrorWords.recovery(text.recovery))
    }
}
enum OwnerErrorWords {
    static func recovery(_ recovery: OwnerErrorText.Recovery) -> String? {
        switch recovery { case .none: nil; case .openAnotherLibrary: "openAnotherLibrary"; case .refreshFolders: "refreshFolders" }
    }
}
/// What an import brought, as the Mac app's import window shows it.
struct ImportSummary: Encodable, Sendable {
    let imported: Int
    let unchanged: Int
    let deferred: Int
    let changed: Int
    let failed: Int
    let unsupported: Int
    let withCaptureTime: Int
    let withCoordinates: Int
    let withPreview: Int
    let issues: [String]
    /// Up to five of the photos added (ids; read them with photos.days photoIDs).
    let examples: [UUID]
    let addedPhotoIDs: [UUID]
    /// A photo added that no trip holds yet; a new trip is proposed around it (trip.draft aroundPhotoID).
    let unassignedPhotoID: UUID?
    /// The Mac app opens the trip editor at once (the library's first photos, no trip yet, no issues).
    let opensNewTrip: Bool
}
/// job.done: outcome done, cancelled or failed, the status line, and the report for an import.
struct JobDone: Encodable, Sendable {
    let jobID: UUID
    let outcome: String
    var status: String?
    let failure: JobFailure?
    var report: ImportSummary?
    /// book.render's result.
    var book: BookRendered? = nil
    /// After 경로 다시 찾기 that left moves without a map, once per trip: call `maps.estimate` with `quietly`.
    var offersMapData: Bool? = nil
    /// After a `maps.fetch` with `thenAsk`: what is still missing, put to the owner as 지도 받기's question.
    var question: MapQuestion? = nil
    /// evidence.import: the location record taken in, and the trip whose route is to be worked out again (call trip.analyze).
    var evidenceID: UUID? = nil
    var analyzesTrip: UUID? = nil
    /// trip.import: the trip received, to open.
    var tripID: UUID? = nil
    /// photos.semanticSearch: the photos the model matched to the words.
    var semantic: SemanticResult? = nil
    /// photos.semanticSearch stopped for lack of free memory (the words say why): search again with `acknowledgePressure` to go on.
    var semanticBlocked: String? = nil
    /// ai.readPhoto, ai.correlate, ai.run: the request, and the words when it stayed queued for lack of free memory (ai.run again with `acknowledgePressure`).
    var aiJob: UUID? = nil
    var aiBlocked: String? = nil
}

struct PathParams: Decodable { let path: String }
struct FilePanelParams: Decodable { let kind: String; let tripID: UUID? }
/// The Mac panel's title, message, suggested file name (save panels) and the file extensions it takes.
struct FilePanel: Encodable, Sendable {
    let title: String
    let message: String
    let suggestedName: String?
    let extensions: [String]
    let saves: Bool
}
struct EvidenceImportParams: Decodable { let path: String; let tripID: UUID? }
struct TripExportParams: Decodable { let tripID: UUID; let path: String }

struct MapsEstimateParams: Decodable {
    let tripID: UUID
    /// The offer after a route run (`offersMapData`): nothing is said when there is nothing to fetch.
    var quietly: Bool?
    /// false while the trip screen is not showing: the question then waits (the Mac asks only on that screen).
    var asks: Bool?
}
struct MapsFetchParams: Decodable {
    let tripID: UUID
    /// The question's 받기: the public server may be asked (when Settings allow it).
    let publicServer: Bool
    var thenAsk: Bool?
    var quietly: Bool?
}
/// What `maps.estimate` found: a status line, a take already started (`jobID`), or the question to ask.
struct MapsEstimate: Encodable, Sendable {
    var status: String? = nil
    var jobID: UUID? = nil
    var question: MapQuestion? = nil
}
/// 지도 받기's confirmation, worded as on the Mac (`TripRecallWorkspaceView.mapDataTitle`/`mapDataMessage`):
/// buttons 받기 (`maps.fetch` with publicServer true) and 취소.
struct MapQuestion: Encodable, Sendable {
    let title: String
    let message: String
    let streets: Int, main: Int, ferries: Int, networkAreas: Int
    let megabytes: Int, minutes: Int
    init(_ estimate: OpenStreetMapFetchEstimate) {
        streets = estimate.streets; main = estimate.main; ferries = estimate.ferries; networkAreas = estimate.networkAreas
        megabytes = estimate.megabytes; minutes = estimate.minutes
        title = estimate.questionTitle
        message = estimate.questionMessage
    }
}

struct LibrarySource: Encodable {
    let id: UUID
    let name: String
    let path: String
    let isAvailable: Bool
    let photoCount: Int
}

struct LibrarySummaryResult: Encodable {
    let title: String
    /// 모든 사진's count line ("사진 1,234장") and the words behind it.
    let line: String
    let help: String
    let photoCount: Int
    let changedPhotoCount: Int
    let unavailablePhotoCount: Int
    let sources: [LibrarySource]
}

struct SemanticMatchParam: Decodable { let photoID: UUID; let reviewID: UUID }

/// A photo the search found only in its reviewed description (the Mac's `contentOnlySearchMatch`).
struct ContentMatch: Encodable { let excerpt: String; let semanticOnly: Bool }

struct BrowsedPhoto: Encodable {
    let photoID: UUID
    let filename: String
    let relativePath: String
    /// "2026-06-14T09:12:03" as shown, in the photo's own local time.
    let localTimestamp: String?
    /// recorded, clockCorrected, humanReported, inferred or unknown.
    let timeBasis: String
    /// 시각 직접 지정 or 추정 시각, under the tile.
    let timeNote: String?
    let thumbPath: String?
    let missing: Bool
    let changed: Bool
    /// RAW+JPEG: the other files shown as this one.
    let companionCount: Int
    let duplicateCount: Int
    let duplicateNote: String?
    /// The trip that holds the photo, for 이 여행에서 보기.
    let tripID: UUID?
    /// Present only when the search matched the reviewed description and not the file name or camera.
    var contentMatch: ContentMatch? = nil
}

struct BrowsedDay: Encodable { let id: String; let title: String; let photoCount: Int; let photos: [BrowsedPhoto] }

struct PhotoDaysResult: Encodable { let line: String; let help: String; let days: [BrowsedDay] }

struct TripSummary: Encodable {
    let id: UUID
    let title: String
    let start: Date
    let end: Date
    let timeZoneID: String
    let photoCount: Int
    /// "3.2–3.11 · 10일 · 1,200장", as the Mac app's list of trips writes it (`TripHeaderText.listLine`).
    let line: String
}

/// A colour per map background as `#rrggbb`: the standard map light and dark, and the satellite map.
struct DayColors: Encodable {
    let light: String
    let dark: String
    let satellite: String

    /// Day `number`'s colours (`DayPalette.rgb`).
    init(day number: Int) {
        light = Self.hex(DayPalette.rgb(number, background: .light))
        dark = Self.hex(DayPalette.rgb(number, background: .dark))
        satellite = Self.hex(DayPalette.rgb(number, background: .satellite))
    }

    init(light: String, dark: String, satellite: String) {
        self.light = light; self.dark = dark; self.satellite = satellite
    }

    /// A line that spans several days: the Mac app's neutral gray (`RecallMapStyle.severalDays`), white
    /// 0.40 on the light map, 0.70 on the dark one and 0.82 on the satellite photo.
    static let severalDays = DayColors(light: "#666666", dark: "#b3b3b3", satellite: "#d1d1d1")

    static func hex(_ c: (red: Double, green: Double, blue: Double)) -> String {
        func byte(_ v: Double) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(c.red), byte(c.green), byte(c.blue))
    }
}

struct LibraryResult: Encodable {
    let libraryID: UUID
    let title: String
    let path: String
    let formatVersion: Int
    let photoCount: Int
    let unreadableRecordCount: Int
    let trips: [TripSummary]
}

struct DaySummary: Encodable {
    let id: String
    let number: Int
    let date: String
    let timeZoneID: String
    let start: Date
    let end: Date
    let photoCount: Int
    /// The day's colour on each map background (`DayPalette`), as the Mac app draws its lines.
    let color: DayColors
    /// The owner wrote something for the day: the dot on the Mac app's day strip.
    let journal: Bool
    /// The day bar's words (`RecallDayHeader`): "3일차", its date, the town most of it was spent in, and
    /// "09:00–21:00 · 사진 120장 · 30 km 이상" while it shows photos.
    let title: String
    let dateText: String
    let town: String?
    let summary: String?
}

struct TripResult: Encodable {
    let tripID: UUID
    let title: String
    let timeZoneID: String
    let hasAnalysis: Bool
    let analysisIsStale: Bool
    /// [west, south, east, north] of every line and located photo, or nil when nothing is located.
    let bounds: [Double]?
    let days: [DaySummary]
    /// The colour of a line with no day of its own (`day` left out on a map line).
    let severalDaysColor: DayColors
    /// The open trip's heading, "2030년 1월 5일 ~ 1월 9일 · 5일 · 사진 300장 · 이동 400 km 이상" (`TripHeaderText.subtitle`).
    let subtitle: String
    /// Its row in the list of trips while it is open, its first and last day's zones read (`TripHeaderText.listLine`).
    let line: String
    /// "일기 3/7일": days written of the days with something to write about (`TripStatistics.writing`).
    let writtenDays: Int
    let writableDays: Int
    let warnings: [String]
    /// The 임시 보관함: photos held off the maps and the route, in time order (trip.setTray puts photos in and out).
    let tray: [UUID]
}

struct DayPhoto: Encodable {
    let photoID: UUID
    /// The owner put it in this day though its time is another (`ArchiveStore.isPlacedInOtherDay`): 원래 날로 되돌리기 is offered.
    var placedElsewhere: Bool = false
    let filename: String?
    let time: Date?
    let localTime: String?
    let latitude: Double?
    let longitude: Double?
    /// embedded (camera GPS), reviewedEstimate, humanAnchor (placed by the owner) or unknown.
    let locationBasis: String
    /// How the shown position came about: recorded (the camera's or the owner's own), estimated (placed by
    /// the app between the photos around it), flight (on a flight's line), unreachable (from somewhere the
    /// traveller could not have been; drawn nowhere) or none.
    let placement: String
    /// The 640px preview inside the library, when it exists. Read it as a file; it is never sent as bytes.
    let thumbPath: String?
    /// In the trip's 임시 보관함: drawn nowhere, a faint placeholder in the itinerary.
    let held: Bool
    /// Hidden from the itinerary and the map by the owner (photo.hide); still in the trip.
    let hidden: Bool
    /// The device marked the position as a rough guess (error over 1 km) and nothing else places the photo: the route
    /// leaves it out, the itinerary keeps it in a 동선에 넣지 못한 사진 block (`ArchiveStore.unplacedRoutePhotos`).
    var roughPosition: Bool = false
    /// For a photo the route leaves out (unreachable or rough position): where the traveller was by the trip's other photos
    /// and when the traveller was near the place the photo records (`ArchiveStore.offRouteSuggestion`). Absent for other photos.
    var offRoute: OffRouteHint? = nil
}

/// The two lines under an off-route photo. `place` reads "이 시각에는 <areaName 주변 | 앞뒤 사진을 찍은 곳>에 있었습니다" with
/// "그 자리에서 옮기기" (place the photo there); `visit` reads "사진에 기록된 곳 근처에는 <when> 무렵에 있었습니다" with
/// "이 시각으로 맞추기" (photo.setTime with estimated time `visit.time`). With neither the row says no other photo can tell.
struct OffRouteHint: Encodable {
    struct Place: Encodable { let latitude: Double; let longitude: Double; let time: Date; let areaName: String? }
    struct Visit: Encodable { let time: Date; let when: String; let timeZoneID: String }
    let place: Place?
    let visit: Visit?
}

/// `untimed`: the trip's photos without a time, on no day and no route; given with the trip's last day only
/// ("시각 미확인", `ArchiveStore.untimedTripPhotos`).
struct DayPhotosResult: Encodable { let tripID: UUID; let day: String; let photos: [DayPhoto]; var untimed: [DayPhoto] = [] }

/// One entry of a day's itinerary (`RecallEvent`): a group of photos, or a time zone change.
struct ItineraryEntry: Encodable {
    let id: String
    /// photos or timeZone.
    let kind: String
    let start: Date
    let end: Date
    /// "HH:mm" in the zone of the day at `start`.
    let localStart: String
    let localEnd: String
    /// The Mac app's symbol for it (SF Symbols name): photo, photo.stack, airplane or globe.
    let symbol: String
    let photoIDs: [UUID]
    /// How the photos were grouped (`RecallPhotoEpisode.Kind`): humanPlace, nearbyPhotos, unlocated or context.
    let group: String?
    let contextID: UUID?
    /// The place the group is a chapter of, and its name (`RecallEvent.placeChapter`).
    let placeID: String?
    let placeTitle: String?
    let fromTimeZoneID: String?
    let toTimeZoneID: String?
    /// The place heading this row starts, as the Mac app's itinerary shows it ("X 주변", a visit, an airport);
    /// nil while it continues the place of the row above (`RecallReadingRow.placeHeading`).
    var heading: String? = nil
    /// The heading place's own (local) name, read after it where it differs.
    var headingOriginal: String? = nil
    /// The heading is an airport's.
    var headingIsAirport: Bool? = nil
    /// The place the row is at, carried on from the row above while it continues that place.
    var place: String? = nil
    /// The name of the row's group: its place, its airport, the owner's name, its area, or 비행 중 (`placeTitle`).
    var name: String? = nil
    /// The entry's own lines as the Mac app writes them: a photo group's "해돋이 언덕 · 09:12–10:40 (도쿄 …)" and
    /// "사진 12장 · 1시간 28분" (`RecallWords.groupTitle/groupDetail`), a zone change's "시간대 이동 · 서울 → 파리 (−8시간)"
    /// and the date and time on either side.
    var title: String? = nil
    var detail: String? = nil
    /// 묶은 근거 (`RecallPhotoContextEvidenceView`): why a context group (a visit, a move) was put together; nil for any other row.
    var evidence: ContextEvidence? = nil
    /// Set on a move's line (kind hop).
    var hop: HopInfo? = nil
    /// Set on a group that is a photo block of the owner's (`RecallEvent.owner`): its cell and what is written in it.
    var block: BlockInfo? = nil
    /// Its place heading is not shown: the photos were taken on the way (inside a run of flights).
    var unheaded: Bool? = nil
    /// The row that first named the place this row names again after a run of flights.
    var reheadedFrom: String? = nil
}

struct BlockInfo: Encodable { let cellID: UUID; let title: String; let text: String }

/// A move's line in a day's itinerary (`RecallHop`), standing before the row it leads to.
struct HopInfo: Encodable {
    /// planned (the directions draw it), open (they leave it out) or drawn (a route the owner drew where no move was found).
    var kind = "planned"
    /// The analysis's move behind it; nil for a drawn route.
    let movementID: UUID?
    /// The id of the row (entry) it leaves; nil when it leaves no group of the day.
    let fromRow: String?
    /// The owner's choice of mode for it is saved as a review of the move, not as a stage.
    let keepsModeInReview: Bool
    var requestID: String? = nil
    var stageID: UUID? = nil
    var routeID: UUID? = nil
    /// The owner drew, pinned or staged something on this move: the menu offers 자동 경로로 되돌리기 (hop.revert).
    var reverts = false
    /// The line stands for several moves: flights that meet, a ride, or a run the owner joined.
    var run: RunInfo? = nil
    /// The move is a stay between two places, not a move (the line stands alone in front of the group it reaches).
    var stays: Bool? = nil
    /// The row this line moves in front of, when it heads a move whose first row is elsewhere (`Layout.moved`).
    var movedBefore: String? = nil
    /// The hop whose line stands for this one (the rest of a run of flights), which has no line of its own.
    var foldedInto: String? = nil
    /// The mode (`TravelMode` raw value) and whether the owner chose it.
    var mode: String? = nil
    var chosen: Bool? = nil
    /// A drawn route's line: observed, inferred or unknown (`RecallHopLook`).
    var look: String? = nil
    var meters: Double? = nil
    /// [latitude, longitude] where it leaves and arrives, when known.
    var departs: [Double]? = nil
    var arrives: [Double]? = nil
    /// An open move's modes that, once saved, put it on the map, in menu order.
    var choices: [String]? = nil
    /// The "?" on an open move: why the plan left it out, and whether a saved mode can draw it.
    var unknownReason: String? = nil
    var acceptsMode: Bool? = nil
    /// The row's words (`RecallHopRow`): "07:20 → 07:51", "강변 → 중앙역" (or the train line, or a flight's
    /// airports), "7.8km" (empty for a flight held in the air), the mode it shows ("unknown" = "?") and its title,
    /// the map's line beside it (observed, inferred, unknown) and the whole caption joined with " · ".
    var times: String? = nil
    var route: String? = nil
    var distance: String? = nil
    var shownMode: String? = nil
    var modeTitle: String? = nil
    var shownLook: String? = nil
    var caption: String? = nil

    mutating func words(_ words: HopWords) {
        times = words.times; route = words.route; distance = words.distance; shownMode = words.mode
        modeTitle = words.modeTitle; shownLook = words.look; caption = words.caption
    }
}

struct HopWords { let times: String; let route: String; let distance: String; let mode: String; let modeTitle: String; let look: String; let caption: String }

struct DayItineraryResult: Encodable {
    let tripID: UUID
    let day: String
    let entries: [DayItem]
    /// Set when the photos could not be grouped and each stands alone.
    let warning: String?
    /// The day's saved record, when it has one.
    let journal: JournalInfo?
    /// The owner can write in this day (not a trip looked back at).
    let canWrite: Bool
    /// A day nothing is written on yet asks for its record at the top, in the day's own facts (`RecallDayInvitation`); nil otherwise.
    let invitation: String?
    /// The 위치 (places without a photo) the owner put in the day, in time order: shown between the rows by their time.
    let places: [PlaceStopInfo]
    /// The owner's joins and cuts of moves in force on this day, oldest first (`RecallMoveJoin.Active`).
    let moveJoins: [MoveJoinInfo]
    /// The blocks the rows make with the place heading or move line that heads them, in order.
    let blocks: [GroupBlock]
}
/// A group of rows under one heading (`RecallItineraryBlocks.Block`): `head` is the id of the row whose place heads a
/// place block, or of the hop whose line heads a move block.
struct GroupBlock: Encodable, Sendable { let kind: String; let head: String; let firstRow: String; let lastRow: String; let start: Date; let end: Date; let photos: Int }
/// The moves a hop's line stands for: flights the owner chose that meet (flights), a ride, or a run the owner joined (owner).
struct RunInfo: Encodable, Sendable {
    let kind: String; let start: Date; let end: Date
    /// An owner run that also takes in the photos before its first move, or after its last.
    let takesBefore: Bool; let takesAfter: Bool
    /// The ids of the hop lines it stands for, in time order.
    let legs: [String]
}
/// photo.hide: photos the route leaves out are hidden from the itinerary and the map, or shown again (`hidden` false).
struct PhotoHideParams: Decodable { let tripID: UUID; let photoIDs: [UUID]; let hidden: Bool }
struct MoveJoinInfo: Encodable, Sendable { let kind: String; let start: Date; let end: Date; let takesPhotos: Bool }
/// move.join: the moves wholly inside `start`…`end` become one line, or with `apart` (`start == end` for one photo's time) each gets
/// its own line back. `takesPhotos` (이 사진들을 이동에 넣기) takes the photos beside the moves in too.
struct MoveJoinParams: Decodable { let tripID: UUID; let start: Date; let end: Date; let apart: Bool; let takesPhotos: Bool? }
struct PlaceStopInfo: Encodable, Sendable {
    let id: UUID
    let title: String
    let name: String
    let time: Date
    /// "HH:mm" in the day's zone, with "≈" in front when the app estimated the time.
    let localTime: String
    let timeIsEstimate: Bool
    let latitude: Double
    let longitude: Double
    /// place, airportTerminal or landmark, and the Mac's symbol for it (mappin, airplane or building.columns).
    let kind: String
    let symbol: String
}
/// placeStop.save: a new stop (no `id`, or an `id` not in the trip) needs name, latitude, longitude and time; a stop that
/// is there takes the fields given. A typed `time` is no estimate unless `timeIsEstimate` says so.
struct PlaceStopSaveParams: Decodable {
    let tripID: UUID; let id: UUID?; let name: String?; let latitude: Double?; let longitude: Double?
    let time: Date?; let timeIsEstimate: Bool?; let kind: String?
}
struct PlaceStopRemoveParams: Decodable { let tripID: UUID; let id: UUID }

/// One item of a day's itinerary: an entry (photos, a time zone change, a move's line) or a memo of the owner's.
enum DayItem: Encodable {
    case entry(ItineraryEntry)
    case note(NoteEntry)
    func encode(to encoder: Encoder) throws {
        switch self {
        case .entry(let entry): try entry.encode(to: encoder)
        case .note(let note): try note.encode(to: encoder)
        }
    }
}

/// A block of the owner's without photos the day shows (`JournalItineraryLayout`), standing in front of the
/// entry after it in `entries`, as the Mac app's itinerary places it.
struct NoteEntry: Encodable {
    /// The block's id (its cell's).
    let id: UUID
    var kind = "note"
    /// The cell's kind (`JournalCell.Kind`): note, heading, event, movement, or photoGroup for a block of the
    /// owner's whose photos the day no longer shows but whose writing stays.
    let cellKind: String
    let title: String
    let text: String
    /// Its place among the memos shown together with it, and their number: moving up or down (journal.move
    /// `by`) only steps among these, never past a block of photos.
    let index: Int
    let count: Int
}

/// A day record as the itinerary reads it.
struct JournalInfo: Encodable {
    let journalID: UUID
    /// The revision an edit goes on (journal.* `expectedRevisionID`).
    let revisionID: UUID
    let title: String
    /// Text written before the record had blocks; shown by the Mac app as its first memo once written in.
    let narrative: String
}

/// Writing in the itinerary (`journal.insert` / `setText` / `move` / `remove`). Each call saves, as writing in
/// the Mac app's itinerary saves as you go. `expectedRevisionID`: the revision the screen read; when the
/// record was written in since, the call fails with "changed" rather than overwrite that writing.
struct JournalInsertParams: Decodable {
    let tripID: UUID; let day: String
    /// The photo the memo goes in front of; the day's end without one.
    let beforePhotoID: UUID?
    let title: String?; let text: String
    let expectedRevisionID: UUID?
}
struct JournalTextParams: Decodable {
    let tripID: UUID; let day: String; let cellID: UUID
    let title: String?; let text: String
    let expectedRevisionID: UUID?
}
/// One of `beforePhotoID` (dragged in front of a photo; `toEnd` true for the day's end) or `by` (steps up or down).
struct JournalMoveParams: Decodable {
    let tripID: UUID; let day: String; let cellID: UUID
    let beforePhotoID: UUID?; let toEnd: Bool?; let by: Int?
    let expectedRevisionID: UUID?
}
struct JournalCellParams: Decodable {
    let tripID: UUID; let day: String; let cellID: UUID
    let expectedRevisionID: UUID?
}
struct JournalEditResult: Encodable {
    let journalID: UUID
    let revisionID: UUID
    /// The block the call made or changed.
    let cellID: UUID?
    /// edit.undo puts the record back as it was before this edit.
    var undoToken: UUID? = nil
    /// The questions asked under the block after the edit (이어서 묻기); answered by edit.answer.
    var followUps: [FollowUpInfo]? = nil
}
/// A question asked under a block after an edit (`EditFollowUp`), shown under the block holding `photoID`:
/// the accepting button (acceptTitle) calls edit.answer with accept true, 그대로 with false. `recommendsAccept`: the
/// accepting button is the default one.
struct FollowUpInfo: Encodable, Sendable {
    let id: UUID
    let tripID: UUID?
    let photoID: UUID
    let question: String
    let acceptTitle: String
    let declineTitle: String
    let recommendsAccept: Bool
}
struct DayModeParams: Decodable { let tripID: UUID; let day: String; let mode: String; let unused: Bool }
/// One toggle of 이날 타지 않은 이동 수단: the mode (`TravelMode` raw value), its name, whether it is set, and whether the
/// whole trip sets it (shown set, not changeable here).
struct DayModeChoice: Encodable, Sendable { let mode: String; let title: String; let unused: Bool; let wholeTrip: Bool; let help: String }
struct DayModesResult: Encodable, Sendable { let editable: Bool; let choices: [DayModeChoice] }
struct MapPlacesParams: Decodable { let tripID: UUID; let day: String?; let includedDays: [String]?; let until: Double? }
/// One place pin: a named point, its [longitude, latitude], and each visit there with its photos and why it is named so.
struct MapPlacePin: Encodable, Sendable {
    let title: String
    let coordinates: [Double]
    let photoCount: Int
    let visits: [MapPlaceVisit]
}
struct MapPlaceVisit: Encodable, Sendable {
    let id: UUID
    let title: String
    let basis: String
    let photoIDs: [UUID]
    let start: Date?
    let end: Date?
    /// The evidence the visit was grouped by (the Mac's `RecallPhotoContextEvidenceView`), nil for a visit with none.
    let context: MapVisitContext?
}
/// `headline` is the line under the visit's title; `details` the lines of 묶은 근거 in the Mac's order; `evidenceID`/`evidenceTitle`
/// the imported material it came from (the Mac's 이 위치 자료 보기 button opens it).
struct MapVisitContext: Encodable, Sendable {
    let basis: String
    let source: String
    let headline: String
    let details: [String]
    let evidenceID: UUID?
    let evidenceTitle: String?
}
/// A place on the map that is not a photo: a 위치 the owner put in (`id` "stop:<id>") or a landmark they confirmed ("landmark:<visit id>").
struct MapPlaceMark: Encodable, Sendable { let id: String; let title: String; let coordinates: [Double]; let time: Date; let symbol: String }
struct MapPlacesResult: Encodable, Sendable { let pins: [MapPlacePin]; let marks: [MapPlaceMark] }
struct FollowUpAnswerParams: Decodable { let followUpID: UUID; let accept: Bool }
struct RunOptionsParams: Decodable { let tripID: UUID; let day: String; let photoID: UUID; let picked: [UUID]? }
/// One 묶음 item of 사진 옵션: `action` newRun (open the 새 묶음 bar from firstPhotoID to lastPhotoID; Return calls
/// journal.makeRun), mergeRun (journal.mergeRun with photoID), setCover (cellID, photoID) or unmakeRun (cellID).
struct RunOption: Encodable, Sendable {
    let action: String
    let title: String
    var firstPhotoID: UUID? = nil
    var lastPhotoID: UUID? = nil
    var photoID: UUID? = nil
    var cellID: UUID? = nil
    init(action: String, title: String, firstPhotoID: UUID? = nil, lastPhotoID: UUID? = nil, photoID: UUID? = nil, cellID: UUID? = nil) {
        self.action = action; self.title = title; self.firstPhotoID = firstPhotoID; self.lastPhotoID = lastPhotoID
        self.photoID = photoID; self.cellID = cellID
    }
}
struct RunOptionsResult: Encodable, Sendable { let items: [RunOption] }
struct RunRangeParams: Decodable { let tripID: UUID; let day: String; let firstPhotoID: UUID; let lastPhotoID: UUID; let expectedRevisionID: UUID? }
struct RunRefusal: Encodable, Sendable { let refusal: String? }
struct RunPhotoParams: Decodable { let tripID: UUID; let day: String; let photoID: UUID; let expectedRevisionID: UUID? }
struct RunCoverParams: Decodable { let tripID: UUID; let day: String; let cellID: UUID; let photoID: UUID; let expectedRevisionID: UUID? }

struct PreviewResult: Encodable {
    let photoID: UUID
    /// A JPEG of at most `maxPixelSize` on its long side, made for this request, or the 640px preview.
    let path: String?
    let isStoredPreview: Bool
}

struct ClosedResult: Encodable { let closed: Bool }

/// The camera a map shows (`map.photoGroups`): its center, the degrees it spans and its size in points.
struct MapViewport: Decodable { let latitude: Double; let longitude: Double; let latitudeSpan: Double; let longitudeSpan: Double; let width: Double; let height: Double }
struct PhotoGroupsParams: Decodable { let tripID: UUID; let day: String?; let viewport: MapViewport }

/// One photo icon on the map: a group of photos standing together at this zoom, or one photo.
struct MapPhotoGroup: Encodable {
    let id: String
    /// [longitude, latitude], as GeoJSON.
    let coordinates: [Double]
    let photoIDs: [UUID]
    /// The photos stand at a position the app estimated: drawn as a dashed pin.
    let estimated: Bool
    /// The itinerary's bundle it shows (`RecallItineraryBundles.Bundle.id`): "owner:<cell>" or "app:<first photo>".
    let bundleID: String?
    /// The owner's block title, when the bundle is a named block of theirs.
    let title: String?
    /// What the bundle's capsule offers (map.setBundleShape `choice`): "spread" for a bundle shown as one place, "gather" otherwise; nil when none.
    let bundleChange: String?
    /// The owner chose how the bundle shows: "app" (앱 판단으로 되돌리기) is offered.
    let bundleCanReset: Bool
    /// The day its first photo was taken on (its colour), and "3-5일차" when its photos span days (`RecallPhotoClustering.dayLabel`).
    let day: Int?
    let dayLabel: String?
    /// "HH:mm" of its first photo, in that moment's zone.
    let localTime: String?
    /// The first photo's 640px preview file, when it exists.
    let thumbPath: String?
}
struct PhotoGroupsResult: Encodable {
    let tripID: UUID
    let day: String?
    let groups: [MapPhotoGroup]
}

/// 지도에서 장소 찾기 (`places.search`): what is typed, the map's view and, on a trip's map, the trip.
struct PlaceSearchParams: Decodable {
    let text: String
    let tripID: UUID?
    /// The map's view: its center and the degrees it spans.
    let viewport: SearchViewport?
}
struct SearchViewport: Decodable { let latitude: Double; let longitude: Double; let latitudeSpan: Double; let longitudeSpan: Double }

/// One place found, ranked as the Mac app's search list ranks it.
struct FoundPlace: Encodable {
    let id: String
    let title: String
    /// The list's grey word for it: 역, 공항, 명소, 여행 장소… (`PlaceSearchText.kindLabel`).
    let kindLabel: String
    /// visit, tripPlace, photoSpot, place, station, airport… (`PlaceSearchKind`).
    let kind: String
    /// The name the text matched, when it is not the title (another language, a former name).
    let matchedName: String?
    let detail: String?
    /// [longitude, latitude].
    let coordinates: [Double]
    /// Its footprint [west, south, east, north], when it has one: the map fits it when it is wider than 60 m.
    let bounds: [Double]?
    /// How far around it the map shows it when it has no footprint, in metres (`cameraRadiusMetres`).
    let cameraRadiusMetres: Double
    /// The trip's photos taken in or near it, in time order (이 근처 사진 보기).
    let nearbyPhotoIDs: [UUID]
}
struct PlaceSearchResultDTO: Encodable {
    let text: String
    let places: [FoundPlace]
    /// placeStoreMissing, placeSearchListMissing… (`PlaceSearchNote`): the list's one line under the places.
    let notes: [String]
}

// MARK: 새 사진 자동 추가
struct WatchParams: Decodable { let sourceID: UUID; let enabled: Bool }
struct WatchStatusValue: Encodable, Sendable {
    let sourceID: UUID
    let phase: String
    let label: String
    let message: String
    let pending: Int
    let added: Int
    let result: String
    let hasReport: Bool
    init(_ id: UUID, _ status: PhotoWatchStatus) {
        sourceID = id; phase = status.phase.rawValue; label = status.label; message = status.message
        pending = status.pending; added = status.added; result = status.result; hasReport = status.hasReport
    }
}
struct WatchStatusResult: Encodable, Sendable { let statuses: [WatchStatusValue] }
/// `photos.arrived`: new photos were added by the folder watch; `joinedTripID`/`status` when they joined the open trip.
struct PhotosArrived: Encodable, Sendable { let sourceID: UUID; let added: Int; let summary: String; var joinedTripID: UUID? = nil; var joined: Int? = nil; var status: String? = nil }

// MARK: 간판 글자로 장소 제안
struct SignTripParams: Decodable { let tripID: UUID }
struct SignAcceptParams: Decodable { let tripID: UUID; let photoID: UUID; let wholeBlock: Bool? }
struct SignSuggestionValue: Encodable, Sendable {
    let photoID: UUID
    let name: String
    /// "간판 글자로 추정: 이름", shown under the photo.
    let label: String
    let reason: String
    let latitude: Double
    let longitude: Double
    let radiusMeters: Double
    /// The photos without a place around it that 이 블록 전체 would place too (a lodging's sign).
    let blockPhotoIDs: [UUID]
    let lodging: Bool
}
struct SignSuggestionsResult: Encodable, Sendable { let suggestions: [SignSuggestionValue] }

// MARK: 설정 (the Mac's JourneySettingsView)
struct SetMapsParams: Decodable { var fetchesFromInternet: Bool? = nil; var offlineStorePath: String? = nil; var placeStorePath: String? = nil }
struct SetModelParams: Decodable { let model: String }
struct MapAreaValue: Encodable, Sendable { let id: UUID; let title: String; let importedAt: Date; let bytes: Int64; let size: String; let isAutomatic: Bool }
struct MapTotalValue: Encodable, Sendable { let count: Int; let bytes: Int64; let line: String }
struct StoreChoiceValue: Encodable, Sendable { let path: String; let label: String }
/// 오프라인 지도 (OpenStreetMap) and 임시 파일: what is kept for the open library, and the stores of this computer.
struct SettingsMaps: Encodable, Sendable {
    let offlineSummary: String
    let placeSummary: String
    let offlineStores: [StoreChoiceValue]
    /// "" : the first store that opens.
    let offlineStorePath: String
    let placeStorePath: String
    let fetchesFromInternet: Bool
    let areas: [MapAreaValue]
    let automatic: MapTotalValue
    let imported: MapTotalValue
    let routeCacheBytes: Int64
    let routeCacheSize: String
    var message: String? = nil
}
struct SettingsModels: Encodable, Sendable {
    let chosen: String
    let defaultModel: String
    /// Image-reading models in Ollama; nil when Ollama did not answer.
    let installed: [String]?
    let notice: String?
    /// Scene requests whose answer was lost or unreadable (결과 미확인 N장).
    let unanswered: Int
}
struct ClearedResult: Encodable, Sendable { let cleared: Int }

/// 기타's recent names (the "?" menu's quick choices and 여행 > 선택한 이동), most recent first, each once.
struct OtherNamesResult: Encodable, Sendable { let names: [String] }

/// 이름 바꾸기 on a place block: `namerID` is the 위치 at the block's start when it has one; otherwise `photoID` (the block's first photo)
/// and `start` (the block's start) put a new 위치 there, where that photo is shown.
struct BlockRenameParams: Decodable { let tripID: UUID; let name: String; let namerID: UUID?; let photoID: UUID?; let start: Date? }

// MARK: 제안 행 (명소·공항)
struct SuggestionsParams: Decodable { let tripID: UUID; let day: String? }
struct SuggestionAnswerParams: Decodable { let tripID: UUID; let id: String }
struct SuggestionAllParams: Decodable { let tripID: UUID; let day: String? }
/// A place the app proposes for the itinerary (`RecallPlaceSuggestion`): a landmark visit or an airport a flight left from or reached.
struct SuggestionInfo: Encodable, Sendable {
    let id: String
    /// landmark or airport.
    let kind: String
    let title: String
    let latitude: Double
    let longitude: Double
    let time: Date
    let localTime: String
    let photoIDs: [UUID]
    /// For an airport: whether the flight left from it (true) or came down at it.
    let departure: Bool?
}
struct SuggestionsResult: Encodable, Sendable { let tripID: UUID; let suggestions: [SuggestionInfo] }

/// What a photo group made from a context (a reviewed visit or move, a station, a landmark visit, a Timeline reading) was put together from.
struct ContextEvidence: Encodable, Sendable {
    /// The Mac's words for where the clue comes from ("시간표의 역 위치", "사용자 검토", ...).
    let source: String
    /// The context's basis (`RecallPhotoEpisodeContext.Basis`).
    let basis: String
    let start: Date
    let end: Date
    /// The mode the owner reviewed, for a move; nil when unknown.
    let mode: String?
    let reviewNote: String?
    /// The file or route the clue came from, for a water route or a station.
    let sourcePath: String?
    /// Some photos have no GPS and were linked by their time only.
    let missingGPS: Bool
    /// The imported material, to open it in the 자료 view.
    let sourceID: UUID
    /// The Mac's words: the line under the group's title and the lines of 묶은 근거 in order (as `map.places` carries them).
    let headline: String
    let details: [String]
}

// MARK: 도로·선로·항로 자료 가져오기 (NetworkImportSheet)
struct NetworkImportParams: Decodable {
    let path: String
    /// openStreetMap or other; absent = what the file declares (other), else openStreetMap.
    let origin: String?
    let attribution: String?
    let license: String?
    let includeTransportWays: Bool?
}
/// network.prepareExtent: the coverage a stored road dataset needs before routes and walking paths are looked for in it
/// (`ArchiveStore.prepareSelectedNetworkCoverage` / `prepareAllNetworkCoverage`): one dataset, or every one that still needs it.
struct NetworkPrepareParams: Decodable { let datasetID: UUID? }
struct NetworkPrepareResult: Encodable, Sendable { let prepared: Int; let failed: Int; let pending: Int }
struct NetworkImportResult: Encodable, Sendable {
    let id: UUID
    let title: String
    let origin: String
    let attribution: String
    let nodeCount: Int
    let wayCount: Int
    let warnings: [String]
    let status: String
}

// MARK: 공항 정류장 보기 (RecallAirMapStopView)
struct AirStopsParams: Decodable { let tripID: UUID; let day: String? }
struct AirStopVisit: Encodable, Sendable {
    /// The flight the visit belongs to (`RecallAirLegCandidate.id`).
    let legID: String
    let from: String
    let to: String
    /// The record is of the flight leaving this airport (true) or coming down at it.
    let departing: Bool
    let time: Date
    let localTime: String
    let observationCount: Int
    /// Photo times that clash with the flight (촬영 시각 충돌).
    let conflicting: Bool
}
struct AirStop: Encodable, Sendable {
    let id: String
    let name: String
    let iata: String?
    let latitude: Double
    let longitude: Double
    let visits: [AirStopVisit]
}
struct AirStopsResult: Encodable, Sendable { let tripID: UUID; let stops: [AirStop] }

// MARK: 사진 묶음 지도 보기 (RecallNotebookPlaceView)
/// The notebook's photo groups of a trip (the cells of its journal that hold photos), as the 여행기 사진 묶음 list and a group's map read them.
struct NotebookGroupsParams: Decodable {
    let tripID: UUID
    /// Only the groups of this day.
    let day: String?
    /// Only the groups that hold one of these photos (the map's selection).
    let photoIDs: [UUID]?
}
struct NotebookGroupPoint: Encodable, Sendable {
    let number: Int
    let latitude: Double
    let longitude: Double
    let photoIDs: [UUID]
}
struct NotebookGroupPhoto: Encodable, Sendable {
    let id: UUID
    /// Position in the group, from 1.
    let number: Int
    /// embedded, humanAnchor, reviewedEstimate or unknown; `mapped` says whether a pin shows it.
    let basis: String
    let basisWords: String
    let mapped: Bool
}
struct NotebookGroup: Encodable, Sendable {
    let journalID: UUID
    let revisionID: UUID
    let cellID: UUID
    let day: String
    let chapter: String
    let title: String
    let cover: UUID?
    let photos: [NotebookGroupPhoto]
    /// One pin per exact coordinate; its number is the first photo's place in the group.
    let points: [NotebookGroupPoint]
}
struct NotebookGroupsResult: Encodable, Sendable { let tripID: UUID; let groups: [NotebookGroup] }

/// itinerary.gaps: where photos picked up in the itinerary (일정에서 옮기기) can be let go on `day`, top to bottom,
/// with what letting go there does. The photos are those being moved; the day's own gaps leave them out.
struct ItineraryGapsParams: Decodable { let tripID: UUID; let day: String; let photoIDs: [UUID] }
struct ItineraryGapInfo: Encodable, Sendable {
    let id: String
    /// "between": in front of a run of photos or at the day's end; "inner": between two photos of one run.
    let kind: String
    /// between: the first photo of the run after the gap (none: the day's end or, with `startOfDay`, its line above a row without photos).
    let runFirstPhotoID: UUID?
    /// inner: the photo after the gap.
    let afterPhotoID: UUID?
    let beforePhotoID: UUID?
    /// "start", "end" for the day's own ends.
    let place: String?
    let startOfDay: Bool
    /// What letting go here does ("전망대 묶음에 넣기", "묶음 사이에 놓기", "이날 처음에 놓기") and the time they take ("≈14:32").
    let outcome: String
    let time: String
    let blockName: String?
    /// The owner's memos drawn above and under this gap's line: photos let go here stand after the first, in front of the second.
    let memosAbove: [UUID]
    let memosBelow: [UUID]
}
struct ItineraryGapsResult: Encodable, Sendable {
    let gaps: [ItineraryGapInfo]
    /// Photos held by an owner's block in another day's record: they stay there.
    let kept: [UUID]
    /// The photos that can be moved, in capture order.
    let moving: [UUID]
    var notice: String? = nil
}
/// itinerary.land: let `photoIDs` go in the gap `gapID` (from itinerary.gaps) of `day`.
struct ItineraryLandParams: Decodable { let tripID: UUID; let day: String; let photoIDs: [UUID]; let gapID: String; let expectedRevisionID: UUID? }

/// photo.moveToDay: photos dropped on a day of the itinerary (`ArchiveStore.moveItineraryPhotos`). photo.returnToCaptureDay: 원래 날로 되돌리기.
struct PhotoMoveToDayParams: Decodable { let tripID: UUID; let photoIDs: [UUID]; let day: String }
struct PhotoReturnToDayParams: Decodable { let tripID: UUID; let photoIDs: [UUID] }

// MARK: 출발 위치 바꾸기 / 도착 위치 바꾸기 (`ArchiveStore+HopEnds`)
/// What the move's header names for the end, read from the itinerary the screen already has: the photos of the groups it leaves
/// (`leaving`) and reaches (`arriving`), in capture order (none: the header names no group of the day), the place block the end's name
/// is, and the move's times. `side` is "start" (출발) or "end" (도착).
struct HopEndParams: Decodable {
    let tripID: UUID; let side: String; let rowKey: String
    let start: Date; let end: Date
    let leaving: [UUID]?; let arriving: [UUID]?
    let block: HopEndBlockParams?
    let name: String?
    /// A place chosen from the list or a click on the map; or a name typed with no place (`text`).
    let place: HopEndPlaceParams?
    let text: String?
    let asksTime: Bool?
}
struct HopEndBlockParams: Decodable { let namerID: UUID?; let start: Date; let latitude: Double?; let longitude: Double? }
struct HopEndPlaceParams: Decodable {
    let latitude: Double; let longitude: Double; let name: String?
    /// place, airportTerminal or landmark.
    let kind: String?
    /// mapPoint, "catalog:<key>" or "airport:<id>".
    let source: String?
}
struct HopEndTargetResult: Encodable, Sendable {
    let photoID: UUID?; let latitude: Double?; let longitude: Double?
    let otherLatitude: Double?; let otherLongitude: Double?
    /// Where the place field searches around: this end, else the other end.
    let searchLatitude: Double?; let searchLongitude: Double?
    /// A name can rename the end's place block.
    let canRename: Bool
}

/// trips.list and library.summary: `refresh` reads the library again (a drive plugged in or out) instead of using what the last change left.
struct RefreshParams: Decodable { let refresh: Bool? }
/// `library.contentToken`: the value of FirstScreen.token in the library folder, which goes away before any write that changes what a screen shows.
struct LibraryContentTokenResult: Encodable { let token: String }

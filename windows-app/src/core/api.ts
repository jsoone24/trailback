import type { FeatureCollection, Geometry } from "geojson";
import { CoreClient, PROTOCOL_VERSION, CoreError } from "./rpc";
import type { CoreTransport } from "../platform";

// Params and results of each trailbackd method, as Sources/TrailbackService/Messages.swift writes them.
// Times are UTC ISO 8601; `localTime` and `timeZoneID` are for display, so the screen never works out a
// time zone itself.

export interface HelloResult {
  protocol: number;
  core: string;
  methods: string[];
  timeZonesLoaded: boolean;
  airportsLoaded: boolean;
  /** false on a Linux without /usr/share/zoneinfo: every other method answers timeZoneDataMissing (apt install tzdata). */
  systemTimeZoneData?: boolean;
}

export interface TripSummary {
  id: string;
  title: string;
  start: string;
  end: string;
  timeZoneID: string;
  photoCount: number;
  /** "3.2–3.11 · 10일 · 1,200장", as the Mac sidebar writes it (TripHeaderText.listLine). */
  line?: string;
}

export interface LibraryResult {
  libraryID: string;
  title: string;
  path: string;
  formatVersion: number;
  photoCount: number;
  unreadableRecordCount: number;
  trips: TripSummary[];
}

export interface DayColors { light: string; dark: string; satellite: string }

export interface DaySummary {
  id: string;
  number: number;
  /** The local date, "2026-08-04". */
  date: string;
  timeZoneID: string;
  start: string;
  end: string;
  photoCount: number;
  /** The day has a written journal record (the teal dot in the day strip). */
  journal?: boolean;
  /** The day's colour per map background, once the core sends it. */
  color?: DayColors;
}

export interface TripResult {
  tripID: string;
  title: string;
  timeZoneID: string;
  hasAnalysis: boolean;
  /** 임시 보관함: photos held out of the map and route. */
  tray?: string[];
  analysisIsStale: boolean;
  /** [west, south, east, north], or null when nothing is located. */
  bounds: [number, number, number, number] | null;
  days: DaySummary[];
  /** "2030년 1월 5일 ~ 1월 9일 · 5일 · 사진 300장 · 이동 400 km 이상" (TripHeaderText.subtitle). */
  subtitle?: string;
  /** The open trip's sidebar row, with the zones of its first and last day. */
  line?: string;
  /** "일기 written/writable일" over the day strip. */
  writtenDays?: number;
  writableDays?: number;
  /** The colour of a line spanning several days, per map background. */
  severalDaysColor?: DayColors;
  warnings: string[];
}

export type LineStyle = "observed" | "inferred" | "flight" | "unknown";

export interface LineProperties {
  kind: "line";
  id: string;
  style: LineStyle;
  mode?: string;
  start: string;
  end: string;
  movementID?: string;
  title?: string;
  attribution?: string;
  /** The day the line belongs to; absent when it spans several days. */
  day?: number;
}

export interface PhotoProperties {
  kind: "photo";
  photoID: string;
  time: string;
  locationBasis: string;
  placement: string;
}

export type MapCollection = FeatureCollection<Geometry, LineProperties | PhotoProperties> & {
  /** What the map frames, [west, south, east, north]: on a day map, that day's photos, records, move ends and routes, not links into the next day. */
  bbox?: [number, number, number, number];
};

/** The map's camera, for map.photoGroups (RecallMapProjection). */
export interface MapViewport {
  latitude: number; longitude: number; latitudeSpan: number; longitudeSpan: number;
  /** The map's size in screen points. */
  width: number; height: number; metresPerPoint: number;
}
/** One camera icon: photos the map shows together, standing at the earliest one (RecallPhotoCluster). */
export interface PhotoGroup {
  id: string; latitude: number; longitude: number; photoIDs: string[];
  /** Photos at a position the app estimated, grouped apart from measured ones. */
  estimated: boolean;
  /** On a day map: the itinerary bundle the group follows, "owner:<cell>" or "app:<first photo>". */
  bundleID?: string;
  /** The itinerary button for the bundle: "spread" = 나눠 보기, "gather" = 한 곳으로 모으기, none = no button (map.photoGroups). */
  bundleChange?: "spread" | "gather" | null;
  /** 앱 판단으로 되돌리기 shows. */
  bundleCanReset?: boolean;
  /** The day of the group's first photo: its colour, and the day a click on the whole-trip map opens. */
  day?: number;
  /** "3일차", "3-5일차", "1·4일차"… */
  dayLabel?: string;
  /** The first photo's local time, "14:05". */
  localTime?: string;
  /** The landmark or visit every photo of the group belongs to. */
  place?: string;
  thumbPath?: string;
}

/** One place places.search found (PlaceSearchResult). */
export interface FoundPlace {
  id: string; title: string;
  /** "사원", "박물관", "동네"… */
  kindLabel: string;
  /** landmark, settlement, station, airport, visit, photoSpot, tripPlace. */
  kind: string;
  matchedName?: string | null; detail?: string | null;
  coordinates: [number, number];
  bounds?: [number, number, number, number] | null;
  cameraRadiusMetres: number;
  /** This trip's photos near it (이 근처 사진 보기). */
  nearbyPhotoIDs: string[];
}
/** settings.localAI: the 사진 장면 읽기 switch, the model it reads with, and why it cannot read now. */
export interface LocalAI { sceneReading: boolean; model?: string | null; problem?: "unavailable" | "noVisionModel" | null }

export interface PlacesResult { text: string; places: FoundPlace[]; notes: string[] }

export interface DayPhoto {
  photoID: string;
  /** The owner put it in another day (photo.moveToDay); photo.returnToCaptureDay takes it back. */
  placedElsewhere?: boolean;
  filename?: string;
  time?: string;
  localTime?: string;
  latitude?: number;
  longitude?: number;
  locationBasis: string;
  placement: "recorded" | "estimated" | "flight" | "unreachable" | "none" | string;
  thumbPath?: string;
  /** In the trip's 임시 보관함: shown dimmed, off the map and route. */
  held?: boolean;
  /** Hidden from the trip's views (photo.hide). */
  hidden?: boolean;
  /** The device's position is a rough guess (over 1 km) and nothing else places it: off the route, kept in the itinerary. */
  roughPosition?: boolean;
  /** For a photo the route leaves out: where the traveller was by the other photos, and when they were near its place. */
  offRoute?: { place?: { latitude: number; longitude: number; time: string; areaName?: string | null } | null; visit?: { time: string; when: string; timeZoneID: string } | null };
}

/** One entry of a day's itinerary (the Mac's RecallEvent): a group of photos, or a time zone change. */
/** A move line before the row it leads to (day.itinerary entries of kind "hop"). */
export interface HopInfo {
  /** The line stands for several moves on the ground (ride) or flights; 이동 나누기 cuts it (move.join apart). */
  run?: { kind: "flights" | "ride" | "owner"; start: string; end: string; takesBefore?: boolean; takesAfter?: boolean; legs: string[] };
  /** A flight folded into another's line: not drawn on its own. */
  foldedInto?: string;
  /** The analysis found a stay between the two places: the line cannot be joined across it. */
  stays?: unknown;
  kind: "planned" | "open" | "drawn";
  movementID?: string;
  /** The entry it leaves; null when it leaves no row of this day. */
  fromRow?: string | null;
  keepsModeInReview?: boolean;
  requestID?: string;
  stageID?: string;
  routeID?: string;
  /** road, walking, cycling, rail, flight, ferry, unknown. */
  mode?: string;
  chosen?: string;
  look?: "observed" | "inferred" | "unknown";
  meters?: number;
  departs?: [number, number];
  arrives?: [number, number];
  choices?: string[];
  unknownReason?: string;
  acceptsMode?: boolean;
  /** The row's own words when the core gives them: "09:10 → 10:05", "강변 → 중앙역", "4.2 km". */
  times?: string;
  route?: string;
  distance?: string;
  /** 기타: the owner's name for the mode. */
  other?: string;
  /** The owner drew, pinned or staged something on the move: 자동 경로로 되돌리기 applies (RecallHopRow MenuState.reverts). */
  reverts?: boolean;
  /** The row's mode and line as the Mac's hopRow decides them; "unknown" = the "?". */
  shownMode?: string;
  modeTitle?: string;
  shownLook?: "observed" | "inferred" | "unknown";
  /** times · route · distance, for help and accessibility. */
  caption?: string;
}

/** 경로 그리기's modes (RecallOwnerRouteDraft.modes): "Unknown" is a straight line. */
export type DrawMode = "Walking" | "Road vehicle" | "Cycling" | "Unknown";
export interface RouteDraftEnd { photoID: string; time: string; coordinates: [number, number] }
export interface RouteDraft {
  dayKey: string; zoneID: string; start: RouteDraftEnd; end: RouteDraftEnd;
  waypoints?: [number, number][] | null; legs?: unknown[] | null; editingRouteID?: string | null;
}

/** A photo edit's status line (none when the Mac shows none) and the token Ctrl+Z passes to edit.undo. */
/** itinerary.gaps: a place photos being moved can be let go (Mac's ItineraryGap), with the words the landing box shows. */
export interface LandingGap { id: string; kind: "between" | "inner"; runFirstPhotoID?: string; afterPhotoID?: string; outcome: string; time: string; place?: "start" | "end"; beforePhotoID?: string; startOfDay?: boolean; blockName?: string }
export interface LandingGaps { gaps: LandingGap[]; kept?: string[]; notice?: string }

export interface GapPhoto { photoID: string; thumbPath?: string | null; localTime?: string; filename?: string; removedFromTrip?: boolean }

export interface EditResult {
  status?: string | null; undoToken?: string | null;
  /** After a time change: questions shown under the photo (맞추기 / 그대로, 모두 옮기기 / 이 사진만), answered with edit.answer. */
  followUps?: FollowUp[];
  /** "3일차로 옮겨졌습니다": said next to the photo or on the status line. */
  notice?: string | null;
}

/** TravelMode raw values, as hop.setMode takes them; "Unknown" with a name is 기타. */
export type HopModeRaw = "Walking" | "Road vehicle" | "Cycling" | "Rail / transit" | "Flight" | "Ferry" | "Unknown";
export interface HopModeEntry { mode?: HopModeRaw | null; name?: string | null; savedAt: string }
/** The status line, the move the choice stands on now (a new analysis gives it a new id), its choices oldest first. */
export interface HopModeResult { status: string; movementID: string; history: HopModeEntry[] }

export interface ItineraryEntry {
  /** 사진 근거: the file or record the group's places came from. */
  evidence?: { source: string; basis: string; start?: string; end?: string; mode?: string; reviewNote?: string; sourcePath?: string; missingGPS?: boolean; sourceID?: string; headline?: string; details?: string[] };
  id: string;
  kind: "photos" | "timeZone" | "hop" | "note";
  hop?: HopInfo;
  /** A memo (kind "note"): its Markdown, and its place among the memos standing together. */
  text?: string;
  /** The journal cell's kind (a memo is "note"). */
  cellKind?: string;
  /** A photo row that is an owner block carries its cell. */
  block?: { cellID: string; title?: string; text?: string };
  title?: string;
  index?: number;
  count?: number;
  start: string;
  end: string;
  /** "HH:mm" in the day's zone at `start`. */
  localStart: string;
  localEnd: string;
  /** The Mac's symbol: photo, photo.stack, airplane or globe. */
  symbol: string;
  photoIDs: string[];
  /** humanPlace, nearbyPhotos, unlocated or context. */
  group?: string;
  contextID?: string;
  /** The place the group is a chapter of; a heading where it changes. */
  placeID?: string;
  placeTitle?: string;
  fromTimeZoneID?: string;
  toTimeZoneID?: string;
}

export interface JournalChange {
  journalID: string; revisionID: string; cellID?: string;
  /** edit.undo puts the record back as it was before this edit. */
  undoToken?: string;
  /** journal.mergeRun: where the photos coming into the block should stand, asked under the block. */
  followUps?: FollowUp[];
}
/** A question after an edit (묶음 합치기): accept (원래 위치로 / 묶음 위치로 / 맞추기) or decline (그대로). */
export interface FollowUp {
  id: string; tripID?: string; photoID: string; question: string;
  acceptTitle: string; declineTitle: string; recommendsAccept: boolean;
}
export interface TimeZoneCandidate {
  id: string;
  parameters: { timeZoneID: string | null; repeatedTime: "earlier" | "later" };
  usesEmbeddedOffset: boolean;
  title: string;
  localReadings: string[];
  noReadingsLine?: string;
  projectedDay?: string;
  utc: string;
  correctedTime: string;
  referenceLine: string;
  nearbyReferencePhotoIDs: string[];
  minimumReferenceSeconds?: number;
}
export interface PhotoSubjects {
  subjects: { id: string; name: string; placeLine?: string; review?: { reviewID: string; model: string } }[];
  line?: string;
}
/** One 묶음 item of 사진 옵션, in the Mac menu's order. */
export interface RunOption {
  action: "newRun" | "mergeRun" | "setCover" | "unmakeRun" | string;
  title: string;
  firstPhotoID?: string; lastPhotoID?: string; photoID?: string; cellID?: string;
}

export interface DayItineraryResult {
  tripID: string; day: string; entries: ItineraryEntry[]; warning?: string;
  /** The day's written title and narrative, as the itinerary shows them above its rows. */
  journal?: { journalID?: string; revisionID?: string; title?: string | null; narrative?: string | null };
  /** The day takes writing (not a past version). */
  canWrite?: boolean;
  /** Saved 이동 합치기 (move.join): the stretches joined into one line. */
  moveJoins?: { kind: string; start: string; end: string; takesPhotos: boolean }[];
  /** 사진 없는 장소: places the writer named without a photo. */
  places?: PlaceStop[];
  /** One line at the top of a day with nothing written ("X에서 시작해 Y까지 · 사진 N장 · …"); null shows nothing. */
  invitation?: string | null;
}

/** One place stop of a day (placeStop.save / remove). */
export interface Suggestion { id: string; kind: "landmark" | "airport"; title: string; latitude: number; longitude: number; time: string; localTime: string; photoIDs: string[]; departure?: boolean }
export interface PlaceStop { id: string; title: string; name: string; time: string; localTime: string; timeIsEstimate?: boolean; latitude: number; longitude: number; kind?: string; symbol?: string }

/** `untimed`: the trip's photos without a time (시각 미확인); given with the trip's last day only. */
/** 쉴 때 사진 읽기: the local model reading the open trip's photos while nothing else runs. */
export interface ScenesStatus { idleReading: boolean; sceneReading: boolean; paused: boolean; running: boolean; activity: string; notice?: string }
export interface ScenesActivity { tripID?: string | null; activity: string; paused: boolean; applied?: boolean; notice?: string }

/** 도로 후보 (roadFile.*): a saved road file's network compared with the trip's recorded positions. */
export interface RoadDataset { id: string; title: string; digest: string; origin: string; attribution: string; nodeCount: number; wayCount: number; warnings: string[] }
export interface RoadChoice { dataset: string; digest: string; mode: "walking" | "cycling" | "driving" | string }
export interface RoadAnchor { id: string; time: string; localTime: string; meters: number; vertex?: number | null; photoID?: string | null }
export interface RoadLeg { id: string; source: string; mode: string; partial: boolean; meters: number; start: string; end: string; geometry: [number, number][]; anchors: RoadAnchor[] }
export interface RoadLegsResult { legs: RoadLeg[]; modeLabel: string; source: string; notice?: string | null }

/** 사진 묶음 지도 보기 (journal.groups). */
export interface NotebookGroup {
  journalID: string; revisionID: string; cellID: string; day: string; chapter: string; title: string; cover?: string | null;
  photos: { id: string; number: number; basis: string; basisWords: string; mapped: boolean }[];
  points: { number: number; latitude: number; longitude: number; photoIDs: string[] }[];
}

/** 카메라 시계 의심 (clock.doubts): a camera whose photos' light does not fit the time they say. */
export interface ClockDoubt { camera: string; dayID: string; photoID: string; words: string; photoIDs: string[] }

export interface DayPhotosResult { tripID: string; day: string; photos: DayPhoto[]; untimed?: DayPhoto[] }
export interface WatchStatus { hasReport?: boolean; sourceID: string; phase: "off" | "starting" | "waiting" | "reading" | "paused" | "needsFolder" | string; label?: string; message?: string; pending?: number; added?: number }
export interface SignSuggestion { photoID: string; name: string; label: string; reason?: string; latitude: number; longitude: number; radiusMeters?: number; blockPhotoIDs?: string[]; lodging?: boolean }
export interface LandmarkVisit { id: string; title: string; shownTitle?: string; photoIDs: string[]; start: string; end: string; latitude: number; longitude: number; confirmed: boolean; quiet?: boolean; seenInPhotos?: boolean; alternatives: { key: string; name: string; shownName?: string }[] }
export interface PhotoSource { id: string; name: string; path: string; isAvailable: boolean; photoCount: number }
export interface LibrarySummary { title: string; line: string; help: string; photoCount: number; changedPhotoCount: number; unavailablePhotoCount: number; sources: PhotoSource[] }

/** A photo as the library's browser and the trip editor show it (PhotoTileView). */
export interface LibraryPhoto {
  photoID: string;
  filename: string;
  relativePath: string;
  localTimestamp?: string;
  timeBasis: "recorded" | "clockCorrected" | "humanReported" | "inferred" | "unknown" | string;
  /** "시각 직접 지정", "추정 시각": shown as is. */
  timeNote?: string;
  thumbPath?: string;
  missing: boolean;
  changed: boolean;
  companionCount: number;
  duplicateCount: number;
  duplicateNote?: string;
  tripID?: string;
  /** The search found it only in a reviewed description (PhotoTileView's contentMatch). */
  contentMatch?: { excerpt: string; semanticOnly: boolean };
}
export interface PhotoDayGroup { id: string; title: string; photoCount: number; photos: LibraryPhoto[] }
export interface PhotoDaysResult { line: string; help: string; days: PhotoDayGroup[] }

export interface TripDraft {
  existingTripID?: string;
  /** 새 여행 / 여행 편집. */
  heading: string;
  /** 만들기 / 저장. */
  saveTitle: string;
  title: string;
  start: string;
  end: string;
  /** The trip's own zone; sent back on save. */
  zone: string;
  startZone: string;
  endZone: string;
  localDays?: number;
  /** Civil dates in those zones, "2025-11-02", for the date fields. */
  startDate: string;
  endDate: string;
  periodKnown: boolean;
  periodNote?: string;
  photoIDs: string[];
  sourceIDs: string[];
  /** Null hides the row and sends none. */
  unusedModes?: string[] | null;
  modeChoices: { mode: string; title: string }[];
  evidenceSources?: { id: string; title: string; pointCount: number }[];
}
/**
 * The editor's photo choice, kept by the core (TripEditorPhotoSelection): the screen carries
 * included/excluded/followsPeriod from each answer to the next call.
 */
export interface PeriodSelection { included: string[]; excluded: string[]; followsPeriod: boolean }
export interface PeriodPhotosParams extends PeriodSelection {
  tripID?: string; saved?: string[]; zone: string; start: string; end: string; startZone: string; endZone: string;
  datesChanged: boolean; toggle?: string; clear?: boolean; revert?: boolean;
  /** A new trip: trip.draft's own start and end, as for trip.save. */
  draftStart?: string; draftEnd?: string;
}
export interface PeriodPhotosResult extends PeriodSelection {
  summary?: string; chosenCount: number; isChanged: boolean; chosen: string[]; photos: LibraryPhoto[];
}
export interface SaveTripParams {
  tripID?: string; title: string; start: string; end: string; zone: string; startZone: string; endZone: string;
  photoIDs: string[]; sourceIDs: string[]; unusedModes?: string[];
  /** A new trip: trip.draft's own start and end, so a date left as proposed keeps the proposal's exact time. */
  draftStart?: string; draftEnd?: string;
}

/** What one 사진 가져오기 did (ImportReport). */
export interface ImportReport {
  imported: number; unchanged: number; deferred: number; changed: number; failed: number; unsupported: number;
  withCaptureTime: number; withCoordinates: number; withPreview: number;
  /** One line per file, at most 100. */
  issues: string[];
  /** Up to a few of the photos just added, to show (fetched with photos.days photoIDs). */
  examples: string[];
  /** Every photo just added, for 추가한 사진 모아 보기. */
  addedPhotoIDs: string[];
  /** An added photo no trip holds yet: 이 사진으로 여행 만들기… opens trip.draft around it. */
  unassignedPhotoID?: string | null;
  /** The Mac opens the new trip's editor at once (a library's first photos). */
  opensNewTrip?: boolean;
}
/** job.progress: the status line's words and bar. fraction null = a bar that does not count. */
export interface JobProgress { jobID: string; activity: string; help?: string; fraction: number | null; canCancel: boolean }
/** job.done: how the job ended. */
export interface SemanticMatch { photoID: string; reviewID?: string; reason?: string }
export type SemanticStart = { asks: { requests: number; descriptions: number; bytes: number } } | { jobID: string } | { result: { matches: SemanticMatch[]; excluded?: number; complete?: boolean } };
export interface AIReview { reviewID: string; decision: "keep" | "edit" | "dismiss"; text: string; reason?: string }
export interface AIJob {
  jobID: string; stage: "scene" | "correlation"; stageTitle: string; state: "queued" | "completed" | "failed" | "cancelled" | "uncertain"; createdAt: string; model?: string;
  blockReason?: string; inputNotice?: string; suggestedText?: string;
  result?: {
    resultID: string; validationIssue?: string;
    scene?: { text: string; visibleText: string[]; clues: string[]; uncertainties: string[] };
    correlation?: { hypotheses: { title: string; reason: string; uncertainty: string }[]; contradictions: string[]; questions: string[] };
    review?: AIReview; reviews: AIReview[];
  };
}
export interface AIState { vision: { policy: string; model?: string }; correlation: { policy: string; model?: string }; jobs: AIJob[]; reviewedText?: string }
export interface JobDone {
  jobID: string;
  /** An AI job (ai.readPhoto / ai.correlate) ended; aiBlocked says why it waits (memory), and ai.run again with acknowledgePressure goes on. */
  aiJob?: string; aiBlocked?: string;
  /** photos.semanticSearch's answer, once its job is done. */
  semantic?: { matches: SemanticMatch[]; excluded?: number; complete?: boolean };
  outcome: "done" | "cancelled" | "failed";
  /** What was just done, for the status line. */
  status?: string;
  /** title: the alert's title when the Mac shows the failure as an alert (백업하지 못했습니다). */
  failure?: { message: string; suggestion?: string; title?: string; technical?: string; recovery?: string };
  report?: ImportReport;
  /** book.render's result. */
  book?: BookResult;
  /** trip.analyze, once per trip: the run left moves without a map; call maps.estimate quietly. */
  offersMapData?: boolean;
  /** evidence.import: the record taken in; analyzesTrip: call trip.analyze for that trip next, as the Mac does. */
  evidenceID?: string;
  analyzesTrip?: string;
  /** trip.import: the trip received, to open. */
  tripID?: string;
  /** maps.fetch with thenAsk: what only the public server still has, asked as 지도 받기's question. */
  question?: MapQuestion;
}

/** 지도 받기's confirmation in the Mac's words; buttons 받기 (maps.fetch publicServer) and 취소. */
export interface MapQuestion {
  title: string;
  message: string;
  streets: number; main: number; ferries: number; networkAreas: number;
  megabytes: number; minutes: number;
}
/** maps.estimate: a status line, a take already started (jobID, ends with job.done), or the question. */
export interface MapsEstimate { status?: string; jobID?: string; question?: MapQuestion }

/** photo.info: the inspector's words, as PhotoInspectorView writes them. */
export interface PhotoInfo {
  photoID: string;
  /** 받은 사진: why its place is an estimate, and what was decided about it. */
  received?: { explanation: string; decision?: string | null; confidence?: string };
  filename: string;
  thumbPath?: string;
  /** "2025년 11월 2일 17:55 (UTC+9)" or 촬영 시각 미확인. */
  captureLine: string;
  /** "기온 주변". */
  place?: string;
  /** How the map stands it: "사진에 기록된 위치", "앞뒤 사진으로 추정한 위치". */
  placeBasis?: string;
  /** Camera · lens · clock doubt. */
  cameraLine: string;
  notices: { title: string; detail?: string }[];
  /** 지도에서 위치 옮기기: the photo is in the open trip. */
  canPlaceOnMap: boolean;
  originalMissing: boolean;
  /** The original's full path, for 탐색기에서 보기. */
  path: string;
  /** 자세한 정보, in order. */
  details: { label: string; value: string; detail?: string }[];
  related: { title: string; detail: string; photos: { photoID: string; relativePath: string }[]; more?: number }[];
  previewIssue?: string;
  history: { kind: "clock" | "location"; text: string; detail?: string; when?: string; revisionID: string; restore?: string | null }[];
  latitude?: number;
  longitude?: number;
  tripID?: string;
}

/** settings.maps: the offline OpenStreetMap section, in JourneySettingsView's words. */
export interface MapSettings {
  offlineSummary: string;
  /** Where the offline map is kept, when there is more than one; "" = 자동. */
  stores?: { path: string; label: string }[];
  storePath: string;
  placeSummary: string;
  fetchesFromInternet: boolean;
  /** "12곳 · 340 MB", absent when none. */
  automaticLine?: string;
  importedLine?: string;
  areas: { id: string; title: string; detail: string }[];
  /** Shown when nothing is saved yet. */
  emptyText?: string;
  /** The section's footer (internetNote). */
  note: string;
  /** 경로 계산 임시 파일 size, "120 MB". */
  cacheText: string;
  cacheBytes: number;
}

/** The question before a removal (ArchiveStore.removalConfirmation). */
export interface Removal { title: string; message: string; action: string }

/** A book's settings and chosen days, kept with the trip (BookExportSheet's composition). */
export interface BookCaption { journalID: string; photoID: string; text: string }
export interface BookComposition {
  title: string;
  layout: "journal" | "photobook";
  includesMap: boolean;
  includesRetainedPreviews: boolean;
  /** Every day with photos, in the book's order; `selected` are put in. */
  order: string[];
  selected: string[];
  days: { id: string; title: string; detail: string; photoIDs: string[] }[];
  /** Photo descriptions written for the book (BookPhotoCaption); empty text means none. */
  captions: BookCaption[];
  /** The day shown when the sheet opened, for 이날만. */
  offeredDay?: string;
  photoLimit: number;
  revisionID?: string;
}
export type BookSettings = Pick<BookComposition, "title" | "layout" | "includesMap" | "includesRetainedPreviews" | "order" | "selected" | "captions">;
/** A rendered book: the preview PDF and the pages to check (BookExportResult). */
export interface BookResult {
  pdfPath: string;
  pageCount: number;
  sha256: string;
  issues: { chapterDay: string; filename: string; pageNumber: number; message: string; recovery: string }[];
}

export interface PreviewResult { photoID: string; path: string | null; isStoredPreview: boolean }

/** The typed face of trailbackd. Every call the screen makes to the core goes through here. */
/** 묶은 근거 of a place visit (RecallPhotoContextEvidenceView): the clue's source line, the line under the title, and the lines of the fold-out in the Mac's order. */
export interface MapVisitContext { basis: string; source: string; headline: string; details: string[]; evidenceID?: string; evidenceTitle?: string }

export class Core {
  readonly client: CoreClient;
  hello: HelloResult | null = null;

  constructor(transport: CoreTransport, secondary = false) { this.client = new CoreClient(transport, secondary); }
  /** Answers a request the core sends to the screen (map.snapshot while a book is made). */
  handle(method: string, handler: (params: any) => Promise<unknown>) { return this.client.handle(method, handler); }

  async connect(locale = "ko"): Promise<HelloResult> {
    await this.client.start();
    const hello = await this.client.request<HelloResult>("hello", { protocol: PROTOCOL_VERSION, locale });
    if (hello.protocol !== PROTOCOL_VERSION) {
      throw new CoreError(-32000, "protocolMismatch", "핵심 프로그램 버전이 맞지 않습니다.");
    }
    this.hello = hello;
    return hello;
  }

  supports(method: string) { return this.hello?.methods.includes(method) ?? false; }

  /** `deferCheck`: the core answers once the snapshot is read and checks the file in the background; a damaged library is closed with `library.damaged`. */
  openLibrary(path: string, deferCheck = true) { return this.client.request<LibraryResult>("library.open", deferCheck ? { path, deferCheck: true } : { path }); }
  onLibraryDamaged(listener: (d: { path: string }) => void) { return this.client.on("library.damaged", listener); }
  onTripLinesReady(listener: (d: { tripID: string }) => void) { return this.client.on("trip.linesReady", listener); }
  createLibrary(path: string, title: string) { return this.client.request<LibraryResult>("library.create", { path, title }); }
  /** `refresh`: read the library again (a drive plugged in or out) instead of what the last change left; only where the Mac reloads its snapshot. */
  /** The mark that names the library's content (FirstScreen.token); the core removes it before a write that changes what a day shows. */
  contentToken() { return this.client.request<{ token: string }>("library.contentToken"); }
  librarySummary(refresh = false) { return this.client.request<LibrarySummary>("library.summary", refresh ? { refresh: true } : undefined); }
  photoDays(filter: { sourceID?: string; month?: string; day?: string; photoIDs?: string[]; search?: string; semanticMatches?: { photoID: string; reviewID?: string }[]; groupsRAWCompanions?: boolean } = {}) { return this.client.request<PhotoDaysResult>("photos.days", filter); }
  tripDraft(p: { tripID?: string; aroundPhotoID?: string } = {}) { return this.client.request<TripDraft>("trip.draft", p); }
  periodPhotos(p: PeriodPhotosParams) { return this.client.request<PeriodPhotosResult>("trip.periodPhotos", p); }
  saveTrip(p: SaveTripParams) { return this.client.request<TripSummary>("trip.save", p); }
  deleteTrip(tripID: string) { return this.client.request<{ deleted: boolean; status?: string }>("trip.delete", { tripID }); }
  addSource(path: string) { return this.client.request<{ jobID: string }>("sources.add", { path }); }
  /** 경로 다시 찾기: a job like sources.add, with the Mac's own status lines. Errors: busy, notFound. */
  // Without an offline map or the hosted road pack, and with internet allowed, the first call answers
  // asksBeforeSending: the screen asks the owner and calls again with sendsToPublicServer.
  analyzeTrip(tripID: string, sendsToPublicServer?: boolean) {
    return this.client.request<{ jobID?: string; asksBeforeSending?: boolean }>("trip.analyze",
      sendsToPublicServer === undefined ? { tripID } : { tripID, sendsToPublicServer });
  }
  /** files.panel: the Mac open/save panel's words for backup, tripExport, tripImport, evidence. */
  filePanel(kind: "backup" | "tripExport" | "tripImport" | "evidence", tripID?: string) {
    return this.client.request<import("../platform/types").FilePanel>("files.panel", tripID ? { kind, tripID } : { kind });
  }
  /** 위치 기록 가져오기: a job; pass the open trip. */
  importEvidence(path: string, tripID?: string) { return this.client.request<{ jobID: string }>("evidence.import", tripID ? { path, tripID } : { path }); }
  /** 여행 보내기: a job. */
  exportTrip(tripID: string, path: string) { return this.client.request<{ jobID: string }>("trip.export", { tripID, path }); }
  /** 여행 받기: a job; job.done.tripID is the trip to open. */
  importTrip(path: string) { return this.client.request<{ jobID: string }>("trip.import", { path }); }
  /** 보관함 백업: a job. */
  backupLibrary(path: string) { return this.client.request<{ jobID: string }>("library.backup", { path }); }
  /** 여행 > 지도 받기… (and, quietly, the offer after a route run). asks false: the trip screen isn't showing. */
  estimateMaps(tripID: string, opts: { quietly?: boolean; asks?: boolean } = {}) {
    return this.client.request<MapsEstimate>("maps.estimate", { tripID, ...opts });
  }
  /** The take of 지도 받기 as a job; 받기 on the question passes publicServer true. */
  fetchMaps(tripID: string, publicServer: boolean, opts: { thenAsk?: boolean; quietly?: boolean } = {}) {
    return this.client.request<{ jobID: string }>("maps.fetch", { tripID, publicServer, ...opts });
  }
  /** photo.setTime: 시간 바꾸기, the photo's capture time read in `zone`. */
  /** `estimated`: saved as the app's own estimate, with no follow-up questions (off-route 이 시각으로 맞추기). */
  setPhotoTime(photoID: string, time: string, zone: string, tripID?: string, options: { estimated?: boolean } = {}) { return this.client.request<EditResult>("photo.setTime", { photoID, time, zone, ...(tripID ? { tripID } : {}), ...(options.estimated ? { estimated: true } : {}) }); }
  /** photo.shiftTimes: photos moved in time together (a group's new start). */
  shiftPhotoTimes(photoIDs: string[], seconds: number, tripID?: string) { return this.client.request<EditResult>("photo.shiftTimes", { photoIDs, seconds, ...(tripID ? { tripID } : {}) }); }
  /** photo.setPlaces: 위치 옮기기; a place without coordinates goes back to the photo's own GPS or the estimate. */
  setPhotoPlaces(places: { photoID: string; latitude?: number; longitude?: number; placeName?: string; reason?: string; estimated?: boolean }[], name?: string) {
    return this.client.request<EditResult>("photo.setPlaces", { places, name });
  }
  restoreClock(revisionID: string) { return this.client.request<EditResult>("photo.restoreClock", { revisionID }); }
  restoreLocation(revisionID: string) { return this.client.request<EditResult>("photo.restoreLocation", { revisionID }); }
  restoreGPS(photoID: string) { return this.client.request<EditResult>("photo.restoreGPS", { photoID }); }
  /** photo.choosePlacement: 기록된 위치 쓰기 (recorded), 추정 위치 쓰기 (confirmed), 앱 추정으로 되돌리기 (estimate or none). */
  choosePlacement(tripID: string, photoID: string, choice?: "recorded" | "confirmed" | "estimate") { return this.client.request<EditResult>("photo.choosePlacement", { tripID, photoID, ...(choice ? { choice } : {}) }); }
  /** photo.decideEstimate: 받은 사진의 추정 위치를 맞다고/아니라고 하거나 다시 열기. */
  decideEstimate(tripID: string, photoID: string, decision: "confirm" | "reject" | "reopen") { return this.client.request<EditResult>("photo.decideEstimate", { tripID, photoID, decision }); }
  /** placeStop.save: a new stop needs name, coordinates and time; an old one (id) can change any of them. */
  savePlaceStop(p: { tripID: string; id?: string; name?: string; latitude?: number; longitude?: number; time?: string; timeIsEstimate?: boolean; kind?: string }) { return this.client.request<EditResult>("placeStop.save", p); }
  removePlaceStop(tripID: string, id: string) { return this.client.request<EditResult>("placeStop.remove", { tripID, id }); }
  /** hop.otherNames: the last five 기타 names, newest first. */
  hopOtherNames() { return this.client.request<{ names: string[] }>("hop.otherNames"); }
  /** block.rename: 장소 블록의 이름. namerID = the place stop starting the block; else the block's first photo and its start. */
  renameBlock(p: { tripID: string; name: string; namerID?: string; photoID?: string; start?: string }) { return this.client.request<EditResult>("block.rename", p); }
  /** move.join: 이동 합치기 (apart false) or 나누기 (apart true) over start…end; edit.undo takes it back. */
  joinMoves(p: { tripID: string; start: string; end: string; apart: boolean; takesPhotos?: boolean }) { return this.client.request<EditResult>("move.join", p); }
  /** signs.read: 간판 글자 읽기 (a job; needs 사진 장면 읽기 on). */
  readSigns(tripID: string) { return this.client.request<{ jobID: string }>("signs.read", { tripID }); }
  /** 의미 검색 (Ollama 설명으로 찾기): the policy, and the search; a job's matches come in job.done's semantic. */
  semanticPolicy() { return this.client.request<{ policy: "off" | "local" | "ask"; model?: string; descriptions?: number }>("photos.semanticPolicy"); }
  setSemanticPolicy(policy: "off" | "local" | "ask") { return this.client.request<unknown>("photos.setSemanticPolicy", { policy }); }
  semanticSearch(query: string, photoIDs?: string[], confirmed?: boolean) {
    return this.client.request<SemanticStart>("photos.semanticSearch", { query, ...(photoIDs ? { photoIDs } : {}), ...(confirmed ? { confirmed } : {}) });
  }
  aiState(photoID: string, tripID?: string) { return this.client.request<AIState>("ai.state", { photoID, ...(tripID ? { tripID } : {}) }); }
  aiReadPhoto(p: { photoID: string; tripID?: string; includeText?: boolean; forceNew?: boolean; confirmed?: boolean; acknowledgePressure?: boolean }) {
    return this.client.request<{ jobID?: string; cached?: boolean; asks?: { stage: string; bytes: number } }>("ai.readPhoto", p);
  }
  aiCorrelate(p: { resultID: string; forceNew?: boolean; confirmed?: boolean; acknowledgePressure?: boolean }) { return this.client.request<{ jobID?: string; cached?: boolean; asks?: { stage: string; bytes: number } }>("ai.correlate", p); }
  aiRun(jobID: string, acknowledgePressure?: boolean) { return this.client.request<unknown>("ai.run", { jobID, ...(acknowledgePressure ? { acknowledgePressure } : {}) }); }
  aiCancelQueued(jobID: string) { return this.client.request<unknown>("ai.cancelQueued", { jobID }); }
  aiReview(resultID: string, decision: "keep" | "edit" | "dismiss", text: string, reason?: string) { return this.client.request<unknown>("ai.review", { resultID, decision, text, ...(reason ? { reason } : {}) }); }
  aiRestoreReview(reviewID: string) { return this.client.request<unknown>("ai.restoreReview", { reviewID }); }
  aiSetPolicy(feature: "vision" | "evidenceCorrelation", policy: "off" | "local" | "ask", model: string) { return this.client.request<unknown>("ai.setPolicy", { feature, policy, model }); }
  aiModels() { return this.client.request<{ name: string; size?: string }[]>("ai.models"); }
  /** 공항·명소 제안 행: 일정에 추가 (accept) or ×, one by one or all. */
  suggestions(tripID: string, day?: string) { return this.client.request<{ suggestions: Suggestion[] }>("suggestions.list", { tripID, ...(day ? { day } : {}) }); }
  acceptSuggestion(tripID: string, id: string) { return this.client.request<EditResult>("suggestion.accept", { tripID, id }); }
  dismissSuggestion(tripID: string, id: string) { return this.client.request<EditResult>("suggestion.dismiss", { tripID, id }); }
  acceptAllSuggestions(tripID: string, day?: string) { return this.client.request<EditResult>("suggestions.acceptAll", { tripID, ...(day ? { day } : {}) }); }
  /** journal.realign: 사진 묶음 처음대로 되돌리기 (글은 남김); journal.restorePoints / journal.restore: 원래대로 복원. */
  journalRealign(p: { tripID: string; day: string; expectedRevisionID?: string }) { return this.client.request<JournalChange>("journal.realign", p); }
  journalRestorePoints(tripID: string, day: string) { return this.client.request<{ currentRevisionID: string; points: { revisionID: string; role: "first" | "beforeSession" | "saved"; title?: string; timeText: string; origin?: string }[] }>("journal.restorePoints", { tripID, day }); }
  journalRestore(p: { tripID: string; day: string; revisionID: string; expectedRevisionID?: string }) { return this.client.request<JournalChange>("journal.restore", p); }
  /** network.import: 도로·선로·항로 자료 (OSM XML) 보관. */
  importNetwork(p: { path: string; origin?: "openStreetMap" | "other"; attribution?: string; license?: string; includeTransportWays?: boolean }) { return this.client.request<{ id: string; title: string; nodeCount: number; wayCount: number; warnings: string[]; status: string }>("network.import", p); }
  /** air.stops: airport pins and the flights that left or reached them (the Mac's 공항 정류장). */
  airStops(tripID: string, day?: string) { return this.client.request<{ stops: { id: string; name: string; iata?: string; latitude: number; longitude: number; visits: { legID: string; from: string; to: string; departing: boolean; time: string; localTime: string; observationCount: number; conflicting: boolean }[] }[] }>("air.stops", { tripID, ...(day ? { day } : {}) }); }
  /** photo.hide: 사진 숨기기 / 숨김 풀기; edit.undo takes it back. */
  /** hop.endTarget: what 출발/도착 위치 바꾸기 starts from: the end's photo and place, where a place search centres, and whether the name can be typed. */
  /** network.prepareExtent (ArchiveStore.prepareAllNetworkCoverage): the coverage stored road data needs before routes are looked for in it; one dataset, or every one that still needs it. */
  prepareNetworkExtent(datasetID?: string) { return this.client.request<{ prepared: number; failed: number; pending: number }>("network.prepareExtent", datasetID ? { datasetID } : {}); }
  hopEndTarget(p: { tripID: string; side: "start" | "end"; rowKey: string; start: string; end: string; leaving?: string[]; arriving?: string[]; name?: string }) {
    return this.client.request<{ photoID?: string; latitude?: number; longitude?: number; otherLatitude?: number; otherLongitude?: number; searchLatitude?: number; searchLongitude?: number; canRename: boolean }>("hop.endTarget", p);
  }
  /** hop.endChange: 출발/도착 위치 바꾸기 (ArchiveStore.changeHopEnd). Either a found place or a typed name. */
  hopEndChange(p: { tripID: string; side: "start" | "end"; rowKey: string; start: string; end: string; leaving?: string[]; arriving?: string[]; name?: string;
    place?: { latitude: number; longitude: number; name?: string; kind?: string; source?: string }; text?: string }) { return this.client.request<EditResult>("hop.endChange", p); }
  moveToDay(tripID: string, photoIDs: string[], day: string) { return this.client.request<EditResult>("photo.moveToDay", { tripID, photoIDs, day }); }
  returnToCaptureDay(tripID: string, photoIDs: string[]) { return this.client.request<EditResult>("photo.returnToCaptureDay", { tripID, photoIDs }); }
  hidePhotos(tripID: string, photoIDs: string[], hidden: boolean) { return this.client.request<EditResult>("photo.hide", { tripID, photoIDs, hidden }); }
  /** trip.setTray: 임시 보관함에 넣기 (held) or 그대로 되돌리기; edit.undo takes it back. */
  setTray(tripID: string, photoIDs: string[], held: boolean) { return this.client.request<EditResult>("trip.setTray", { tripID, photoIDs, held }); }
  /** itinerary.gaps: where the photos can be let go (일정에서 옮기기); itinerary.land lets them go at one gap, one undo step. */
  itineraryGaps(p: { tripID: string; day: string; photoIDs: string[] }) { return this.client.request<LandingGaps>("itinerary.gaps", p); }
  itineraryLand(p: { tripID: string; day: string; photoIDs: string[]; gapID: string; expectedRevisionID?: string }) { return this.client.request<EditResult>("itinerary.land", p); }
  /** gap.photos: what a gap of the itinerary offers to put in: photos taken out of the trip and library photos of its time. */
  gapPhotos(p: { tripID: string; day: string; beforePhotoID?: string; afterPhotoID?: string }) {
    return this.client.request<{ photos: GapPhoto[] }>("gap.photos", p);
  }
  /** trip.addPhotos: put photos in the trip (a photo taken out comes back). */
  addPhotosToTrip(tripID: string, photoIDs: string[]) { return this.client.request<EditResult>("trip.addPhotos", { tripID, photoIDs }); }
  /** trip.removePhotos: 여행에서 빼기; edit.undo puts them back. */
  removePhotosFromTrip(tripID: string, photoIDs: string[]) { return this.client.request<EditResult>("trip.removePhotos", { tripID, photoIDs }); }
  /** hop.revert: 자동 경로로 되돌리기, what the owner drew, pinned or staged on the move handed back. */
  revertHop(params: { tripID: string; movementID: string; requestID?: string; start?: string; end?: string }) { return this.client.request<EditResult>("hop.revert", params); }
  /** route.draft: a drawing between two photos, over a hop's move, or a saved route opened again. */
  routeDraft(params: { tripID: string; startPhotoID?: string; endPhotoID?: string; movementID?: string; routeID?: string }) {
    return this.client.request<RouteDraft>("route.draft", params);
  }
  /** route.leg: one leg from a point to the next ([lat, lon]) along the roads, or straight ("Unknown"). */
  routeLeg(tripID: string, from: [number, number], to: [number, number], mode: DrawMode) {
    return this.client.request<{ leg: unknown; coordinates: [number, number][] }>("route.leg", { tripID, from, to, mode });
  }
  /** route.save: the drawing, its points start to end and the legs as route.leg gave them. */
  saveRoute(params: { tripID: string; startPhotoID: string; endPhotoID: string; waypoints: [number, number][]; legs: unknown[]; routeID?: string; dayKey?: string }) {
    return this.client.request<EditResult>("route.save", params);
  }
  /** route.erase: 경로 지우기, the route's time back to the automatic lines. */
  eraseRoute(routeID: string) { return this.client.request<EditResult>("route.erase", { routeID }); }
  /** edit.undo: takes an edit back; its answer's token is the redo. */
  undoEdit(token: string) { return this.client.request<EditResult>("edit.undo", { token }); }
  /** sources.relink: 사진 폴더 다시 연결 to a folder at a new place; the files are matched by their saved hashes. */
  relinkSource(sourceID: string, path: string) { return this.client.request<{ status: string; matched: number }>("sources.relink", { sourceID, path }); }
  rescanSource(sourceID: string) { return this.client.request<{ jobID: string }>("sources.rescan", { sourceID }); }
  cancelJob(jobID: string) { return this.client.request<{ closed: boolean }>("job.cancel", { jobID }); }
  tripRemoval(tripID: string) { return this.client.request<Removal>("trip.removal", { tripID }); }
  sourceRemoval(sourceID: string) { return this.client.request<Removal>("sources.removal", { sourceID }); }
  removeSource(sourceID: string) { return this.client.request<{ deleted: boolean; status?: string; analyzesTrip?: string | boolean }>("sources.remove", { sourceID }); }
  /** 새 사진 자동 추가 (sources.watch*): the folder's state, its label for the sidebar row. */
  watchStatus() { return this.client.request<{ statuses: WatchStatus[] }>("sources.watchStatus", {}); }
  /** 마지막 확인 결과 보기: the folder watch's last report, as an import's report. */
  /** route.followMissing (ArchiveStore.followMissingOwnerRoads): called after trip.open; a job finds the roads of saved moves that have none. */
  /** Jobs the app starts on its own after opening a trip: their end redraws the lines, it does not read the trip again. */
  readonly quietJobs = new Set<string>();
  followMissingRoads(tripID: string) {
    return this.client.request<{ jobID?: string }>("route.followMissing", { tripID }).then((r) => { if (r?.jobID) this.quietJobs.add(r.jobID); return r; });
  }
  watchReport(sourceID: string) { return this.client.request<ImportReport>("sources.watchReport", { sourceID }); }
  setWatch(sourceID: string, enabled: boolean) { return this.client.request<{ statuses: WatchStatus[] }>("sources.watch", { sourceID, enabled }); }
  onWatchChanged(listener: (s: WatchStatus) => void) { return this.client.on("sources.watchChanged", listener); }
  onPhotosArrived(listener: (a: { sourceID: string; added: number; summary?: string; joinedTripID?: string; status?: string }) => void) { return this.client.on("photos.arrived", listener); }
  /** 간판 글자로 장소 제안: nothing is placed before signs.accept. */
  signSuggestions(tripID: string) { return this.client.request<{ suggestions: SignSuggestion[] }>("signs.suggestions", { tripID }); }
  acceptSign(tripID: string, photoID: string, wholeBlock?: boolean) { return this.client.request<EditResult>("signs.accept", { tripID, photoID, ...(wholeBlock ? { wholeBlock } : {}) }); }
  dismissSign(tripID: string, photoID: string) { return this.client.request<EditResult>("signs.dismiss", { tripID, photoID }); }
  /** 랜드마크 방문 질문: the visits a trip's photos suggest, and 맞아요 / 여기가 아니에요 / 대신 …. */
  landmarkVisits(tripID: string) { return this.client.request<{ visits: LandmarkVisit[] }>("landmark.visits", { tripID }); }
  answerLandmark(tripID: string, visitID: string, decision: "confirmed" | "rejected" | "chose", alternativeKey?: string) {
    return this.client.request<EditResult>("landmark.answer", { tripID, visitID, decision, ...(alternativeKey ? { alternativeKey } : {}) });
  }
  /** 이날 타지 않은 이동 수단: toggles that keep a mode out of the day's route guesses. */
  dayModes(tripID: string, day: string) { return this.client.request<{ editable: boolean; choices: { mode: string; title: string; unused: boolean; wholeTrip: boolean; help: string }[] }>("day.modes", { tripID, day }); }
  setUnusedMode(tripID: string, day: string, mode: string, unused: boolean) { return this.client.request<EditResult>("day.setUnusedMode", { tripID, day, mode, unused }); }
  onJobProgress(listener: (p: JobProgress) => void) { return this.client.on("job.progress", listener); }
  roadDatasets() { return this.client.request<RoadDataset[] | { datasets: RoadDataset[] }>("roadFile.datasets").then((r) => (Array.isArray(r) ? r : r.datasets ?? [])); }
  roadChoices(tripID: string) { return this.client.request<RoadChoice[] | { choices: RoadChoice[] }>("roadFile.choices", { tripID }).then((r) => (Array.isArray(r) ? r : r.choices ?? [])); }
  setRoadChoices(tripID: string, choices: RoadChoice[]) { return this.client.request<unknown>("roadFile.setChoices", { tripID, choices }); }
  roadLegs(tripID: string, day?: string) { return this.client.request<RoadLegsResult>("roadFile.legs", { tripID, ...(day ? { day } : {}) }); }
  journalGroups(tripID: string, opts: { day?: string; photoIDs?: string[] } = {}) { return this.client.request<{ tripID: string; groups: NotebookGroup[] }>("journal.groups", { tripID, ...opts }); }
  clockDoubts(tripID: string) { return this.client.request<{ doubts: ClockDoubt[] }>("clock.doubts", { tripID }).then((r) => r.doubts ?? []); }
  answerClockDoubt(tripID: string, camera: string, dismissed: boolean) { return this.client.request<{ doubts: ClockDoubt[] }>("clock.answerDoubt", { tripID, camera, dismissed }).then((r) => r.doubts ?? []); }
  journalAttach(p: { files?: string[]; blobs?: { base64: string; ext: string; name?: string }[] }) { return this.client.request<{ markdown: string[]; errors: string[] }>("journal.attach", p); }
  journalAttachment(id: string) { return this.client.request<{ id: string; path?: string | null }>("journal.attachment", { id }).then((r) => r.path ?? null); }
  scenesStatus() { return this.client.request<ScenesStatus>("scenes.status"); }
  scenesSetIdle(on: boolean) { return this.client.request<ScenesStatus>("scenes.setIdle", { on }); }
  scenesPause() { return this.client.request<ScenesStatus>("scenes.pause"); }
  scenesResume() { return this.client.request<ScenesStatus>("scenes.resume"); }
  onScenesActivity(listener: (a: ScenesActivity) => void) { return this.client.on("scenes.activity", listener); }
  onJobDone(listener: (d: JobDone) => void) { return this.client.on("job.done", listener); }
  photoInfo(photoID: string, tripID?: string) { return this.client.request<PhotoInfo>("photo.info", tripID ? { photoID, tripID } : { photoID }); }
  mapSettings() { return this.client.request<unknown>("settings.maps").then(normalizeMaps); }
  setMapSettings(p: { fetchesFromInternet?: boolean; storePath?: string }) {
    return this.client.request<unknown>("settings.setMaps", { ...(p.fetchesFromInternet !== undefined ? { fetchesFromInternet: p.fetchesFromInternet } : {}), ...(p.storePath !== undefined ? { offlineStorePath: p.storePath } : {}) }).then(normalizeMaps);
  }
  deleteAutomaticAreas() { return this.client.request<unknown>("settings.deleteAutomaticAreas").then(normalizeMaps); }
  clearRouteCache() { return this.client.request<unknown>("settings.clearRouteCache").then(normalizeMaps); }
  /** settings.models: the 사진 읽기 모델 choice and the models Ollama has; unanswered = photos whose reading got no answer. */
  models() { return this.client.request<{ chosen?: string | null; defaultModel: string; installed: string[] | null; notice?: string | null; unanswered: number }>("settings.models"); }
  setModel(model: string) { return this.client.request<unknown>("settings.setModel", { model }); }
  rereadScenes() { return this.client.request<{ cleared: number }>("settings.rereadScenes"); }
  // Each saves at once and answers the record's new revision. Errors: "changed" (written in since
  // expectedRevisionID), "readOnly" (a trip looked back at), "unsupported" (removing an owner photo block).
  journalInsert(p: { tripID: string; day: string; beforePhotoID?: string; title?: string; text: string; expectedRevisionID?: string }) {
    return this.client.request<JournalChange>("journal.insert", p);
  }
  journalSetText(p: { tripID: string; day: string; cellID: string; title?: string; text: string; expectedRevisionID?: string }) {
    return this.client.request<JournalChange>("journal.setText", p);
  }
  journalMove(p: { tripID: string; day: string; cellID: string; by?: number; beforePhotoID?: string; toEnd?: boolean; expectedRevisionID?: string }) {
    return this.client.request<JournalChange>("journal.move", p);
  }
  journalRemove(p: { tripID: string; day: string; cellID: string; expectedRevisionID?: string }) {
    return this.client.request<JournalChange>("journal.remove", p);
  }
  /** 연결한 장소·랜드마크: the named places' pins for the day map (day) or the whole-trip map (includedDays). */
  mapPlaces(p: { tripID: string; day?: string; includedDays?: string[]; until?: number }) {
    return this.client.request<{ pins: { title: string; coordinates: [number, number]; photoCount: number;
      visits: { id: string; title: string; basis?: string; photoIDs: string[]; start: string; end: string; context?: MapVisitContext }[] }[];
      /** Places that are not photos: a 위치 the owner put in ("stop:<id>") or a landmark they confirmed ("landmark:<id>"). */
      marks?: { id: string; title: string; coordinates: [number, number]; time: string; symbol: string }[] }>("map.places", p);
  }
  /** 촬영 시간대 후보: compared on demand (can take a second). */
  timeZoneCandidates(photoID: string, tripID?: string) {
    return this.client.request<{ candidates: TimeZoneCandidate[]; notice?: string }>("photo.timeZoneCandidates", tripID ? { photoID, tripID } : { photoID });
  }
  /** 이 후보로 미리보기 / the camera clock's zone chosen (the core's clock-zone call, asked of the core thread). */
  /** photo.clockZones: the 카메라 시계의 시간대 choices; available false when the time was typed or estimated. */
  clockZones(photoID: string, tripID?: string) {
    return this.client.request<{ available: boolean; current?: string | null; embeddedLabel?: string; likely: { id: string; name: string }[]; others: { id: string; name: string }[] }>("photo.clockZones", tripID ? { photoID, tripID } : { photoID });
  }
  setClockZone(p: { photoID: string; timeZoneID: string | null; repeatedTime?: "earlier" | "later"; tripID?: string }) {
    return this.client.request<EditResult>("photo.setClockZone", p);
  }
  /** 사진 속 장소: the buildings or places the owner recorded as visible in the photo; line is the Mac's "사진 속 장소: A, B". */
  photoSubjects(photoID: string) { return this.client.request<PhotoSubjects>("photo.subjects", { photoID }); }
  recordPhotoSubject(photoID: string, name: string) { return this.client.request<PhotoSubjects>("photo.recordSubject", { photoID, name }); }
  removePhotoSubject(photoID: string, subjectID: string) { return this.client.request<PhotoSubjects>("photo.removeSubject", { photoID, subjectID }); }
  /** The reason a subject was recorded ("피사체로 기록한 근거 · model"), for subjects that carry a review. */
  photoSubjectReview(photoID: string, subjectID: string) { return this.client.request<{ detail: string }>("photo.subjectReview", { photoID, subjectID }); }
  /** The 묶음 items of a photo's options (empty for a past version or a photo moved in from another day). */
  runOptions(p: { tripID: string; day: string; photoID: string; picked?: string[] }) { return this.client.request<{ items: RunOption[] }>("journal.runOptions", p); }
  /** What the 새 묶음 bar says when the day would refuse these photos as one block. */
  runRefusal(p: { tripID: string; day: string; firstPhotoID: string; lastPhotoID: string }) { return this.client.request<{ refusal?: string }>("journal.runRefusal", p); }
  makeRun(p: { tripID: string; day: string; firstPhotoID: string; lastPhotoID: string; expectedRevisionID?: string }) { return this.client.request<JournalChange>("journal.makeRun", p); }
  mergeRun(p: { tripID: string; day: string; photoID: string; expectedRevisionID?: string }) { return this.client.request<JournalChange>("journal.mergeRun", p); }
  setRunCover(p: { tripID: string; day: string; cellID: string; photoID: string; expectedRevisionID?: string }) { return this.client.request<JournalChange>("journal.setCover", p); }
  unmakeRun(p: { tripID: string; day: string; cellID: string; expectedRevisionID?: string }) { return this.client.request<JournalChange>("journal.unmakeRun", p); }
  /** A follow-up question's answer; accepting answers an undo token. */
  answerFollowUp(followUpID: string, accept: boolean) { return this.client.request<{ undoToken?: string }>("edit.answer", { followUpID, accept }); }
  bookComposition(tripID: string, day?: string) { return this.client.request<BookComposition>("book.composition", { tripID, day }); }
  saveBookComposition(p: BookSettings & { tripID: string; expectedRevisionID?: string }) { return this.client.request<{ revisionID: string }>("book.saveComposition", p); }
  renderBook(p: BookSettings & { tripID: string }) { return this.client.request<{ jobID: string }>("book.render", p); }
  saveBookPDF(p: { pdfPath: string; to: string }) { return this.client.request<{ saved: boolean; status: string }>("book.savePDF", p); }
  closeLibrary() { return this.client.request<{ closed: boolean }>("library.close"); }
  listTrips(refresh = false) { return this.client.request<TripSummary[]>("trips.list", refresh ? { refresh: true } : undefined); }
  /** `deferLines`: rail, ship and flight lines and the estimated places are drawn behind the answer; `trip.linesReady` says when. */
  openTrip(tripID: string, deferLines = false) { return this.client.request<TripResult>("trip.open", deferLines ? { tripID, deferLines: true } : { tripID }); }
  /** The trip as the core holds it now: read again only when an edit or a job let go of it, and then once for every call that waits. */
  currentTrip(tripID: string) { return this.client.request<TripResult>("trip.open", { tripID, current: true }); }
  tripMap(tripID: string, day?: string) {
    return this.client.request<MapCollection>("trip.map", day ? { tripID, day } : { tripID });
  }
  /** map.photoGroups: the core keeps the camera steps and grid cells per trip and day, so only the camera goes. */
  async photoGroups(p: { tripID: string; day?: string; viewport: MapViewport }) {
    const { latitude, longitude, latitudeSpan, longitudeSpan, width, height } = p.viewport;
    const result = await this.client.request<{ groups: (PhotoGroup & { coordinates?: [number, number]; title?: string })[] }>("map.photoGroups",
      { tripID: p.tripID, ...(p.day ? { day: p.day } : {}), viewport: { latitude, longitude, latitudeSpan, longitudeSpan, width, height } });
    return result.groups.map((g): PhotoGroup => ({ ...g,
      longitude: g.coordinates?.[0] ?? g.longitude, latitude: g.coordinates?.[1] ?? g.latitude, place: g.place ?? g.title }));
  }
  /** map.setBundleShape: one undo step; the bundle's id changes at the first change, so read map.photoGroups again. */
  setBundleShape(p: { tripID: string; day: string; bundleID: string; choice: "gather" | "spread" | "app"; expectedRevisionID?: string }) {
    return this.client.request<JournalChange>("map.setBundleShape", p);
  }
  /** 사진 장면 읽기 (this PC's Ollama). */
  /** hop.setMode: the mode the owner chose for a move (TravelMode raw value), 기타 with a name, or none for 모름으로 두기. */
  setHopMode(params: { tripID: string; movementID: string; mode?: HopModeRaw; name?: string; reverting?: boolean }) {
    return this.client.request<HopModeResult>("hop.setMode", params);
  }
  localAI() { return this.client.request<LocalAI>("settings.localAI"); }
  setLocalAI(sceneReading: boolean) { return this.client.request<LocalAI>("settings.setLocalAI", { sceneReading }); }
  /** The map's place search: the text as typed, near the map's view and the trip. */
  searchPlaces(p: { text: string; tripID?: string; viewport?: { latitude: number; longitude: number; latitudeSpan: number; longitudeSpan: number } }) {
    return this.client.request<PlacesResult>("places.search", p);
  }
  photoThumbs(photoIDs: string[], size = 320) { return this.client.request<{ thumbs: Array<{ photoID: string; path?: string | null }> }>("photo.thumbs", { photoIDs, size }); }
  dayPhotos(tripID: string, day: string) { return this.client.request<DayPhotosResult>("day.photos", { tripID, day }); }
  dayItinerary(tripID: string, day: string) {
    return this.client.request<DayItineraryResult>("day.itinerary", { tripID, day }).then(normalizeHopModes);
  }
  photoPreview(photoID: string, maxPixelSize = 2048) {
    return this.client.request<PreviewResult>("photo.preview", { photoID, maxPixelSize });
  }
}

const MODE_WORDS: Record<string, string> = {
  walking: "walking", "road vehicle": "road", road: "road", cycling: "cycling", "rail / transit": "rail", rail: "rail",
  flight: "flight", ferry: "ferry", unknown: "unknown",
};
const modeWord = (raw?: string | null) => (raw ? MODE_WORDS[raw.toLowerCase()] ?? raw.toLowerCase() : undefined);

/** The core names a hop's mode as its raw value ("Road vehicle") and `chosen` as a flag; the screens read
 * the short word ("road") and the saved word. Older shapes pass through unchanged. */
function normalizeHopModes(result: DayItineraryResult): DayItineraryResult {
  (globalThis as { __trailbackItinerary?: DayItineraryResult }).__trailbackItinerary = result; // read by the e2e checks
  for (const entry of result.entries ?? []) {
    const hop = entry.hop;
    if (!hop) continue;
    const flag = hop.chosen as unknown;
    hop.mode = modeWord(hop.mode);
    hop.shownMode = modeWord(hop.shownMode);
    hop.chosen = flag === true ? hop.mode : flag === false ? undefined : modeWord(hop.chosen);
  }
  return result;
}

export { CoreError };

/** The core's settings.maps answer, in the shape the settings screen reads (older and newer field names both). */
function normalizeMaps(raw: unknown): MapSettings & { status?: string } {
  const r = raw as Record<string, any>;
  const bytes = r.routeCacheBytes ?? r.cacheBytes ?? 0;
  return {
    offlineSummary: r.offlineSummary ?? "", placeSummary: r.placeSummary ?? "",
    stores: r.offlineStores ?? r.stores, storePath: r.offlineStorePath ?? r.storePath ?? "",
    fetchesFromInternet: !!r.fetchesFromInternet,
    automaticLine: r.automatic?.line ?? r.automaticLine, importedLine: r.imported?.line ?? r.importedLine,
    areas: (r.areas ?? []).map((a: any) => ({ id: a.id, title: a.title, detail: a.detail ?? [a.size, a.isAutomatic ? "자동으로 받음" : "직접 가져옴"].filter(Boolean).join(" · ") })),
    emptyText: r.emptyText, note: r.note ?? "", cacheText: r.routeCacheSize ?? r.cacheText ?? "", cacheBytes: bytes,
    status: r.message ?? r.status,
  };
}

#!/usr/bin/env node
// A stand-in for trailbackd while the real core does not yet build on Windows: the same JSON-RPC lines
// on stdin/stdout, answered from a made-up two-trip library. Only for working on the screen.
import { createInterface } from "node:readline";
import { copyFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const DAY = 86_400_000;
const methods = ["hello", "library.open", "library.create", "library.close", "library.summary", "photos.days", "trips.list", "trip.open", "trip.map",
  "day.photos", "day.itinerary", "photo.preview", "trip.draft", "trip.periodPhotos", "trip.save", "trip.delete", "sources.add", "sources.rescan", "sources.remove", "job.cancel", "photo.info", "settings.maps", "settings.setMaps", "settings.deleteAutomaticAreas", "settings.clearRouteCache", "trip.removal", "sources.removal", "journal.insert", "journal.setText", "journal.move", "journal.remove", "book.composition", "book.saveComposition", "book.render", "book.savePDF", "map.photoGroups", "trip.analyze", "places.search", "settings.localAI", "settings.setLocalAI", "hop.setMode", "sources.relink", "photo.setTime", "edit.undo", "photo.setPlaces", "trip.removePhotos", "trip.setTray", "photo.hide", "photo.choosePlacement", "route.draft", "route.leg", "route.save", "route.erase", "maps.estimate", "maps.fetch", "files.panel", "evidence.import", "trip.export", "trip.import", "library.backup", "journal.runOptions", "journal.runRefusal", "journal.makeRun", "journal.mergeRun", "journal.setCover", "journal.unmakeRun", "edit.answer", "map.places", "photo.subjects", "photo.recordSubject", "photo.removeSubject", "photo.subjectReview", "photo.timeZoneCandidates", "photo.setClockZone", "photo.clockZones", "landmark.visits", "landmark.answer", "day.modes", "day.setUnusedMode", "signs.suggestions", "signs.accept", "signs.dismiss", "sources.watch", "sources.watchStatus", "suggestions.list", "suggestion.accept", "suggestion.dismiss", "suggestions.acceptAll", "ai.state", "ai.readPhoto", "ai.review", "ai.cancelQueued", "placeStop.save", "placeStop.remove", "settings.models", "settings.setModel", "settings.rereadScenes", "journal.attach", "journal.attachment", "clock.doubts", "clock.answerDoubt", "journal.groups", "roadFile.datasets", "roadFile.choices", "roadFile.setChoices", "roadFile.legs", "scenes.status", "scenes.setIdle", "scenes.pause", "scenes.resume"];
let aiReviewed = ""; let modelChoice = ""; let unanswered = 7; const modesState = {}; let signsOpen = true; const watching = new Set();
const palette = ["#2f6fd6", "#c2418f", "#0a8f7a", "#b4561d", "#7a52c7", "#c23a3a", "#2c86a8"];
const dark = ["#7aa6ff", "#f08ac4", "#5ed6bf", "#f0a070", "#b799ff", "#ff8a8a", "#7fd0f0"];

function seeded(seed) { let s = seed; return () => (s = (s * 16807) % 2147483647) / 2147483647; }

function makeTrip(id, title, startISO, days, origin, zone) {
  const rand = seeded(id.charCodeAt(0) * 97 + days);
  const start = Date.parse(startISO);
  const dayList = [];
  const lines = [];
  const photos = [];
  let [lon, lat] = origin;
  for (let n = 1; n <= days; n++) {
    const dayStart = start + (n - 1) * DAY;
    const date = new Date(dayStart + 9 * 3600_000).toISOString().slice(0, 10);
    const dayID = date;
    const count = n === 3 && days > 4 ? 0 : 6 + Math.floor(rand() * 10);
    const dayPhotos = [];
    let t = dayStart + 9 * 3600_000 - 9 * 3600_000 + 8 * 3600_000;
    for (let i = 0; i < count; i++) {
      lon += (rand() - 0.4) * 0.02; lat += (rand() - 0.5) * 0.015;
      t += (12 + rand() * 28) * 60_000;
      const photoID = `${id.slice(0, 8)}-0000-4000-8000-${String(n).padStart(4, "0")}${String(i).padStart(8, "0")}`;
      const placement = i % 5 === 3 ? "estimated" : "recorded";
      dayPhotos.push({ photoID, time: new Date(t).toISOString(), lon, lat, placement });
    }
    photos.push(...dayPhotos.map((p) => ({ ...p, day: dayID })));
    for (let i = 1; i < dayPhotos.length; i++) {
      const a = dayPhotos[i - 1], b = dayPhotos[i];
      const style = i % 4 === 0 ? "unknown" : i % 3 === 0 ? "observed" : "inferred";
      const mid = [(a.lon + b.lon) / 2 + (rand() - 0.5) * 0.004, (a.lat + b.lat) / 2 + (rand() - 0.5) * 0.004];
      lines.push({ id: `${dayID}-${i}`, day: n, style, mode: style === "unknown" ? undefined : i % 2 ? "walking" : "road",
        start: a.time, end: b.time, coords: style === "unknown" ? [[a.lon, a.lat], [b.lon, b.lat]] : [[a.lon, a.lat], mid, [b.lon, b.lat]] });
    }
    dayList.push({ id: dayID, number: n, date, timeZoneID: zone, start: new Date(dayStart).toISOString(),
      end: new Date(dayStart + DAY).toISOString(), photoCount: count, journal: n === 2,
      color: { light: palette[(n - 1) % palette.length], dark: dark[(n - 1) % dark.length], satellite: dark[(n - 1) % dark.length] } });
  }
  // One flight home on the last day.
  const last = photos[photos.length - 1];
  if (last) {
    const curve = [];
    for (let i = 0; i <= 32; i++) { const f = i / 32; curve.push([last.lon + (126.45 - last.lon) * f, last.lat + (37.46 - last.lat) * f + Math.sin(Math.PI * f) * 3]); }
    lines.push({ id: "flight-home", day: days, style: "flight", mode: "flight", start: last.time, end: last.time, coords: curve });
  }
  return { id, title, start: new Date(start).toISOString(), end: new Date(start + days * DAY - 60_000).toISOString(), zone, days: dayList, lines, photos };
}

/** edit.undo: what each token takes back. */
const edits = new Map();
/** hop.setMode: each move's saved choices, oldest first. */
const hopModes = new Map();
const WORD = { "Walking": "walking", "Road vehicle": "road", "Cycling": "cycling", "Rail / transit": "rail", "Flight": "flight", "Ferry": "ferry" };
const TITLE = { "Walking": "걷기", "Road vehicle": "차량", "Cycling": "자전거", "Rail / transit": "기차·지하철", "Flight": "비행기", "Ferry": "배" };
const trips = [
  makeTrip("6f1c2a3e-1111-4a1a-9c1c-111111111111", "교토 가을", "2025-11-01T15:00:00Z", 5, [135.7681, 35.0116], "Asia/Tokyo"),
  makeTrip("8a2d3b4f-2222-4b2b-8d2d-222222222222", "리스본", "2024-05-09T23:00:00Z", 7, [-9.1393, 38.7223], "Europe/Lisbon"),
];

let library = null;
const sources = [
  { id: "a1b2c3d4-0000-4000-8000-00000000000a", name: "사진 보관", path: "C:\\Users\\x\\Pictures\\MockPhotos", isAvailable: true },
  { id: "a1b2c3d4-0000-4000-8000-00000000000b", name: "외장 디스크", path: "Z:\\MockCamera", isAvailable: false },
];
const originalSources = [...sources];
const removedSources = new Set();
const allPhotos = () => everyPhoto().filter((p) => !removedSources.has(p.sourceID));
const everyPhoto = () => trips.flatMap((t) => t.photos.map((p, i) => ({ ...p, tripID: t.id, zone: t.zone,
  sourceID: originalSources[i % 7 === 6 ? 1 : 0].id, filename: `IMG_${String(1000 + i)}.HEIC` })));
const civil = (iso, zone) => new Date(iso).toLocaleDateString("en-CA", { timeZone: zone });
const dayTitle = (key) => {
  const [y, m, d] = key.split("-").map(Number);
  const w = new Date(Date.UTC(y, m - 1, d)).toLocaleDateString("ko-KR", { weekday: "long", timeZone: "UTC" });
  return `${y}년 ${m}월 ${d}일 ${w}`;
};
const photoShape = (p) => ({ photoID: p.photoID, filename: p.filename, relativePath: `2025/${p.filename}`,
  localTimestamp: `${civil(p.time, p.zone)} ${local(p.time, p.zone)}`, timeBasis: p.placement === "estimated" ? "inferred" : "recorded",
  timeNote: p.placement === "estimated" ? "추정 시각" : undefined,
  missing: sources.find((s) => s.id === p.sourceID)?.isAvailable === false, changed: false, companionCount: 0, duplicateCount: 0, tripID: p.tripID });
function dayGroups(list) {
  const days = new Map();
  for (const p of list) { const k = civil(p.time, p.zone); if (!days.has(k)) days.set(k, []); days.get(k).push(p); }
  return [...days.entries()].sort((a, b) => b[0].localeCompare(a[0]))
    .map(([id, ps]) => ({ id, title: dayTitle(id), photoCount: ps.length, photos: ps.map(photoShape) }));
}
const summary = (t) => ({ id: t.id, title: t.title, start: t.start, end: t.end, timeZoneID: t.zone, photoCount: t.photos.length });
const fail = (code, kind, message) => { const e = new Error(message); e.rpc = { code, message, data: { kind } }; throw e; };
const trip = (id) => trips.find((t) => t.id === id) ?? fail(-32000, "notFound", `The trip ${id} was not found.`);
const need = () => library ?? fail(-32000, "noLibrary", "No library is open. Call library.open first.");
const local = (iso, zone) => new Date(iso).toLocaleTimeString("en-GB", { timeZone: zone, hour: "2-digit", minute: "2-digit", hour12: false });

function lineFeature(l) {
  const properties = { kind: "line", id: l.id, style: l.style, start: l.start, end: l.end, day: l.day };
  if (l.mode) properties.mode = l.mode;
  return { type: "Feature", geometry: { type: "LineString", coordinates: l.coords }, properties };
}
function photoFeature(p) {
  return { type: "Feature", geometry: { type: "Point", coordinates: [p.lon, p.lat] },
    properties: { kind: "photo", photoID: p.photoID, time: p.time, locationBasis: p.placement === "recorded" ? "embedded" : "unknown", placement: p.placement } };
}

const clockMock = { dismissed: false };
const roadMock = { choices: [] };
const scenesMock = { on: false, paused: false };
const handlers = {
  hello: () => ({ protocol: 1, core: "mock-trailbackd 0.1", methods, timeZonesLoaded: true, airportsLoaded: true }),
  "library.open": ({ path }) => {
    library = path;
    return { libraryID: "00000000-0000-4000-8000-000000000001", title: path.split(/[\\/]/).filter(Boolean).pop()?.replace(/\.trailback$/, "") ?? "Library",
      path, formatVersion: 1, photoCount: trips.reduce((n, t) => n + t.photos.length, 0), unreadableRecordCount: 0, trips: trips.map(summary) };
  },
  "library.create": ({ path, title }) => {
    library = path;
    return { libraryID: "00000000-0000-4000-8000-000000000002", title: title ?? "Travel Archive", path, formatVersion: 1, photoCount: 0, unreadableRecordCount: 0, trips: [] };
  },
  "library.summary": () => {
    need(); const ps = allPhotos();
    return { title: library.split(/[\\/]/).filter(Boolean).pop()?.replace(/\.trailback$/, ""), line: `사진 ${ps.length}장`, help: `파일 ${ps.length}개`, photoCount: ps.length, changedPhotoCount: 0,
      unavailablePhotoCount: ps.filter((p) => sources.find((s) => s.id === p.sourceID)?.isAvailable === false).length,
      sources: sources.map((s) => ({ ...s, photoCount: ps.filter((p) => p.sourceID === s.id).length })) };
  },
  "photos.days": ({ sourceID, search, photoIDs, month, day }) => {
    need();
    let ps = allPhotos();
    const dayOf = (p) => (p.time ? civil(p.time, "Asia/Seoul") : "undated");
    if (day) ps = ps.filter((p) => dayOf(p) === day);
    else if (month) ps = ps.filter((p) => dayOf(p).startsWith(month));
    if (photoIDs) ps = ps.filter((p) => photoIDs.includes(p.photoID));
    if (sourceID) ps = ps.filter((p) => p.sourceID === sourceID);
    if (search) ps = ps.filter((p) => p.filename.toLowerCase().includes(search.toLowerCase()));
    return { line: `사진 ${ps.length}장`, help: `파일 ${ps.length}개`, days: dayGroups(ps) };
  },
  "trip.draft": ({ tripID, aroundPhotoID }) => {
    need(); const t = tripID ? trip(tripID) : null;
    const zone = t?.zone ?? "Asia/Seoul";
    const around = aroundPhotoID ? allPhotos().find((p) => p.photoID === aroundPhotoID) : null;
    const start = t?.start ?? around?.time ?? new Date().toISOString(), end = t?.end ?? around?.time ?? start;
    return { existingTripID: t?.id, heading: t ? "여행 편집" : "새 여행", saveTitle: t ? "저장" : "만들기",
      title: t?.title ?? "", start, end, zone, startZone: zone, endZone: zone, localDays: true,
      startDate: civil(start, zone), endDate: civil(end, zone), periodKnown: !!(t || around),
      periodNote: "날짜는 그날 있던 곳의 시각으로 세고, 사진마다 시간대는 자동으로 읽습니다.",
      photoIDs: t ? t.photos.map((p) => p.photoID) : [], sourceIDs: [], unusedModes: t ? [] : null,
      modeChoices: [{ mode: "flight", title: "비행기" }, { mode: "rail", title: "기차" }, { mode: "ferry", title: "배" }, { mode: "road", title: "차량" }],
      evidenceSources: [{ id: "ev-1", title: "Google 타임라인", pointCount: 1240 }] };
  },
  // TripEditorPhotoSelection, roughly: the period's photos, chosen unless taken out; taps kept apart.
  "trip.periodPhotos": ({ tripID, saved, start, end, startZone, included = [], excluded = [], followsPeriod = true, toggle, clear, revert }) => {
    need();
    const ps = allPhotos().filter((p) => { const d = civil(p.time, startZone); return d >= start && d <= end; });
    const ids = ps.map((p) => p.photoID);
    const t = tripID ? trips.find((x) => x.id === tripID) : null;
    const base = new Set(t ? t.photos.map((p) => p.photoID) : saved ?? []);
    let inc = new Set(included), exc = new Set(excluded), follows = followsPeriod;
    if (revert) { inc = new Set(); exc = new Set(); follows = true; }
    if (clear) { inc = new Set(); exc = new Set(ids); follows = false; }
    if (toggle) {
      const on = (follows ? ids.includes(toggle) || base.has(toggle) : base.has(toggle) || inc.has(toggle)) && !exc.has(toggle) || inc.has(toggle);
      if (on) { inc.delete(toggle); exc.add(toggle); } else { exc.delete(toggle); inc.add(toggle); }
    }
    const chosen = ids.filter((id) => (inc.has(id) || ((follows || base.has(id)) && !exc.has(id))));
    const isChanged = inc.size > 0 || exc.size > 0;
    return { summary: `이 기간 사진 ${ps.length}장`, chosenCount: chosen.length, isChanged, chosen, photos: ps.map(photoShape),
      included: [...inc], excluded: [...exc], followsPeriod: follows };
  },
  "trip.save": ({ tripID, title, start, end, zone }) => {
    need();
    if (!title?.trim()) fail(-32000, "invalidTrip", "이름 없음");
    if (end < start) fail(-32000, "invalidTrip", "종료가 시작보다 빠름");
    const t = tripID ? trip(tripID) : null;
    if (t) { t.title = title; return summary(t); }
    const made = makeTrip(`9c3e${Math.random().toString(16).slice(2, 6)}-3333-4c3c-9e3e-333333333333`, title, `${start}T00:00:00+09:00`,
      Math.max(1, Math.round((Date.parse(end) - Date.parse(start)) / DAY) + 1), [126.978, 37.566], zone ?? "Asia/Seoul");
    trips.push(made); return summary(made);
  },
  "trip.delete": ({ tripID }) => {
    need(); const i = trips.findIndex((t) => t.id === tripID);
    const title = trips[i]?.title;
    if (i >= 0) trips.splice(i, 1);
    return { deleted: i >= 0, status: `‘${title}’ 여행을 삭제했습니다. 보관함 사본은 14일 동안 보관합니다.` };
  },
  "library.close": () => { library = null; return { closed: true }; },
  "trips.list": () => { need(); return trips.map(summary); },
  "trip.open": ({ tripID }) => {
    need(); const t = trip(tripID);
    const xs = t.photos.map((p) => p.lon), ys = t.photos.map((p) => p.lat);
    return { tripID, title: t.title, timeZoneID: t.zone, hasAnalysis: true, tray: t.photos.filter((p) => p.held).map((p) => p.photoID), analysisIsStale: false,
      bounds: xs.length ? [Math.min(...xs, 126.45), Math.min(...ys, 37.46), Math.max(...xs, 126.45), Math.max(...ys, 37.46)] : null,
      subtitle: undefined, writtenDays: 1, writableDays: t.days.filter((d) => d.photoCount > 0).length,
      days: t.days, severalDaysColor: { light: "#666666", dark: "#b3b3b3", satellite: "#d1d1d1" }, warnings: [] };
  },
  "trip.map": ({ tripID, day }) => {
    need(); const t = trip(tripID);
    const d = day ? t.days.find((x) => x.id === day) ?? fail(-32000, "notFound", `The day ${day} was not found.`) : null;
    const lines = t.lines.filter((l) => !d || l.day === d.number);
    const photos = t.photos.filter((p) => !d || p.day === d.id);
    // A recorded GPX track over the first day's first photos (recorded: true, as trailbackd marks them).
    const track = photos.filter((p) => p.day === t.days[0].id).slice(0, 4);
    const recorded = track.length >= 2 ? [{ type: "Feature", geometry: { type: "LineString", coordinates: track.map((p) => [p.lon + 0.001, p.lat + 0.001]) },
      properties: { kind: "line", style: "observed", day: 1, recorded: true, start: track[0].time, end: track.at(-1).time } }] : [];
    return { type: "FeatureCollection", features: [...lines.map(lineFeature), ...recorded, ...photos.map(photoFeature)] };
  },
  // 연결한 장소·랜드마크: one pin per photo spot's name, its visits by day.
  "map.places": ({ tripID, day, includedDays }) => {
    need(); const t = trip(tripID);
    const photos = t.photos.filter((p) => (!day || p.day === day) && (!includedDays || includedDays.includes(p.day)) && p.placement !== "none");
    const names = ["기요미즈데라", "기온", "후시미 이나리", "아라시야마"];
    const pins = new Map();
    photos.forEach((p, i) => {
      const title = names[Math.floor(i / 5) % names.length];
      const pin = pins.get(title) ?? { title, coordinates: [p.lon, p.lat], photoCount: 0, visits: [] };
      pin.photoCount++;
      let visit = pin.visits.find((v) => v.day === p.day);
      if (!visit) { visit = { id: `${title}-${p.day}`, day: p.day, title, basis: "사진 위치가 이 장소 경계 안에 있습니다", photoIDs: [], start: p.time, end: p.time }; pin.visits.push(visit); }
      visit.photoIDs.push(p.photoID); visit.end = p.time;
      pins.set(title, pin);
    });
    return { pins: [...pins.values()].map((pin) => ({ ...pin, visits: pin.visits.map(({ day: _d, ...v }) => v) })) };
  },
  // RecallPhotoClustering.grid, the grid part only (no bundles or turns): a cell sized for the screen,
  // doubled until no more than 120 groups remain; each group stands at its earliest photo.
  "map.photoGroups": ({ tripID, day, viewport: v }) => {
    need(); const t = trip(tripID);
    const d = day ? t.days.find((x) => x.id === day) ?? fail(-32000, "notFound", `The day ${day} was not found.`) : null;
    const visible = t.photos.filter((p) => (!d || p.day === d.id) && p.placement !== "unreachable" && p.placement !== "none"
      && Math.abs(p.lat - v.latitude) <= v.latitudeSpan * 0.65 && Math.abs(p.lon - v.longitude) <= v.longitudeSpan * 0.65);
    const result = { tripID, day: day ?? null, groups: [] };
    for (const estimated of [false, true]) {
      const photos = visible.filter((p) => (p.placement === "estimated") === estimated);
      if (!photos.length) continue;
      const key = (p, cell) => `${Math.floor((p.lat + 90) / cell)}:${Math.floor((p.lon + 180) / cell)}`;
      const count = (cell) => new Set(photos.map((p) => key(p, cell))).size;
      const base = 2 ** Math.floor(Math.log2(Math.max(0.000001, Math.max(v.latitudeSpan * 90 / v.height, v.longitudeSpan * 110 / v.width))));
      const cellKey = `${tripID}|${day ?? ""}|${estimated}`;
      const previous = groupCells.get(cellKey);
      let cell = base;
      if (previous && previous >= base && previous <= 1024 && count(previous) <= 180 && (previous === base || count(previous / 2) > 120)) cell = previous;
      else while (cell < 1024 && count(cell) > 120) cell *= 2;
      groupCells.set(cellKey, cell);
      const buckets = new Map();
      for (const p of photos) { const k = key(p, cell); (buckets.get(k) ?? buckets.set(k, []).get(k)).push(p); }
      for (const [k, list] of buckets) {
        list.sort((a, b) => a.time.localeCompare(b.time));
        const numbers = [...new Set(list.map((p) => t.days.find((x) => x.id === p.day)?.number).filter(Boolean))].sort((a, b) => a - b);
        const dayLabel = !numbers.length ? undefined : numbers.length === 1 ? `${numbers[0]}일차`
          : numbers[numbers.length - 1] - numbers[0] === numbers.length - 1 ? `${numbers[0]}-${numbers[numbers.length - 1]}일차` : `${numbers.join("·")}일차`;
        result.groups.push({ id: `${estimated ? "estimated:" : ""}${cell}:${k}`, coordinates: [list[0].lon, list[0].lat],
          photoIDs: list.map((p) => p.photoID), estimated, day: numbers[0], dayLabel, localTime: local(list[0].time, t.zone) });
      }
    }
    result.groups.sort((a, b) => a.id.localeCompare(b.id));
    return result;
  },
  "journal.attach": ({ files = [] }) => ({ markdown: files.map((f) => `![${f.split(/[\\/]/).pop()}](journey-attachment:11111111-1111-1111-1111-111111111111.JPG)`), errors: [] }),
  "journal.attachment": ({ id }) => ({ id, path: null }),
  "clock.doubts": ({ tripID }) => { need(); const t = trip(tripID); const p = t.photos[0]; return { doubts: clockMock.dismissed || !p ? [] : [{ camera: "Canon EOS R6", dayID: p.day, photoID: p.photoID, words: "사진의 빛이 한밤중처럼 어두워 시계가 12시간쯤 어긋난 것 같습니다", photoIDs: [p.photoID] }] }; },
  "clock.answerDoubt": ({ tripID, dismissed }) => { clockMock.dismissed = !!dismissed; return handlers["clock.doubts"]({ tripID }); },
  "journal.groups": ({ tripID, photoIDs }) => {
    need(); const t = trip(tripID); const hit = t.photos.find((p) => photoIDs && photoIDs.includes(p.photoID)); if (!hit) return { tripID, groups: [] };
    const ps = t.photos.filter((p) => p.day === hit.day && p.lat != null).slice(0, 6);
    return { tripID, groups: [{ journalID: "j1", revisionID: "r1", cellID: "c1", day: ps[0].day, chapter: "1일차", title: "기요미즈데라 가는 길", cover: ps[0].photoID,
      photos: ps.map((p, i) => ({ id: p.photoID, number: i + 1, basis: "embedded", basisWords: "사진에 기록된 GPS", mapped: i < 4 })),
      points: ps.slice(0, 4).map((p, i) => ({ number: i + 1, latitude: p.lat, longitude: p.lon, photoIDs: [p.photoID] })) }] };
  },
  "roadFile.datasets": () => [{ id: "11111111-1111-1111-1111-111111111111", title: "교토 도로 (OSM)", digest: "abc", origin: "openStreetMap", attribution: "© OpenStreetMap", nodeCount: 900, wayCount: 120, warnings: [] }],
  "roadFile.choices": () => roadMock.choices,
  "roadFile.setChoices": ({ choices }) => { roadMock.choices = choices; return {}; },
  "roadFile.legs": ({ tripID, day }) => {
    need(); const t = trip(tripID); const ps = t.photos.filter((p) => p.day === day && p.lat != null);
    if (!roadMock.choices.length || ps.length < 2) return { legs: [], modeLabel: "", source: "" };
    const a = ps[0], b = ps[ps.length - 1];
    return { modeLabel: "걷기", source: "© OpenStreetMap", notice: null, legs: [{ id: "l1", source: "© OpenStreetMap", mode: "walking", partial: false, meters: 1840, start: a.time, end: b.time,
      geometry: [[a.lon, a.lat], [(a.lon + b.lon) / 2 + 0.002, (a.lat + b.lat) / 2 + 0.002], [b.lon, b.lat]],
      anchors: ps.slice(0, 3).map((p, i) => ({ id: "a" + i, time: p.time, localTime: local(p.time, t.zone), meters: 12 + i, vertex: i, photoID: p.photoID })) }] };
  },
  "scenes.status": () => ({ idleReading: scenesMock.on, sceneReading: scenesMock.on, paused: scenesMock.paused, running: scenesMock.on, activity: scenesMock.on ? "사진 8장 읽는 중" : "" }),
  "scenes.setIdle": ({ on }) => { scenesMock.on = !!on; scenesMock.paused = false; return handlers["scenes.status"](); },
  "scenes.pause": () => { scenesMock.paused = true; return handlers["scenes.status"](); },
  "scenes.resume": () => { scenesMock.paused = false; return handlers["scenes.status"](); },
  "day.photos": ({ tripID, day }) => {
    need(); const t = trip(tripID);
    // The same names photo.info and photos.days give: numbered through the whole trip.
    const photos = t.photos.filter((p) => p.day === day).map((p) => ({ photoID: p.photoID, filename: `IMG_${String(1000 + t.photos.indexOf(p))}.HEIC`,
      time: p.time, localTime: local(p.time, t.zone), latitude: p.lat, longitude: p.lon,
      locationBasis: p.placement === "recorded" ? "embedded" : "unknown", placement: p.placement, held: !!p.held }));
    // Mock: the last photo of the first day has a rough device position; the last day carries two untimed photos.
    const lastDay = t.photos.length ? t.photos[t.photos.length - 1].day : day;
    const firstDay = t.photos.length ? t.photos[0].day : day;
    if (day === firstDay && photos.length > 3) { const r = photos[photos.length - 1]; r.roughPosition = true; r.placement = "none"; }
    const untimed = day === lastDay ? t.photos.slice(0, 2).map((p, i) => ({ photoID: p.photoID, filename: `NOTIME_${i}.JPG`, locationBasis: "unknown", placement: "none", thumbPath: undefined })) : [];
    return { tripID, day, photos, untimed };
  },
  "day.itinerary": ({ tripID, day }) => {
    need(); const t = trip(tripID);
    const photos = t.photos.filter((p) => p.day === day);
    const entries = [];
    const places = ["기요미즈데라", "기온", "후시미 이나리 신사", "알파마", "벨렝 탑"];
    for (let i = 0; i < photos.length; i += 3) {
      const run = photos.slice(i, i + 3);
      const first = run[0], last = run[run.length - 1];
      const place = (i / 3) % 2 === 0 ? places[(i / 3 + day.length) % places.length] : undefined;
      const previous = entries.filter((e) => e.kind === "photos").pop();
      if (previous) {
        // A move between two groups: modes and looks in turn, one "?" (open) among them.
        const k = i / 3;
        const shapes = [["walking", "observed"], ["rail", "inferred"], [undefined, "unknown"], ["road", "inferred"], ["ferry", "observed"]];
        const [shapeMode, look] = shapes[k % shapes.length];
        // A mode the owner saved with hop.setMode stands over the app's own.
        const saved = hopModes.get(`m-${first.photoID}`)?.at(-1);
        const mode = saved ? (saved.mode === "Unknown" ? undefined : WORD[saved.mode]) ?? shapeMode : shapeMode;
        entries.push({ id: `hop-${first.photoID}`, kind: "hop", start: previous.end, end: first.time,
          localStart: local(previous.end, t.zone), localEnd: local(first.time, t.zone), symbol: "", photoIDs: [],
          hop: { kind: mode ? "planned" : "open", movementID: `m-${first.photoID}`, fromRow: previous.id, mode: mode ?? "unknown", look,
            chosen: saved?.mode ? (saved.mode === "Unknown" ? "unknown" : WORD[saved.mode]) : undefined, other: saved?.name ?? undefined,
            meters: 400 + k * 2350, choices: mode ? undefined : ["walking", "road", "rail", "cycling"],
            unknownReason: mode ? undefined : "도로 경로를 찾지 못함", acceptsMode: !mode } });
      }
      entries.push({ id: first.photoID, kind: "photos", start: first.time, end: last.time,
        localStart: local(first.time, t.zone), localEnd: local(last.time, t.zone),
        symbol: run.length > 1 ? "photo.stack" : "photo", photoIDs: run.map((p) => p.photoID),
        group: place ? "humanPlace" : "nearbyPhotos", contextID: `visit-${first.photoID}`, placeID: place ? `place:${place}` : undefined, placeTitle: place });
    }
    // Memos stand before the row they were written before, after the hops leading to it (rowPiece);
    // the rest at the day's end, after the last hops.
    const memos = journalOf(tripID, day);
    const placed = [];
    for (const e of entries) {
      if (e.kind === "photos") placed.push(...memos.filter((m) => m.before && e.photoIDs[0] === m.before).map(noteEntry));
      placed.push(e);
    }
    placed.push(...memos.filter((m) => !m.before || !entries.some((e) => e.kind === "photos" && e.photoIDs[0] === m.before)).map(noteEntry));
    // Each memo's place among the memos standing together, for 위로/아래로 이동.
    for (let i = 0; i < placed.length;) {
      if (placed[i].kind !== "note") { i++; continue; }
      let j = i; while (j < placed.length && placed[j].kind === "note") j++;
      for (let k = i; k < j; k++) { placed[k].index = k - i; placed[k].count = j - i; }
      i = j;
    }
    const written = memos.some((m) => m.text.trim());
    const rev = revisionOf(tripID, day);
    return { tripID, day, entries: placed, canWrite: true, places: (t.stops ?? []).map((x) => ({ ...x, localTime: local(x.time, t.zone), symbol: "mappin" })),
      journal: written || rev ? { journalID: `journal-${tripID.slice(0, 8)}-${day}`, revisionID: `rev-${rev}`, title: null, narrative: null } : undefined };
  },
  // 경로 다시 찾기: the Mac's status line while it runs, its done line at the end.
  "trip.analyze": ({ tripID }) => {
    need(); const t = trip(tripID);
    const jobID = `job-analyze-${Date.now()}`;
    const job = { cancelled: false }; jobs.set(jobID, job);
    const steps = ["사진에서 이동 찾는 중", "도로에 맞추는 중", "장소 이름 찾는 중"];
    let n = 0;
    const tick = setInterval(() => {
      if (job.cancelled) { clearInterval(tick); notify("job.done", { jobID, outcome: "cancelled", status: "경로 찾기를 멈췄습니다." }); return; }
      if (n < steps.length) { notify("job.progress", { jobID, activity: `${t.title} · 경로 찾는 중 1/1 · ${steps[n]}`, fraction: (n + 1) / (steps.length + 1), canCancel: true }); n++; return; }
      clearInterval(tick);
      // The first run of a trip leaves moves without a map: offered once, as the Mac does.
      const offers = !mapOffered.has(tripID); mapOffered.add(tripID);
      notify("job.done", { jobID, outcome: "done", status: "경로를 다시 찾았습니다", ...(offers ? { offersMapData: true } : {}) });
    }, 700);
    return { jobID };
  },
  // The Mac panels' words (files.panel) and the four file jobs.
  "files.panel": ({ kind, tripID }) => {
    need();
    if (kind === "backup") return { title: "보관함 백업", message: "사진 정보와 미리보기를 백업합니다. 외부 폴더의 원본 사진은 별도로 백업해야 합니다.", suggestedName: "Mock 백업.trailback", extensions: ["trailback"], saves: true };
    if (kind === "tripExport") return { title: "여행 보내기", message: "경로, 장소, 사진 분석과 보기용 사진(긴 변 2048px)을 한 파일에 담습니다.", suggestedName: `${trip(tripID).title}.trailbacktrip`, extensions: ["trailbacktrip"], saves: true };
    if (kind === "tripImport") return { title: "여행 받기", message: "다른 Trailback에서 보낸 여행 파일을 이 보관함에 넣습니다. 경로를 다시 계산하지 않고 그대로 보여 줍니다.", extensions: ["trailbacktrip", "journeytrip"], saves: false };
    return { title: "위치 기록 가져오기", message: "GPX 또는 Google Timeline JSON을 가져옵니다. 원본 파일과 사진은 바꾸지 않습니다.", extensions: ["json", "gpx"], saves: false };
  },
  "evidence.import": ({ path, tripID }) => fileJob(["위치 기록 읽는 중"], { status: "위치 기록 1개를 가져왔습니다 · 지점 1,204개", evidenceID: "ev-1", ...(tripID ? { analyzesTrip: tripID } : {}) }),
  "trip.export": ({ tripID }) => { trip(tripID); return fileJob(["보기용 사진 만드는 중 · 3/6장", "보기용 사진 만드는 중 · 6/6장"], { status: "여행을 보냈습니다" }); },
  "trip.import": () => fileJob(["여행 받는 중"], { status: "여행을 받았습니다", tripID: trips[1].id }),
  "library.backup": ({ path }) => fileJob(["백업하는 중"], /fail/.test(path)
    ? { outcome: "failed", status: "디스크 공간이 부족합니다", failure: { title: "백업하지 못했습니다", message: "디스크 공간이 부족합니다" } }
    : { status: "보관함을 백업했습니다" }),
  // 지도 받기…: the mock's trips always lack 7 areas only the public server has, until fetched once.
  "maps.estimate": ({ tripID, quietly }) => {
    need(); trip(tripID);
    if (mapFetched.has(tripID)) return quietly ? {} : { status: "이 여행에 필요한 지도는 모두 받아 두었습니다" };
    return { question: mapQuestion() };
  },
  "maps.fetch": ({ tripID, publicServer }) => {
    need(); trip(tripID);
    const jobID = `job-maps-${Date.now()}`;
    const job = { cancelled: false }; jobs.set(jobID, job);
    let n = 0;
    const tick = setInterval(() => {
      if (job.cancelled) { clearInterval(tick); notify("job.done", { jobID, outcome: "cancelled", status: "가져오기를 멈췄습니다." }); return; }
      if (n < 7) { n++; notify("job.progress", { jobID, activity: `지도 받는 중 · ${n}/7곳`, fraction: n / 7, canCancel: true }); return; }
      clearInterval(tick);
      if (publicServer) mapFetched.add(tripID);
      notify("job.done", { jobID, outcome: "done", status: publicServer ? "지도 7곳을 받아 두었습니다" : "이 여행에 남은 지도는 오프라인 지도에 없습니다" });
    }, 250);
    return { jobID };
  },
  // A handful of Kyoto and Lisbon places, matched by any part of their names.
  "places.search": ({ text, tripID }) => {
    if ((text ?? "").trim().length <= 1) return { text, places: [], notes: [] };
    const t = tripID ? trips.find((x) => x.id === tripID) : null;
    const q = text.trim().toLowerCase();
    const places = mockPlaces.filter((p) => p.names.some((n) => n.toLowerCase().includes(q))).map((p) => ({
      id: p.id, title: p.title, kindLabel: p.kindLabel, kind: p.kind, matchedName: p.names.find((n) => n.toLowerCase().includes(q)),
      detail: p.detail, coordinates: p.coordinates, bounds: p.bounds ?? null, cameraRadiusMetres: p.radius,
      nearbyPhotoIDs: (t?.photos ?? []).filter((ph) => Math.hypot(ph.lon - p.coordinates[0], ph.lat - p.coordinates[1]) < 0.02).map((ph) => ph.photoID).slice(0, 6) }));
    return { text, places, notes: [] };
  },
  // 시간 바꾸기: the photo's time, with a token Ctrl+Z hands to edit.undo (its answer's token is the redo).
  "photo.setTime": ({ photoID, time, tripID }) => {
    need();
    for (const t of trips) {
      const photo = t.photos.find((p) => p.photoID === photoID);
      if (!photo) continue;
      const before = photo.time; photo.time = new Date(time).toISOString();
      const token = `undo-${Date.now()}-${Math.random().toString(16).slice(2)}`;
      edits.set(token, () => { photo.time = before; });
      t.photos.sort((a, b) => a.time.localeCompare(b.time));
      // With the open trip named, the Mac's questions after a time change.
      const followUps = tripID ? [{ id: `fu-time-${Date.now()}`, tripID, photoID, question: "위치도 바뀐 시간에 맞춰 앞뒤 사진 사이로 옮길까요?",
        acceptTitle: "맞추기", declineTitle: "그대로", recommendsAccept: true }] : undefined;
      return { status: null, undoToken: token, ...(followUps ? { followUps } : {}) };
    }
    fail(-32000, "notFound", "No such photo.");
  },
  "photo.setPlaces": ({ places }) => {
    need();
    const undos = [];
    for (const place of places) for (const t of trips) {
      const photo = t.photos.find((p) => p.photoID === place.photoID);
      if (!photo) continue;
      const before = { lat: photo.lat, lon: photo.lon, placement: photo.placement };
      photo.own ??= { lat: photo.lat, lon: photo.lon, placement: photo.placement };
      if (place.latitude !== undefined) { photo.lat = place.latitude; photo.lon = place.longitude; photo.placement = "recorded"; }
      else Object.assign(photo, photo.own);
      undos.push(() => Object.assign(photo, before));
    }
    const token = `undo-${Date.now()}-${Math.random().toString(16).slice(2)}`;
    edits.set(token, () => undos.forEach((u) => u()));
    return { status: places.some((p) => p.latitude === undefined) ? "원래 위치로 되돌렸습니다" : null, undoToken: token };
  },
  "photo.clockZones": () => ({ available: true, current: null, embeddedLabel: "촬영 기록의 시간대 (UTC+9)",
    likely: [{ id: "Asia/Tokyo", name: "도쿄" }, { id: "Asia/Seoul", name: "서울" }], others: [{ id: "Europe/Paris", name: "파리" }] }),
  "landmark.visits": ({ tripID }) => {
    need(); const t = trip(tripID);
    return { visits: t.photos.filter((_, i) => i % 6 === 0).map((p) => ({ id: `visit-${p.photoID}`, title: "후시미 이나리 신사", shownTitle: "후시미 이나리 신사",
      photoIDs: [p.photoID], start: p.time, end: p.time, latitude: p.lat, longitude: p.lon, confirmed: !!p.landmarkDone,
      alternatives: [{ key: "a", name: "도후쿠지", shownName: "도후쿠지" }] })) };
  },
  "landmark.answer": ({ tripID, visitID, decision }) => {
    need(); const t = trip(tripID); const p = t.photos.find((x) => `visit-${x.photoID}` === visitID); if (p) p.landmarkDone = true;
    const token = `undo-${Date.now()}`; edits.set(token, () => { if (p) p.landmarkDone = false; });
    return { status: decision === "rejected" ? "추천을 지웠습니다" : "명소를 추가했습니다", undoToken: token };
  },
  "day.modes": () => ({ editable: true, choices: [
    { mode: "train", title: "기차", unused: !!modesState.train, wholeTrip: false, help: "이날 기차를 타지 않았다고 알립니다" },
    { mode: "ferry", title: "페리", unused: true, wholeTrip: true, help: "여행 전체에서 타지 않은 수단이라 여기서 바꿀 수 없습니다" },
    { mode: "flight", title: "비행", unused: !!modesState.flight, wholeTrip: false, help: "이날 비행기를 타지 않았다고 알립니다" } ] }),
  "day.setUnusedMode": ({ mode, unused }) => { const before = !!modesState[mode]; modesState[mode] = unused;
    const token = `undo-${Date.now()}`; edits.set(token, () => { modesState[mode] = before; }); return { status: "이동 수단을 바꿨습니다", undoToken: token }; },
  "signs.suggestions": ({ tripID }) => { need(); const t = trip(tripID);
    return { suggestions: signsOpen ? t.photos.slice(2, 3).map((p) => ({ photoID: p.photoID, name: "스타벅스", label: "간판 글자로 추정: 스타벅스", reason: "사진 속 간판", latitude: p.lat, longitude: p.lon, blockPhotoIDs: [p.photoID, t.photos[3].photoID] })) : [] }; },
  "signs.accept": () => { signsOpen = false; const token = `undo-${Date.now()}`; edits.set(token, () => { signsOpen = true; }); return { status: "장소를 놓았습니다", undoToken: token }; },
  "signs.dismiss": () => { signsOpen = false; const token = `undo-${Date.now()}`; edits.set(token, () => { signsOpen = true; }); return { undoToken: token }; },
  "sources.watchStatus": () => ({ statuses: sources.map((x) => ({ sourceID: x.id, phase: watching.has(x.id) ? "waiting" : "off", label: watching.has(x.id) ? "새 사진을 기다리는 중" : "", pending: 0, added: 0 })) }),
  "sources.watch": ({ sourceID, enabled }) => { enabled ? watching.add(sourceID) : watching.delete(sourceID); return handlers["sources.watchStatus"](); },
  "trip.setTray": ({ tripID, photoIDs, held }) => {
    need(); const t = trip(tripID);
    const hit = t.photos.filter((p) => photoIDs.includes(p.photoID));
    const before = hit.map((p) => [p, !!p.held]);
    hit.forEach((p) => { p.held = held; });
    const token = `undo-${Date.now()}`;
    edits.set(token, () => before.forEach(([p, h]) => { p.held = h; }));
    return { status: held ? `사진 ${hit.length}장을 임시 보관함에 넣었습니다` : `사진 ${hit.length}장을 그대로 되돌렸습니다`, undoToken: token };
  },
  "photo.hide": ({ tripID, photoIDs, hidden }) => {
    need(); const t = trip(tripID);
    const hit = t.photos.filter((p) => photoIDs.includes(p.photoID));
    const before = hit.map((p) => [p, !!p.hidden]);
    hit.forEach((p) => { p.hidden = hidden; });
    const token = `undo-${Date.now()}`;
    edits.set(token, () => before.forEach(([p, h]) => { p.hidden = h; }));
    return { status: hidden ? `사진 ${hit.length}장을 일정과 지도에서 숨겼습니다` : `사진 ${hit.length}장을 다시 보이게 했습니다`, undoToken: token };
  },
  "photo.choosePlacement": ({ tripID, photoID, choice }) => {
    need(); const t = trip(tripID);
    const photo = t.photos.find((p) => p.photoID === photoID);
    if (!photo) throw Object.assign(new Error("사진을 찾지 못했습니다"), { rpc: { code: -32000, message: "사진을 찾지 못했습니다", data: { kind: "notFound" } } });
    const before = photo.rough;
    photo.rough = false;
    const token = `undo-${Date.now()}`;
    edits.set(token, () => { photo.rough = before; });
    return { status: choice === "recorded" ? "기록된 위치를 그대로 씁니다" : choice === "confirmed" ? "추정한 위치로 확정했습니다" : "앱 추정으로 되돌렸습니다", undoToken: token };
  },
  "trip.removePhotos": ({ tripID, photoIDs }) => {
    need(); const t = trip(tripID);
    const taken = t.photos.filter((p) => photoIDs.includes(p.photoID));
    t.photos = t.photos.filter((p) => !photoIDs.includes(p.photoID));
    const token = `undo-${Date.now()}`;
    edits.set(token, () => { t.photos.push(...taken); t.photos.sort((a, b) => a.time.localeCompare(b.time)); });
    return { status: `사진 ${taken.length}장을 여행에서 뺐습니다`, undoToken: token };
  },
  // 경로 그리기: the hop's two photos, legs bent a little to look like roads, saved with an undo token.
  "route.draft": ({ tripID, movementID }) => {
    need(); const t = trip(tripID);
    const id = String(movementID ?? "").replace(/^m-/, "");
    const at = t.photos.findIndex((p) => p.photoID === id);
    if (at < 1) fail(-32000, "unsupported", "이 구간 앞뒤에 위치가 있는 사진이 없어 경로를 그릴 수 없습니다");
    const a = t.photos[at - 1], b = t.photos[at];
    const end = (p) => ({ photoID: p.photoID, time: p.time, coordinates: [p.lat, p.lon] });
    return { dayKey: `d${a.day}`, zoneID: t.zone, start: end(a), end: end(b), waypoints: null, legs: null, editingRouteID: null };
  },
  "route.leg": ({ from, to, mode }) => {
    if (mode === "Unknown") return { leg: { mode, straight: true }, coordinates: [from, to] };
    const mid1 = [from[0] + (to[0] - from[0]) * 0.33 + 0.0006, from[1] + (to[1] - from[1]) * 0.33];
    const mid2 = [from[0] + (to[0] - from[0]) * 0.66, from[1] + (to[1] - from[1]) * 0.66 - 0.0006];
    return { leg: { mode, basis: "roads" }, coordinates: [from, mid1, mid2, to] };
  },
  "route.save": () => {
    const token = `undo-${Date.now()}`;
    edits.set(token, () => {});
    return { status: "직접 그린 경로를 저장했습니다", undoToken: token };
  },
  "route.erase": () => ({ status: "자동 경로로 되돌렸습니다", undoToken: null }),
  "edit.undo": ({ token }) => {
    const undo = edits.get(token) ?? fail(-32000, "notFound", "Nothing to undo.");
    edits.delete(token); undo();
    return { status: "시간 바꾸기 취소", undoToken: null };
  },
  "hop.setMode": ({ movementID, mode, name, reverting }) => {
    const history = hopModes.get(movementID) ?? [];
    history.push({ mode: mode ?? null, name: name ?? null, savedAt: new Date().toISOString() });
    hopModes.set(movementID, history);
    const title = mode === "Unknown" ? `기타(${name})` : mode ? TITLE[mode] : null;
    const status = title ? `이 이동을 ${title}(으)로 저장했습니다` : reverting ? "이 이동을 자동 경로로 되돌렸습니다" : "이 이동을 모름으로 두었습니다";
    return { status, movementID, history };
  },
  "settings.localAI": () => ({ sceneReading: localAI.sceneReading, model: "gemma4:12b", problem: localAI.sceneReading ? "unavailable" : null }),
  "settings.setLocalAI": ({ sceneReading }) => { localAI.sceneReading = !!sceneReading; return handlers["settings.localAI"](); },
  "sources.add": ({ path }) => {
    need();
    const name = path.split(/[\\/]/).filter(Boolean).pop() ?? path;
    const source = { id: `a1b2c3d4-0000-4000-8000-${String(sources.length + 10).padStart(12, "0")}`, name, path, isAvailable: true };
    return runJob(`${name} 폴더에서 사진 가져오는 중`, () => { sources.push(source); return 0; });
  },
  "sources.relink": ({ sourceID, path }) => {
    need(); const source = sources.find((x) => x.id === sourceID) ?? fail(-32000, "notFound", "No such folder.");
    const matched = allPhotos().filter((p) => p.sourceID === sourceID).length;
    if (!matched) fail(-32000, "noMatch", "고른 폴더에서 이 사진 폴더의 파일을 찾지 못했습니다.");
    source.path = path; source.isAvailable = true;
    return { status: "relinked", matched };
  },
  "sources.rescan": ({ sourceID }) => {
    need();
    const source = sources.find((s) => s.id === sourceID) ?? fail(-32000, "notFound", "No such folder.");
    return runJob(`${source.name} 폴더에서 새 사진 찾는 중`, () => 0);
  },
  "job.cancel": ({ jobID }) => { const job = jobs.get(jobID); if (job) job.cancelled = true; return { closed: true }; },
  "sources.remove": ({ sourceID }) => {
    need(); const i = sources.findIndex((s) => s.id === sourceID);
    const name = sources[i]?.name; if (i >= 0) { removedSources.add(sourceID); sources.splice(i, 1); }
    return { deleted: i >= 0, status: `‘${name}’ 폴더를 뺐습니다. 원본은 그대로 있습니다.` };
  },
  "photo.info": ({ photoID }) => {
    need();
    const p = allPhotos().find((x) => x.photoID === photoID) ?? fail(-32000, "notFound", "No such photo.");
    const missing = sources.find((s) => s.id === p.sourceID)?.isAvailable === false;
    const shape = photoShape(p);
    return { photoID, filename: shape.filename, captureLine: `${dayTitle(civil(p.time, p.zone)).replace(/ [^ ]+요일$/, "")} ${local(p.time, p.zone)}`,
      place: "기온 주변", placeBasis: p.placement === "estimated" ? "앞뒤 사진으로 추정한 위치" : "사진에 기록된 위치",
      cameraLine: "Apple iPhone 15 Pro · 메인 카메라 6.765mm f/1.78",
      notices: missing ? [{ title: "원본 연결 끊김", detail: "사진 폴더를 다시 연결하고 새로고침하세요. 저장된 사진 정보와 미리보기는 계속 볼 수 있습니다." }] : [],
      canPlaceOnMap: true, originalMissing: missing, path: `C:\\Users\\x\\Pictures\\MockPhotos\\2025\\${shape.filename}`,
      details: [
        { label: "카메라에 기록된 시각", value: `${civil(p.time, p.zone)} ${local(p.time, p.zone)}`, detail: "카메라 시간대 UTC+9" },
        { label: "사진 크기", value: "4032 × 3024 픽셀", detail: "2.4 MB" },
        { label: "원본 파일", value: `C:\\Users\\x\\Pictures\\MockPhotos\\2025\\${shape.filename}`, detail: missing ? "원본을 찾을 수 없음 · 마지막으로 알던 위치" : "카메라 원본" },
      ],
      related: [{ title: "함께 촬영한 파일", detail: "같은 폴더·파일명·카메라·촬영 시각으로 찾은 짝입니다. 원본은 각각 그대로입니다.", photos: [] }],
      history: [] };
  },
  "trip.removal": ({ tripID }) => {
    const t = trip(tripID);
    return { title: `‘${t.title}’ 여행을 삭제할까요?`, action: "여행 삭제",
      message: `여행 목록에서 사라지고, 이 여행의 지도와 하루 기록도 더 이상 보이지 않습니다. 사진 ${t.photos.length}장은 보관함에 그대로 남고, 사진 원본도 바뀌지 않습니다. 삭제하기 전에 보관함 사본을 만들어 14일 동안 보관합니다.` };
  },
  "sources.removal": ({ sourceID }) => {
    const source = sources.find((s) => s.id === sourceID) ?? fail(-32000, "notFound", "No such folder.");
    const n = allPhotos().filter((p) => p.sourceID === sourceID).length;
    return { title: `‘${source.name}’ 폴더를 보관함에서 뺄까요?`, action: "폴더 빼기",
      message: `이 폴더의 사진 ${n}장이 보관함과 여행 2개, 그 하루 기록에서 빠지고 보관함에 저장된 미리보기도 지워집니다. 폴더의 원본 파일은 그대로 남습니다.` };
  },
  // Each saves at once and answers the record's new revision; a stale expectedRevisionID is "changed".
  "journal.insert": ({ tripID, day, beforePhotoID, text, expectedRevisionID }) => {
    checkRevision(tripID, day, expectedRevisionID);
    if (!/[\p{L}\p{N}]/u.test(text ?? "")) fail(-32602, "invalid", "A new memo needs some text.");
    const memo = { id: `memo-${++memoSerial}`, text, before: beforePhotoID };
    journalOf(tripID, day).push(memo);
    return { ...bumpRevision(tripID, day), cellID: memo.id };
  },
  "journal.setText": ({ tripID, day, cellID, text, expectedRevisionID }) => {
    checkRevision(tripID, day, expectedRevisionID);
    const memo = journalOf(tripID, day).find((m) => m.id === cellID) ?? fail(-32000, "notFound", "No such memo.");
    memo.text = text; return { ...bumpRevision(tripID, day), cellID };
  },
  "journal.move": ({ tripID, day, cellID, by, expectedRevisionID }) => {
    checkRevision(tripID, day, expectedRevisionID);
    const list = journalOf(tripID, day); const i = list.findIndex((m) => m.id === cellID); const j = i + by;
    if (i >= 0 && j >= 0 && j < list.length && list[j].before === list[i].before) [list[i], list[j]] = [list[j], list[i]];
    return { ...bumpRevision(tripID, day), cellID };
  },
  "journal.remove": ({ tripID, day, cellID, expectedRevisionID }) => {
    checkRevision(tripID, day, expectedRevisionID);
    const list = journalOf(tripID, day); const i = list.findIndex((m) => m.id === cellID);
    if (i >= 0) list.splice(i, 1);
    return bumpRevision(tripID, day);
  },
  // 사진 묶음: the mock keeps no blocks; it answers the Mac's menu words and records undo tokens.
  "journal.runOptions": ({ photoID }) => ({ items: [
    { action: "newRun", title: "여기서 새 묶음 시작", firstPhotoID: photoID, lastPhotoID: photoID },
    { action: "mergeRun", title: "앞 묶음과 합치기", photoID },
    { action: "setCover", title: "대표 사진으로", cellID: "cell-1", photoID },
    { action: "unmakeRun", title: "묶음 풀기", cellID: "cell-1" },
  ] }),
  "journal.runRefusal": ({ tripID, day, firstPhotoID, lastPhotoID }) => {
    const ids = trip(tripID).photos.filter((p) => p.day === day).map((p) => p.photoID);
    const span = Math.abs(ids.indexOf(lastPhotoID) - ids.indexOf(firstPhotoID)) + 1;
    return span > 4 ? { refusal: "다른 묶음과 겹쳐 새 묶음을 만들 수 없습니다." } : {};
  },
  "journal.makeRun": (p) => runEditMock(p, "새 사진 묶음"),
  "journal.setCover": (p) => runEditMock(p, "대표 사진"),
  "journal.unmakeRun": (p) => runEditMock(p, "묶음 풀기"),
  "journal.mergeRun": (p) => ({ ...runEditMock(p, "묶음 합치기"), followUps: [{ id: `fu-${Date.now()}`, tripID: p.tripID, photoID: p.photoID,
    question: "합친 사진 2장을 묶음 위치로 옮길까요?", acceptTitle: "묶음 위치로", declineTitle: "그대로", recommendsAccept: true }] }),
  "edit.answer": ({ accept }) => {
    if (!accept) return {};
    const token = `answer-${Date.now()}`; edits.set(token, () => { runLog.push("answer undone"); });
    return { undoToken: token };
  },
  "photo.subjects": ({ photoID }) => subjectsOf(photoID),
  "photo.recordSubject": ({ photoID, name }) => {
    const list = subjectStore.get(photoID) ?? [];
    if (!name?.trim()) fail(-32602, "invalid", "장소 이름을 입력하세요.");
    if (list.some((x) => x.name === name.trim())) fail(-32602, "invalid", "이미 기록한 장소입니다.");
    list.push({ id: `sub-${list.length + 1}`, name: name.trim(), ...(name.includes("검토") ? { review: { reviewID: "r1", model: "gemma4:12b" } } : {}) });
    subjectStore.set(photoID, list); return subjectsOf(photoID);
  },
  "photo.removeSubject": ({ photoID, subjectID }) => { subjectStore.set(photoID, (subjectStore.get(photoID) ?? []).filter((x) => x.id !== subjectID)); return subjectsOf(photoID); },
  "photo.timeZoneCandidates": () => ({ candidates: [
    { id: "c1", parameters: { timeZoneID: "Asia/Seoul", repeatedTime: "earlier" }, usesEmbeddedOffset: false, title: "카메라 시간대: Asia/Seoul",
      localReadings: ["2025년 11월 2일 08:31 (UTC+9)"], projectedDay: "기존 일정 기준 1일차 · 보정하면 일차가 달라질 수 있습니다.", utc: "UTC 2025-11-01 23:31",
      correctedTime: "2025-11-01T23:31:00Z", referenceLine: "원본 UTC 오프셋이 있는 500m 안의 다른 카메라 사진과 최소 42초 차이 · 같은 순간이라는 증명은 아닙니다.", nearbyReferencePhotoIDs: [], minimumReferenceSeconds: 42 },
    { id: "c2", parameters: { timeZoneID: null, repeatedTime: "earlier" }, usesEmbeddedOffset: true, title: "카메라 시각 · 원본 UTC 오프셋 유지",
      localReadings: [], noReadingsLine: "촬영 위치의 현지 시각 미확인", utc: "UTC 2025-11-02 08:31", correctedTime: "2025-11-02T08:31:00Z",
      referenceLine: "근처의 독립적인 시각 기준 사진을 찾지 못했습니다.", nearbyReferencePhotoIDs: [] } ] }),
  "photo.setClockZone": ({ photoID }) => { const token = `zone-${Date.now()}`; edits.set(token, () => {}); return { status: "카메라 시계의 시간대를 바꿨습니다", undoToken: token }; },
  "photo.subjectReview": () => ({ detail: "사진 속 간판 글자와 위치가 이 장소와 일치합니다." }),
  "book.composition": ({ tripID, day }) => {
    const t = trip(tripID);
    const withPhotos = t.days.filter((d) => d.photoCount > 0);
    const saved = books.get(tripID);
    return { title: saved?.title ?? t.title, layout: saved?.layout ?? "journal", includesMap: saved?.includesMap ?? true,
      includesRetainedPreviews: saved?.includesRetainedPreviews ?? false,
      order: saved?.order ?? withPhotos.map((d) => d.id), selected: saved?.selected ?? withPhotos.map((d) => d.id),
      days: withPhotos.map((d) => ({ id: d.id, title: `${d.number}일차 · ${Number(d.date.slice(5, 7))}월 ${Number(d.date.slice(8))}일`,
        detail: `사진 ${d.photoCount}장${journalOf(tripID, d.id).some((m) => m.text.trim()) ? " · 글 있음" : ""}` })),
      offeredDay: day && withPhotos.some((d) => d.id === day) ? day : undefined, photoLimit: 12, revisionID: saved?.revisionID };
  },
  "book.saveComposition": ({ tripID, expectedRevisionID, ...rest }) => {
    const saved = books.get(tripID);
    if (saved && expectedRevisionID !== saved.revisionID) fail(-32000, "conflict", "다른 곳에서 책 설정이 바뀌었습니다. 다시 열어 주세요.");
    const revisionID = `book-${Date.now()}`;
    books.set(tripID, { ...rest, revisionID }); return { revisionID };
  },
  "book.render": ({ tripID, title, selected, includesMap, includesRetainedPreviews }) => {
    const pages = 1 + (includesMap ? 1 : 0) + selected.length * 2;
    const jobID = `job-book-${Date.now()}`;
    let n = 0; let cancelled = false;
    jobs.set(jobID, { get cancelled() { return cancelled; }, set cancelled(v) { cancelled = v; } });
    // The trip map's picture, drawn by the screen (Kyoto around Gion).
    if (includesMap) askScreen("map.snapshot", { frame: { x: 0.87711, y: 0.40350, width: 0.00030, height: 0.000168 }, width: 800, height: 449, style: "light", poi: false })
      .then((answer) => process.stderr.write(`map.snapshot -> ${JSON.stringify(answer.result ?? answer.error)}\n`));
    const tick = setInterval(() => {
      if (jobs.get(jobID)?.cancelled) { clearInterval(tick); notify("job.done", { jobID, outcome: "cancelled", status: "" }); return; }
      n++;
      notify("job.progress", { jobID, activity: `책 만드는 중 · ${Math.min(n, pages)}/${pages}쪽`, fraction: Math.min(n, pages) / pages, canCancel: true });
      if (n >= pages) {
        clearInterval(tick);
        const pdfPath = join(tmpdir(), `trailback-book-${tripID.slice(0, 8)}-${Date.now()}.pdf`);
        writeFileSync(pdfPath, makePDF(pages, title));
        notify("job.done", { jobID, outcome: "done", status: "", book: { pdfPath, pageCount: pages, sha256: String(Date.now()),
          // A missing original goes in as its stored preview only when allowed; otherwise its place stays empty.
          issues: [includesRetainedPreviews
            ? { chapterDay: "2일차", filename: "IMG_1003.HEIC", pageNumber: 4, message: "원본이 없어 저해상도 미리보기를 넣었습니다.", recovery: "사진 폴더를 다시 연결하면 원본으로 넣습니다." }
            : { chapterDay: "2일차", filename: "IMG_1003.HEIC", pageNumber: 4, message: "원본이 없어 이 사진을 넣지 못했습니다.", recovery: "사진 폴더를 다시 연결하거나 저해상도 미리보기 사용을 켜세요." }] } });
      }
    }, 150);
    return { jobID };
  },
  "book.savePDF": ({ pdfPath, to }) => { copyFileSync(pdfPath, to); return { saved: true, status: "PDF를 저장했습니다." }; },
  "suggestions.list": ({ tripID, day }) => { need(); const t = trip(tripID); const d = t.days.find((x) => x.id === day);
    const ph = t.photos.filter((p) => p.day === day).slice(1, 3);
    return { tripID, suggestions: (d ? ph : []).filter((p) => !(t.sugDone ??= new Set()).has(p.photoID)).map((p, i) => ({ id: `sg-${p.photoID}`, kind: i ? "airport" : "landmark", title: i ? "간사이 국제공항" : "기요미즈데라",
      latitude: p.lat, longitude: p.lon, time: p.time, localTime: i ? "≈" + local(p.time, t.zone) : local(p.time, t.zone), photoIDs: [p.photoID] })) };
  },
  "suggestion.accept": ({ tripID, id }) => { const t = trip(tripID); (t.sugDone ??= new Set()).add(id.slice(3)); const token = `undo-${Date.now()}`; edits.set(token, () => t.sugDone.delete(id.slice(3))); return { status: "일정에 추가했습니다", undoToken: token }; },
  "suggestion.dismiss": ({ tripID, id }) => { const t = trip(tripID); (t.sugDone ??= new Set()).add(id.slice(3)); const token = `undo-${Date.now()}`; edits.set(token, () => t.sugDone.delete(id.slice(3))); return { status: "", undoToken: token }; },
  "suggestions.acceptAll": ({ tripID }) => ({ status: "모두 추가했습니다" }),
  "ai.state": () => ({ vision: { policy: "local", model: "gemma4:12b" }, correlation: { policy: "off" }, reviewedText: aiReviewed || undefined,
    jobs: [{ jobID: "j1", stage: "scene", stageTitle: "사진 장면", state: "completed", createdAt: "2026-12-19T00:00:00Z", model: "gemma4:12b", suggestedText: "절 입구의 붉은 문 앞 계단",
      result: { resultID: "r1", scene: { text: "절 입구의 붉은 문 앞 계단", visibleText: ["清水寺"], clues: ["붉은 문"], uncertainties: ["시간대"] }, reviews: [] } }] }),
  "ai.readPhoto": () => ({ cached: true }),
  "ai.review": ({ decision, text }) => { if (decision !== "dismiss") aiReviewed = text; return {}; },
  "ai.cancelQueued": () => ({}),
  "placeStop.save": ({ tripID, id, name, latitude, longitude, time }) => {
    need(); const t = trip(tripID); t.stops ??= []; const old = id ? t.stops.find((x) => x.id === id) : null; const before = old && { ...old };
    if (old) Object.assign(old, { name: name ?? old.name, title: name ?? old.name }); else t.stops.push({ id: `stop-${Date.now()}`, name, title: name, time, latitude, longitude });
    const token = `undo-${Date.now()}`; edits.set(token, () => { if (old) Object.assign(old, before); else t.stops.pop(); });
    return { status: "장소를 넣었습니다", undoToken: token };
  },
  "placeStop.remove": ({ tripID, id }) => { const t = trip(tripID); const at = t.stops.findIndex((x) => x.id === id); const [gone] = t.stops.splice(at, 1);
    const token = `undo-${Date.now()}`; edits.set(token, () => t.stops.splice(at, 0, gone)); return { status: "지웠습니다", undoToken: token }; },
  "settings.models": () => ({ chosen: modelChoice || null, defaultModel: "gemma4:12b", installed: ["gemma4:12b", "llava:13b"], notice: null, unanswered: unanswered }),
  "settings.setModel": ({ model }) => { modelChoice = model; return {}; },
  "settings.rereadScenes": () => { const n = unanswered; unanswered = 0; return { cleared: n }; },
  "settings.maps": () => mapSettings(),
  "settings.setMaps": ({ fetchesFromInternet, storePath }) => {
    if (fetchesFromInternet !== undefined) maps.fetches = fetchesFromInternet;
    if (storePath !== undefined) maps.store = storePath;
    return mapSettings();
  },
  "settings.deleteAutomaticAreas": () => { maps.automatic = 0; return { ...mapSettings(), status: "자동으로 받은 지역 12곳을 지웠습니다." }; },
  "settings.clearRouteCache": () => { maps.cache = 0; return mapSettings(); },
  "photo.preview": ({ photoID }) => ({ photoID, path: null, isStoredPreview: true }),
};

const localAI = { sceneReading: false };
const mockPlaces = [
  { id: "osm:kiyomizu", title: "기요미즈데라", names: ["기요미즈데라", "Kiyomizu-dera", "清水寺"], kindLabel: "사원", kind: "landmark", detail: "교토시 히가시야마구", coordinates: [135.7850, 34.9949], radius: 300, bounds: [135.7828, 34.9935, 135.7872, 34.9963] },
  { id: "osm:gion", title: "기온", names: ["기온", "Gion", "祇園"], kindLabel: "동네", kind: "settlement", detail: "교토시", coordinates: [135.7752, 35.0037], radius: 600 },
  { id: "osm:kyoto-station", title: "교토역", names: ["교토역", "Kyoto Station", "京都駅"], kindLabel: "역", kind: "station", detail: null, coordinates: [135.7588, 34.9858], radius: 250 },
  { id: "osm:belem", title: "벨렝 탑", names: ["벨렝 탑", "Torre de Belém"], kindLabel: "탑", kind: "landmark", detail: "리스본", coordinates: [-9.2160, 38.6916], radius: 150 },
];
// The grid cell each map's groups were last made with, kept like the core keeps them.
const groupCells = new Map();
// The day's memos: { id, text, before (the first photo of the row it stands before) }, and its revision.
const revisions = new Map();
const revisionOf = (tripID, day) => revisions.get(`${tripID}|${day}`) ?? 0;
const bumpRevision = (tripID, day) => {
  const n = revisionOf(tripID, day) + 1; revisions.set(`${tripID}|${day}`, n);
  return { journalID: `journal-${tripID.slice(0, 8)}-${day}`, revisionID: `rev-${n}` };
};
const checkRevision = (tripID, day, expected) => {
  if (expected && expected !== `rev-${revisionOf(tripID, day)}`) fail(-32000, "changed", "The day's journal was written in elsewhere.");
};
const journals = new Map();
const journalOf = (tripID, day) => { const k = `${tripID}|${day}`; if (!journals.has(k)) journals.set(k, []); return journals.get(k); };
const noteEntry = (m) => ({ id: m.id, kind: "note", cellKind: "note", start: "", end: "", localStart: "", localEnd: "", symbol: "", photoIDs: [], text: m.text });
let memoSerial = 0;
journalOf("6f1c2a3e-1111-4a1a-9c1c-111111111111", "2025-11-03").push({ id: "memo-seed", before: "6f1c2a3e-0000-4000-8000-000200000003",
  text: "## 기요미즈데라\n아침 일찍 올라가서 **사람이 적었다**.\n- 산넨자카 계단\n- 녹차 아이스크림\n> 내려오는 길에 비가 조금 왔다" });

const books = new Map();
/** A plain A4 PDF with one line per page, enough to look at in the preview. */
function makePDF(pages, title) {
  const objects = ["<< /Type /Catalog /Pages 2 0 R >>", ""];
  const kids = [];
  const safe = String(title).replace(/[^\x20-\x7e]/g, "").replace(/[()\\]/g, "") || "Trailback";
  for (let i = 0; i < pages; i++) {
    const text = `BT /F1 28 Tf 60 760 Td (${i === 0 ? safe : "Page " + (i + 1)}) Tj ET`;
    objects.push(`<< /Length ${text.length} >>\nstream\n${text}\nendstream`);
    const contentRef = objects.length;
    objects.push(`<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents ${contentRef} 0 R /Resources << /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >> >>`);
    kids.push(`${objects.length} 0 R`);
  }
  objects[1] = `<< /Type /Pages /Kids [${kids.join(" ")}] /Count ${pages} >>`;
  let out = "%PDF-1.4\n"; const offsets = [];
  objects.forEach((o, i) => { offsets.push(out.length); out += `${i + 1} 0 obj\n${o}\nendobj\n`; });
  const xref = out.length;
  out += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n` + offsets.map((o) => `${String(o).padStart(10, "0")} 00000 n \n`).join("");
  out += `trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
  return out;
}

const maps = { fetches: true, store: "", automatic: 12, cache: 126 };
function mapSettings() {
  return { offlineSummary: "C:\\MockOSM · 3.2 GB", stores: [{ path: "C:\\MockOSM", label: "C:\\MockOSM" }, { path: "C:\\Users\\x\\AppData\\Local\\Trailback\\OSM", label: "이 PC" }],
    storePath: maps.store, placeSummary: "일본·포르투갈 · 410 MB", fetchesFromInternet: maps.fetches,
    automaticLine: maps.automatic ? `${maps.automatic}곳 · 340 MB` : undefined, importedLine: "2개 · 1.1 GB",
    areas: maps.automatic ? [{ id: "a1", title: "교토 주변", detail: "· 42 MB · 자동으로 받음" }, { id: "a2", title: "kansai.osm.pbf", detail: "· 610 MB · 직접 가져옴" }] : [{ id: "a2", title: "kansai.osm.pbf", detail: "· 610 MB · 직접 가져옴" }],
    note: "오프라인 지도에 없는 지역은 GitHub에 올린 Trailback 지도 묶음에서 받고, 없으면 공개 OpenStreetMap 서버에 묻습니다. 묻는 것은 지역의 범위뿐입니다.",
    cacheText: `${maps.cache} MB`, cacheBytes: maps.cache * 1_000_000 };
}

const subjectStore = new Map();
function subjectsOf(photoID) {
  const subjects = subjectStore.get(photoID) ?? [];
  return { subjects, ...(subjects.length ? { line: `사진 속 장소: ${subjects.map((x) => x.name).join(", ")}` } : {}) };
}
const runLog = [];
function runEditMock({ tripID, day, expectedRevisionID }, name) {
  checkRevision(tripID, day, expectedRevisionID);
  runLog.push(name);
  const token = `run-${Date.now()}`; edits.set(token, () => { runLog.push(`${name} undone`); });
  return { ...bumpRevision(tripID, day), cellID: "cell-1", undoToken: token };
}
function fileJob(steps, done) {
  need();
  const jobID = `job-file-${Date.now()}`;
  let n = 0;
  const tick = setInterval(() => {
    if (n < steps.length) { notify("job.progress", { jobID, activity: steps[n], fraction: (n + 1) / (steps.length + 1), canCancel: true }); n++; return; }
    clearInterval(tick);
    notify("job.done", { jobID, outcome: "done", ...done });
  }, 300);
  return { jobID };
}
const mapOffered = new Set();
const mapFetched = new Set();
function mapQuestion() {
  return { title: "지도 7곳을 공개 서버에서 받을까요?", streets: 4, main: 2, ferries: 1, networkAreas: 7, megabytes: 48, minutes: 4,
    message: "거리 4곳 · 철도·주요 도로 2곳 · 페리 1곳 · 약 48 MB · 약 4분\n걷기 경로를 정확히 맞추는 거리 지도부터 받습니다. 받은 지도는 보관함에 남아 다시 받지 않습니다. 경로 주변 지역의 범위만 OpenStreetMap 서버에 보냅니다." };
}

// A job tells its progress with job.progress and ends with job.done, as trailbackd's long work does.
const jobs = new Map();
// Requests to the screen, as trailbackd sends map.snapshot while it makes a book.
const screenRequests = new Map();
let screenSerial = 0;
function askScreen(method, params) {
  const id = `core-${++screenSerial}`;
  return new Promise((resolve) => {
    const timer = setTimeout(() => { screenRequests.delete(id); resolve({ error: { message: "no answer" } }); }, 30_000);
    screenRequests.set(id, (answer) => { clearTimeout(timer); resolve(answer); });
    process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
  });
}
function notify(method, params) { process.stdout.write(JSON.stringify({ jsonrpc: "2.0", method, params }) + "\n"); }
function runJob(activity, finish) {
  const jobID = `job-${jobs.size + 1}`;
  const job = { cancelled: false };
  jobs.set(jobID, job);
  const total = 24;
  let n = 0;
  const tick = setInterval(() => {
    if (job.cancelled) { clearInterval(tick); notify("job.done", { jobID, outcome: "cancelled", status: "가져오기를 멈췄습니다." }); return; }
    n += 3;
    notify("job.progress", { jobID, activity: `${activity} · ${Math.min(n, total)}/${total}`, fraction: Math.min(n, total) / total, canCancel: true });
    if (n >= total) {
      clearInterval(tick);
      finish();
      const added = allPhotos().slice(0, total - 4).map(photoShape);
      const examples = added.slice(0, 5);
      notify("job.done", { jobID, outcome: "done", status: `사진 ${total - 4}장을 추가했습니다.`, report: {
        imported: total - 4, unchanged: 2, deferred: 1, changed: 0, failed: 0, unsupported: 1,
        withCaptureTime: total - 5, withCoordinates: total - 8, withPreview: total - 4,
        issues: ["IMG_2001.MOV: 지원하지 않는 형식", "IMG_2002.HEIC: 내보내는 중이라 보류"],
        examples: examples.map((p) => p.photoID), addedPhotoIDs: added.map((p) => p.photoID), unassignedPhotoID: examples[0]?.photoID, opensNewTrip: false } });
    }
  }, 250);
  return { jobID };
}

const rl = createInterface({ input: process.stdin });
rl.on("line", (line) => {
  if (!line.trim()) return;
  let request;
  try { request = JSON.parse(line); } catch {
    process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "The line is not a JSON-RPC request.", data: { kind: "parse" } } }) + "\n");
    return;
  }
  const { id, method, params } = request;
  // The screen's answer to a request of ours (map.snapshot).
  if (method === undefined && typeof id === "string" && id.startsWith("core-")) {
    const waiting = screenRequests.get(id); screenRequests.delete(id);
    waiting?.(request);
    return;
  }
  let reply;
  try {
    const handler = handlers[method] ?? fail(-32601, "unknownMethod", `Unknown method: ${method}`);
    reply = { jsonrpc: "2.0", id, result: handler(params ?? {}) };
  } catch (error) {
    reply = { jsonrpc: "2.0", id, error: error.rpc ?? { code: -32000, message: String(error), data: { kind: "core" } } };
  }
  if (id !== undefined && id !== null) process.stdout.write(JSON.stringify(reply) + "\n");
});

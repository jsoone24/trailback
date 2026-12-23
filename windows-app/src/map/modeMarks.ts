import type { Map as MapLibreMap, GeoJSONSource } from "maplibre-gl";
import type { MapCollection } from "../core/api";

// 이동 수단 아이콘 (RecallTripMapView's RecallDirectionModeMark, laid out like RecallRouteDirection.marks): along a line whose
// way of travel is known, every second direction mark is the mode's icon in a small circle of the day's colour, standing so it
// faces the way the run goes (RecallStageText.pose). The arrows (trip-arrows) are the other marks. Spacing is in screen
// pixels, so the marks are laid out again after each camera move.

export type ModeKey = "walking" | "cycling" | "road" | "rail" | "flight" | "ferry";

/** The way of travel a line's `mode` property names; nothing for an unknown one (it keeps arrows only). */
export function modeKey(raw: unknown): ModeKey | null {
  if (typeof raw !== "string") return null;
  const m = raw.toLowerCase();
  if (m.includes("walk")) return "walking";
  if (m.includes("cycl") || m.includes("bicy") || m.includes("bike")) return "cycling";
  if (m.includes("rail") || m.includes("train") || m.includes("transit")) return "rail";
  if (m.includes("flight") || m.includes("air") || m.includes("plane")) return "flight";
  if (m.includes("ferry") || m.includes("boat") || m.includes("ship")) return "ferry";
  if (m.includes("road") || m.includes("driv") || m.includes("car") || m.includes("vehicle")) return "road";
  return null;
}

/** RecallStageText.pose: how the mode's symbol stands for a run heading `heading` degrees clockwise from up on screen. */
export function pose(mode: ModeKey, screenHeading: number): { rotation: number; mirrored: boolean } {
  if (!Number.isFinite(screenHeading)) return { rotation: 0, mirrored: false };
  let h = screenHeading % 360;
  if (h < 0) h += 360;
  switch (mode) {
    case "flight": return { rotation: h - 90, mirrored: false };
    case "ferry": return { rotation: 0, mirrored: false };
    // The car's side view faces left at rest: mirrored on a rightward run.
    case "road": return h > 180 ? { rotation: h - 270, mirrored: false } : { rotation: h - 90, mirrored: true };
    default: return h > 180 ? { rotation: h - 270, mirrored: true } : { rotation: h - 90, mirrored: false };
  }
}

/** For the end-to-end checks: lays marks out for a collection handed in directly. */
export const e2eLayout = (map: MapLibreMap, collection: MapCollection) => updateModeMarks(map, collection, false);

export const MARKS_SOURCE = "trip-mode-marks";
export const DISC_LAYER = "trip-mode-disc";
export const GLYPH_LAYER = "trip-mode-glyph";
const SPACING = 110;          // the arrows' spacing on this map (trip-arrows symbol-spacing), as the Mac's 90 is its arrows'
const OVERVIEW_SPACING = 160; // and on the whole-trip map
const MINIMUM = 24;           // arrowheadMinimumPoints (3 x the arrowhead's reach)

const SIZE = 28; // CSS px of the disc's image (the Mac's circle is 24 with a 1.5 outline)

function canvasOf(size: number): [HTMLCanvasElement, CanvasRenderingContext2D] {
  const canvas = document.createElement("canvas");
  canvas.width = canvas.height = size * 2;
  const g = canvas.getContext("2d")!;
  g.scale(2, 2);
  return [canvas, g];
}

function imageData(canvas: HTMLCanvasElement) {
  const data = canvas.getContext("2d")!.getImageData(0, 0, canvas.width, canvas.height);
  return { width: canvas.width, height: canvas.height, data: new Uint8Array(data.data.buffer) };
}

/** The disc as a signed-distance icon, so it takes the day's colour. */
function discImage() {
  const [canvas, g] = canvasOf(SIZE);
  g.fillStyle = "#000";
  g.beginPath(); g.arc(SIZE / 2, SIZE / 2, 12, 0, Math.PI * 2); g.fill();
  return imageData(canvas);
}

/** The white glyph, drawn facing right (the car left, as the Mac's symbols rest), optionally mirrored. */
function glyphImage(mode: ModeKey, mirrored: boolean) {
  const [canvas, g] = canvasOf(SIZE);
  g.translate(SIZE / 2, SIZE / 2);
  const faceLeft = mode === "road";
  if (mirrored !== faceLeft) g.scale(-1, 1);
  g.fillStyle = g.strokeStyle = "#fff";
  g.lineCap = g.lineJoin = "round";
  g.lineWidth = 1.7;
  switch (mode) {
    case "rail": { // the train's side view: a rounded body, a window row, two wheels
      g.beginPath(); g.roundRect(-7, -5.5, 14, 9, 2.5); g.fill();
      g.fillStyle = "rgba(0,0,0,0.35)"; g.fillRect(-5, -3.6, 3, 2.6); g.fillRect(-0.8, -3.6, 3, 2.6); g.fillRect(3.4, -3.6, 2.2, 2.6);
      g.fillStyle = "#fff"; g.beginPath(); g.arc(-3.8, 5.3, 1.3, 0, 7); g.arc(3.8, 5.3, 1.3, 0, 7); g.fill();
      break;
    }
    case "road": { // the car's side view, facing right here (the flip above makes it face left)
      g.beginPath(); g.moveTo(-7.5, 3); g.lineTo(-7, -0.5); g.lineTo(-3.5, -1); g.lineTo(-1.5, -4.5); g.lineTo(3.5, -4.5); g.lineTo(5.5, -1);
      g.lineTo(7.5, -0.2); g.lineTo(7.5, 3); g.closePath(); g.fill();
      g.fillStyle = "rgba(0,0,0,0.35)"; g.beginPath(); g.arc(-4, 3.4, 2.3, 0, 7); g.arc(4, 3.4, 2.3, 0, 7); g.fill();
      g.fillStyle = "#fff"; g.beginPath(); g.arc(-4, 3.4, 1.4, 0, 7); g.arc(4, 3.4, 1.4, 0, 7); g.fill();
      break;
    }
    case "flight": { // the aeroplane from above, nose to the right
      g.beginPath(); g.moveTo(8, 0); g.lineTo(2, -1.4); g.lineTo(-1, -7); g.lineTo(-3, -7); g.lineTo(-1.6, -1.2); g.lineTo(-5.5, -1);
      g.lineTo(-7, -3.2); g.lineTo(-8.2, -3.2); g.lineTo(-7.3, 0); g.lineTo(-8.2, 3.2); g.lineTo(-7, 3.2); g.lineTo(-5.5, 1);
      g.lineTo(-1.6, 1.2); g.lineTo(-3, 7); g.lineTo(-1, 7); g.lineTo(2, 1.4); g.closePath(); g.fill();
      break;
    }
    case "ferry": { // the ship in front view: hull, cabin, funnel
      g.beginPath(); g.moveTo(-8, 1); g.lineTo(8, 1); g.lineTo(5.5, 6); g.lineTo(-5.5, 6); g.closePath(); g.fill();
      g.fillRect(-4.5, -3, 9, 3.4); g.fillRect(-1.5, -6.5, 3, 3.5);
      break;
    }
    case "walking": { // the walker
      g.beginPath(); g.arc(0.5, -6.5, 1.9, 0, 7); g.fill();
      g.beginPath(); g.moveTo(0.5, -4); g.lineTo(-0.5, 1); g.lineTo(-3, 6.5); g.moveTo(-0.5, 1); g.lineTo(3.2, 3.5); g.lineTo(3.4, 6.5);
      g.moveTo(0.5, -3.5); g.lineTo(-3, -1); g.moveTo(0.5, -3.5); g.lineTo(4, -1.2); g.stroke();
      break;
    }
    case "cycling": { // the bicycle
      g.lineWidth = 1.5;
      g.beginPath(); g.arc(-5, 3, 3.4, 0, 7); g.moveTo(8.4, 3); g.arc(5, 3, 3.4, 0, 7); g.stroke();
      g.beginPath(); g.moveTo(-5, 3); g.lineTo(-1, -2.5); g.lineTo(3, -2.5); g.lineTo(5, 3); g.moveTo(-1, -2.5); g.lineTo(0.5, 3); g.lineTo(-5, 3);
      g.moveTo(3, -2.5); g.lineTo(2.2, -5); g.lineTo(4.4, -5); g.moveTo(-2.2, -3.2); g.lineTo(0.2, -3.2); g.stroke();
      break;
    }
  }
  return imageData(canvas);
}

const MODES: ModeKey[] = ["walking", "cycling", "road", "rail", "flight", "ferry"];

/** The "?" of a stretch whose way of travel is not known yet (the Mac's hop badge). */
function questionImage() {
  const [canvas, g] = canvasOf(SIZE);
  g.fillStyle = "#fff"; g.font = "700 17px system-ui, sans-serif"; g.textAlign = "center"; g.textBaseline = "middle";
  g.fillText("?", SIZE / 2, SIZE / 2 + 1);
  return imageData(canvas);
}

export function addModeMarkImages(map: MapLibreMap) {
  if (!map.hasImage("trip-mode-unknown")) map.addImage("trip-mode-unknown", questionImage(), { pixelRatio: 2 });
  if (!map.hasImage("trip-mode-disc")) map.addImage("trip-mode-disc", discImage(), { sdf: true, pixelRatio: 2 });
  for (const mode of MODES) for (const mirrored of [false, true]) {
    const id = `trip-mode-${mode}${mirrored ? "-flip" : ""}`;
    if (!map.hasImage(id)) map.addImage(id, glyphImage(mode, mirrored), { pixelRatio: 2 });
  }
}

export function addModeMarkLayers(map: MapLibreMap) {
  if (map.getSource(MARKS_SOURCE)) return;
  addModeMarkImages(map);
  map.addSource(MARKS_SOURCE, { type: "geojson", data: { type: "FeatureCollection", features: [] } });
  // Above the arrows (trip-arrows is added first): where an icon stands, the arrow that would touch it gives way.
  map.addLayer({ id: DISC_LAYER, type: "symbol", source: MARKS_SOURCE,
    layout: { "icon-image": "trip-mode-disc", "icon-size": 1, "icon-rotation-alignment": "viewport", "icon-pitch-alignment": "viewport",
      "icon-allow-overlap": true, "icon-ignore-placement": false },
    paint: { "icon-halo-width": 1.5 } });
  map.addLayer({ id: GLYPH_LAYER, type: "symbol", source: MARKS_SOURCE,
    layout: { "icon-image": ["get", "image"], "icon-size": 1, "icon-rotate": ["get", "rotation"], "icon-rotation-alignment": "viewport",
      "icon-pitch-alignment": "viewport", "icon-allow-overlap": true, "icon-ignore-placement": true } });
}

type Pt = { x: number; y: number };

/** One run (all the pieces of a line, in order): its marks at an even screen spacing, like RecallRouteDirection.marks. */
function marksAlong(parts: Pt[][], spacing: number): { at: Pt; heading: number; icon: boolean }[] {
  const pieces = parts.map((points) => {
    const lengths: number[] = [];
    for (let i = 0; i + 1 < points.length; i++) lengths.push(Math.hypot(points[i + 1].x - points[i].x, points[i + 1].y - points[i].y));
    return { points, lengths };
  });
  const total = pieces.reduce((sum, p) => sum + p.lengths.reduce((a, b) => a + b, 0), 0);
  if (!(total > 0)) return [];
  const at = (distance: number) => {
    let left = distance;
    for (const piece of pieces) {
      for (let i = 0; i < piece.lengths.length; i++) {
        if (piece.lengths[i] === 0) continue;
        if (left <= piece.lengths[i]) {
          const a = piece.points[i], b = piece.points[i + 1], t = left / piece.lengths[i];
          return { at: { x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t },
            heading: (Math.atan2(b.x - a.x, -(b.y - a.y)) * 180) / Math.PI };
        }
        left -= piece.lengths[i];
      }
    }
    return null;
  };
  const phase = 0.5;
  if (total < spacing) {
    if (total < MINIMUM) return [];
    const mid = at(total / 2);
    return mid ? [{ ...mid, icon: true }] : [];
  }
  const count = Math.max(1, Math.ceil(total / spacing - phase));
  const middle = Math.min(count - 1, Math.max(0, Math.round(total / 2 / spacing - phase)));
  const result: { at: Pt; heading: number; icon: boolean }[] = [];
  for (let k = 0; k < count; k++) {
    const place = at((k + phase) * spacing);
    if (!place) continue;
    // Fewer than three marks along the run: no alternation, the one nearest the middle is the icon.
    result.push({ ...place, icon: count < 3 ? k === middle : k % 2 === 1 });
  }
  return result;
}

/** Lays the mode icons out for the camera now and hands them to the marks source. */
export function updateModeMarks(map: MapLibreMap, collection: MapCollection | null, overview: boolean) {
  const source = map.getSource(MARKS_SOURCE) as GeoJSONSource | undefined;
  if (!source) return;
  const features: GeoJSON.Feature[] = [];
  const spacing = overview ? OVERVIEW_SPACING : SPACING;
  for (const f of collection?.features ?? []) {
    const p = f.properties as { kind?: string; style?: string; mode?: string; day?: number } | null;
    if (p?.kind !== "line" || p.style === "unknown") continue;
    const mode = modeKey(p.mode);
    if (!mode) {
      // Not known yet: one "?" in the middle of the line, where a click offers the ways of travel.
      if (p.mode !== "unknown") continue;
      const g0 = f.geometry as { type: string; coordinates: any };
      const ls: number[][][] = g0.type === "LineString" ? [g0.coordinates] : g0.type === "MultiLineString" ? g0.coordinates : [];
      const m = marksAlong(ls.map((line) => line.map(([lng, lat]) => map.project([lng, lat]))), 1e9)[0];
      if (m) {
        const ll = map.unproject([m.at.x, m.at.y]);
        features.push({ type: "Feature", geometry: { type: "Point", coordinates: [ll.lng, ll.lat] },
          properties: { image: "trip-mode-unknown", rotation: 0, ...(p.day === undefined ? {} : { day: p.day }) } });
      }
      continue;
    }
    const g = f.geometry as { type: string; coordinates: any };
    const lines: number[][][] = g.type === "LineString" ? [g.coordinates] : g.type === "MultiLineString" ? g.coordinates : [];
    const parts = lines.map((line) => line.map(([lng, lat]) => map.project([lng, lat])));
    for (const mark of marksAlong(parts, spacing)) {
      if (!mark.icon) continue;
      const lngLat = map.unproject([mark.at.x, mark.at.y]);
      const stance = pose(mode, mark.heading);
      features.push({ type: "Feature", geometry: { type: "Point", coordinates: [lngLat.lng, lngLat.lat] },
        properties: { image: `trip-mode-${mode}${stance.mirrored ? "-flip" : ""}`, rotation: stance.rotation, ...(p.day === undefined ? {} : { day: p.day }) } });
    }
  }
  source.setData({ type: "FeatureCollection", features });
}

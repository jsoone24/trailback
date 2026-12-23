import { locale } from "../i18n/index";
import { useCallback, useEffect, useRef, useState } from "react";
import * as maplibregl from "maplibre-gl";
import { type GeoJSONSource, type LngLatBoundsLike, type Map as MapLibreMap } from "maplibre-gl";
import "maplibre-gl/dist/maplibre-gl.css";
import { platform } from "../platform";
import { loadThumb } from "../ui/Thumb";
import { MapSearch } from "./MapSearch";
import { PhotoHoverPreview, previewSize, type PreviewPhoto } from "./PhotoHoverPreview";
import workerURL from "maplibre-gl/dist/maplibre-gl-worker.mjs?url";
import type { DayColors, DaySummary, MapCollection, MapViewport, PhotoGroup, PlacesResult } from "../core/api";
import { showMenu } from "../ui/ContextMenu";
import { PHOTO_DISPLAY_TITLES, offeredPhotoDisplays, onPhotoDisplayChange, setPhotoDisplay, shownPhotoDisplay,
  storedPhotoDisplay, type PhotoDisplay } from "./photoDisplay";
import { currentTileSource, plainStyle } from "./tiles";
import { cachedURL, installTileCache } from "./tileCache";
import type { Drawing } from "./RouteDrawing";
import { DISC_LAYER, GLYPH_LAYER, addModeMarkLayers, updateModeMarks } from "./modeMarks";
import { LINE, dash, dayColor, dayColorExpression, unknownLineColor, type Ground } from "./lineStyle";

interface Props {
  collection: MapCollection | null;
  days: DaySummary[];
  severalDaysColor?: DayColors;
  /** The day shown; its colour marks the photos. */
  day?: DaySummary;
  /** [west, south, east, north] to frame when the collection changes. */
  bounds: [number, number, number, number] | null;
  dark: boolean;
  selectedPhotoID: string | null;
  /** 지도에서 보기 (RecallPhotoMapJump): a photo's menu asks the map to go to it; a new `token` counts as a new ask. */
  /** A photo dragged from the itinerary and dropped on the map (RecallTripMapView.dropDestination): it takes that place. */
  onDropPhotos?(photoIDs: string[], longitude: number, latitude: number): void;
  /** The expansion capsule's 한 곳으로 모으기 / 나눠 보기 / 앱 판단으로 되돌리기 (map.setBundleShape). */
  onSetBundle?(bundleID: string, choice: "gather" | "spread" | "app"): void;
  /** 지도에서 위치 옮기기 for a place without photos: the next click on the map says where it goes. */
  pickPoint?: { label: string; pick(longitude: number, latitude: number): void; cancel(): void } | null;
  focusPhoto?: { photoID: string; token: number; point?: [number, number] } | null;
  onSelectPhoto(photoID: string | null): void;
  /** A line or photo of another day was clicked (the whole-trip map). */
  onSelectDay?(dayNumber: number): void;
  /** 지도에서 위치 추가: right-click on the map offers a place without a photo there. */
  onAddPlaceAt?(point: { latitude: number; longitude: number }): void;
  /** A line was clicked: the itinerary shows the move or stretch it stands for (RecallTripMapView.revealLine). */
  onRevealLine?(line: { start: string; end: string; day?: number; movementID?: string }): void;
  /** Takes the toolbar's place inside the map, top left (the map mode switch). */
  label?: string;
  /** The whole-trip map: no photo dots, and a click on another day's photos opens that day. */
  overview?: boolean;
  /** The core's photo groups for the camera now (map.photoGroups). Without it the map shows every photo as a dot. */
  loadGroups?(viewport: MapViewport): Promise<PhotoGroup[]>;
  /** Changes when an edit may have moved photos between groups (a bundle's shape, a photo's place): the groups are asked for again. */
  groupsRevision?: number;
  /** places.search for 지도에서 장소 찾기; without it the map has no search field. */
  searchPlaces?(text: string, viewport: { latitude: number; longitude: number; latitudeSpan: number; longitudeSpan: number }): Promise<PlacesResult>;
  /** 이 근처 사진 보기: the trip's photos near a found place. */
  onShowPhotos?(photoIDs: string[]): void;
  /** This map's field takes Ctrl+F (보기 > 지도에서 장소 찾기). */
  takesFind?: boolean;
  /** A stretch of time asked for from the itinerary (a hop's row): framed, its lines lit until another is chosen. */
  spanFocus?: SpanFocus | null;
  /** The whole-trip map's 표시할 일차 고르기: the day numbers it gathers (null: every day). */
  includedDays?: number[] | null;
  onIncludedDays?(days: number[] | null): void;
  /** 옮기기 상태 (RecallMapPlacingPanel): the photos being placed on this map. */
  placing?: Placing | null;
  /** 경로 그리기 on this map, and its row under the map. */
  drawing?: Drawing | null;
  editPanel?: React.ReactNode;
  /** 도로 후보: lines of [lon, lat] drawn dashed over the map, and a frame to fit when `fit.key` changes. */
  roadLegs?: [number, number][][];
  roadFit?: { key: number; box: [number, number, number, number] } | null;
  /** The photos of a spot under the pointer, with their cached thumbnails (RecallMapPhotoHoverPreview). */
  previewPhotos?(group: PhotoGroup): Promise<PreviewPhoto[]>;
  /** A double click on a photo: its day in the itinerary, the photo shown large. */
  onOpenPhoto?(photoID: string, day?: number): void;
  /** 연결한 장소·랜드마크 (map.places): the pins for this map; without it the menu has no such item. */
  loadPlaces?(): Promise<PlacePin[]>;
}

/** 연결한 장소·랜드마크 (map.places): a place's pin and its visits (dateLine/day filled in by the screen). */
export interface PlacePin {
  title: string;
  coordinates: [number, number];
  photoCount: number;
  visits: { id: string; title: string; basis?: string; photoIDs: string[]; start: string; end: string; dateLine?: string; day?: number; context?: { headline: string; details: string[] } }[];
}

/** 지도에서 위치 옮기기: the photos, how many were moved, and what a drag or click does. */
export interface Placing {
  photoIDs: string[];
  movedCount: number;
  place(photoIDs: string[], longitude: number, latitude: number): void;
  restore(photoIDs: string[]): void;
  done(): void;
}

/** ArchiveStore.MapSpanFocus: the times are ISO, a new token asks again. */
export interface SpanFocus { start: string; end: string; token: number }

// MapLibre 6 ships its worker as its own module; the bundler gives it a URL.
maplibregl.setWorkerUrl(workerURL);

const SOURCE = "trip";
const GLOW = "trip-glow";
const MOVED = "trip-moved";

/** The ring where a photo was recorded and the dashed move to its icon (RecallMovedPhotos.Mark), only while the ring stands
 *  clear of the icon at this zoom; nothing for a photo that sits where it was recorded. */
export function movedMark(map: maplibregl.Map, feature: any): any[] {
  const rec = feature?.properties;
  if (!feature || typeof rec?.recordedLatitude !== "number" || typeof rec?.recordedLongitude !== "number" || rec.placement === "recorded") return [];
  const placed = feature.geometry.coordinates as [number, number], recorded: [number, number] = [rec.recordedLongitude, rec.recordedLatitude];
  const a = map.project(placed), b = map.project(recorded);
  if (Math.hypot(a.x - b.x, a.y - b.y) < 14) return [];
  return [
    { type: "Feature", properties: {}, geometry: { type: "LineString", coordinates: [recorded, placed] } },
    { type: "Feature", properties: {}, geometry: { type: "Point", coordinates: recorded } },
  ];
}
/** RecallMapStyle.fitInset: the least room between what a fit frames and the map's edge. */
const FIT_INSET = 24;
/** The photo dot, with its ring. */
const PHOTO_RADIUS = 7;
/** The legend's height with its gap from the map's bottom edge. */
const LEGEND_HEIGHT = 34;

/** Writes place names in the screen's language where the map data has them, the original otherwise. */
function localizeLabels(map: MapLibreMap, language: string) {
  for (const layer of map.getStyle().layers ?? []) {
    if (layer.type !== "symbol") continue;
    const field = map.getLayoutProperty(layer.id, "text-field");
    if (!field) continue;
    const text = JSON.stringify(field);
    if (!text.includes("name")) continue;
    map.setLayoutProperty(layer.id, "text-field", ["coalesce", ["get", `name:${language}`], ["get", "name"]]);
  }
}

const INFERRED_LAYERS = ["trip-inferred", "trip-inferred-shown", "trip-inferred-other"];
/** Which inferred lines each width layer holds; `shown` is the number of the day on screen (-1: none). */
function inferredFilter(layer: string, shown: number): any {
  const base = ["all", ["==", ["get", "kind"], "line"], ["in", ["get", "style"], ["literal", ["inferred", "flight"]]]];
  const routeLike = ["all", ["==", ["get", "style"], "inferred"], ["has", "movementID"]];
  const onShown = ["all", routeLike, ["!=", ["get", "mode"], "rail"], ["==", ["get", "day"], shown]];
  if (layer === "trip-inferred-shown") return [...base, onShown];
  if (layer === "trip-inferred-other") return [...base, routeLike, ["!", onShown]];
  return [...base, ["!", routeLike]];
}
const LINE_LAYERS = ["trip-observed", ...INFERRED_LAYERS, "trip-unknown", "trip-hit"];

function addTripLayers(map: MapLibreMap) {
  if (map.getSource(SOURCE)) return;
  map.addSource(SOURCE, { type: "geojson", data: { type: "FeatureCollection", features: [] } });
  const lineLayout = { "line-join": "round" as const };
  map.addLayer({ id: "trip-unknown", type: "line", source: SOURCE,
    filter: ["all", ["==", ["get", "kind"], "line"], ["==", ["get", "style"], "unknown"]],
    layout: { ...lineLayout, "line-cap": "round" },
    paint: { "line-width": LINE.unknownWidth, "line-dasharray": dash(LINE.unknownDash, LINE.unknownWidth) } });
  // Inferred lines: the Mac draws a route at 2.2 on the shown day and 1.6 elsewhere (a train ride always 1.6), the connectors
  // between photos at 2.0. A dash length in MapLibre is counted in line widths, so each width is a layer of its own; the
  // filters that depend on the shown day are set in paintTripLayers.
  for (const [id, width] of [["trip-inferred", LINE.inferredWidth], ["trip-inferred-shown", LINE.selectedWidth], ["trip-inferred-other", LINE.confirmedWidth]] as const) {
    map.addLayer({ id, type: "line", source: SOURCE, filter: inferredFilter(id, -1), layout: { ...lineLayout, "line-cap": "butt" },
      paint: { "line-width": width, "line-dasharray": dash(LINE.inferredDash, width) } });
  }
  map.addLayer({ id: "trip-observed", type: "line", source: SOURCE,
    filter: ["all", ["==", ["get", "kind"], "line"], ["==", ["get", "style"], "observed"]],
    layout: { ...lineLayout, "line-cap": "round" },
    paint: { "line-width": LINE.confirmedWidth } });
  // 이동 방향: chevrons along the lines, in each line's day colour (RecallMapDirectionRequest, laid out by MapLibre).
  if (!map.hasImage("trip-arrow")) map.addImage("trip-arrow", arrowImage(), { sdf: true, pixelRatio: 2 });
  map.addLayer({ id: "trip-arrows", type: "symbol", source: SOURCE,
    filter: ["all", ["==", ["get", "kind"], "line"], ["!=", ["get", "style"], "unknown"]],
    layout: { "symbol-placement": "line", "symbol-spacing": 110, "icon-image": "trip-arrow", "icon-size": 1,
      "icon-rotation-alignment": "map", "icon-allow-overlap": false, "icon-padding": 2 },
    paint: { "icon-halo-width": 1.2 } });
  // 이동 수단 아이콘: the mode's icon in a circle of the day's colour, every second mark along a line of known travel.
  addModeMarkLayers(map);
  // A wide, invisible line under the pointer's reach: the drawn lines are 1.6 to 2.2 px wide and would otherwise have to be
  // hit exactly (hover cursor, day label, click).
  map.addLayer({ id: "trip-hit", type: "line", source: SOURCE, filter: ["==", ["get", "kind"], "line"],
    layout: { "line-join": "round", "line-cap": "round" }, paint: { "line-width": 14, "line-color": "#000", "line-opacity": 0.003 } });
  // The lit stretch (SpanGlow): a halo and the line in its day's colour, over the routes, under the photos.
  map.addSource(GLOW, { type: "geojson", data: { type: "FeatureCollection", features: [] } });
  map.addLayer({ id: "trip-glow-halo", type: "line", source: GLOW, layout: { "line-join": "round", "line-cap": "round" },
    paint: { "line-width": 12, "line-color": "#ffd60a", "line-opacity": 0.6 } });
  map.addLayer({ id: "trip-glow", type: "line", source: GLOW, layout: { "line-join": "round", "line-cap": "round" },
    paint: { "line-width": 4 } });
  // The stretch's start and end (RecallTripMapView's highlighted-run ticks).
  map.addLayer({ id: "trip-glow-ticks", type: "circle", source: GLOW, filter: ["==", ["geometry-type"], "Point"],
    paint: { "circle-radius": 5, "circle-color": "#ffffff", "circle-stroke-width": 2.5, "circle-stroke-color": "#ffd60a" } });
  // A moved photo looked at (RecallMovedPhotos.Mark): a ring where it was recorded and the move to its icon, in dashes.
  map.addSource(MOVED, { type: "geojson", data: { type: "FeatureCollection", features: [] } });
  map.addLayer({ id: "trip-moved-line", type: "line", source: MOVED, filter: ["==", ["geometry-type"], "LineString"],
    layout: { "line-cap": "round" }, paint: { "line-width": 1.2, "line-color": "#8e8e93", "line-dasharray": [1.7, 2.5] } });
  map.addLayer({ id: "trip-moved-ring", type: "circle", source: MOVED, filter: ["==", ["geometry-type"], "Point"],
    paint: { "circle-radius": 4.5, "circle-color": "#ffffff", "circle-opacity": 0.7, "circle-stroke-width": 1.5, "circle-stroke-color": "#8e8e93" } });
  map.addLayer({ id: "trip-photos", type: "circle", source: SOURCE,
    filter: ["all", ["==", ["get", "kind"], "photo"], ["!=", ["get", "placement"], "unreachable"]],
    paint: { "circle-radius": 5, "circle-stroke-width": 1.5 } });
  map.addLayer({ id: "trip-photo-selected", type: "circle", source: SOURCE,
    filter: ["==", ["get", "photoID"], ""],
    paint: { "circle-radius": 9, "circle-color": "rgba(0,0,0,0)", "circle-stroke-width": 3, "circle-stroke-color": "#14a5a0" } });
}

/** A small chevron pointing along the line (east), drawn once as a signed-distance icon so it takes any colour. */
function arrowImage() {
  const size = 24, canvas = document.createElement("canvas");
  canvas.width = canvas.height = size;
  const g = canvas.getContext("2d")!;
  g.strokeStyle = "#000"; g.lineWidth = 4; g.lineCap = "round"; g.lineJoin = "round";
  g.beginPath(); g.moveTo(8, 5); g.lineTo(16, 12); g.lineTo(8, 19); g.stroke();
  const data = g.getImageData(0, 0, size, size);
  return { width: size, height: size, data: new Uint8Array(data.data.buffer) };
}

function paintTripLayers(map: MapLibreMap, props: Props) {
  const ground: Ground = props.dark ? "dark" : "light";
  const colors = dayColorExpression(props.days, props.severalDaysColor, ground);
  for (const id of INFERRED_LAYERS) map.setPaintProperty(id, "line-color", colors);
  const shownNumber = props.day?.number ?? -1;
  for (const id of INFERRED_LAYERS) map.setFilter(id, inferredFilter(id, shownNumber));
  map.setPaintProperty("trip-observed", "line-color", colors);
  const shownDay = props.day?.number;
  map.setPaintProperty("trip-observed", "line-width", shownDay === undefined ? LINE.confirmedWidth
    : ["case", ["==", ["get", "day"], shownDay], LINE.selectedWidth, LINE.confirmedWidth] as any);
  map.setPaintProperty("trip-unknown", "line-color", unknownLineColor(props.dark));
  map.setPaintProperty("trip-arrows", "icon-color", colors as any);
  map.setPaintProperty("trip-arrows", "icon-halo-color", props.dark ? "#1e1f22" : "#ffffff");
  if (map.getLayer(DISC_LAYER)) {
    map.setPaintProperty(DISC_LAYER, "icon-color", colors as any);
    map.setPaintProperty(DISC_LAYER, "icon-halo-color", props.dark ? "#1e1f22" : "#ffffff");
  }
  // A photo takes its day's colour; on a day's map, the day's.
  const color = dayColorExpression(props.days, props.severalDaysColor, ground, dayColor(props.day, ground));
  const ring = props.dark ? "#1e1f22" : "#ffffff";
  // A photo placed by the app between others is drawn hollow, one with its own position filled.
  map.setPaintProperty("trip-photos", "circle-color", ["case", ["==", ["get", "placement"], "estimated"], ring, color] as any);
  map.setPaintProperty("trip-photos", "circle-stroke-color", ["case", ["==", ["get", "placement"], "estimated"], color, ring] as any);
}

export function MapView(props: Props) {
  const container = useRef<HTMLDivElement>(null);
  const mapRef = useRef<MapLibreMap | null>(null);
  const propsRef = useRef(props);
  propsRef.current = props;
  const [ready, setReady] = useState(0);
  const fitRef = useRef<{ bounds: Props["bounds"]; held: boolean }>({ bounds: props.bounds, held: true });

  // MapLibre's own credit links (ⓘ) are target=_blank anchors; the webview opens nothing for them, so send them to the browser.
  useEffect(() => {
    const el = container.current; if (!el) return;
    const onClick = (e: MouseEvent) => {
      const link = (e.target as Element | null)?.closest?.(".maplibregl-ctrl-attrib a") as HTMLAnchorElement | null;
      if (!link || !/^https?:\/\//i.test(link.href)) return;
      e.preventDefault(); e.stopPropagation(); void platform.openUrl(link.href).catch(() => {});
    };
    el.addEventListener("click", onClick, true);
    // The photo pins are one Tab stop with the arrow keys moving among them: dozens of pins would otherwise stand between
    // the map and the itinerary for the Tab key.
    const pins = () => Array.from(el.querySelectorAll<HTMLElement>("button.map-photo-pin, button.map-photo-icon"));
    const settle = () => {
      const all = pins(); if (all.length === 0) return;
      const current = all.find((p) => p.tabIndex === 0) ?? all[0];
      for (const p of all) { const want = p === current ? 0 : -1; if (p.tabIndex !== want) p.tabIndex = want; }
    };
    const watcher = new MutationObserver(settle); watcher.observe(el, { childList: true, subtree: true });
    const onKey = (e: KeyboardEvent) => {
      const here = (e.target as Element | null)?.closest?.("button.map-photo-pin, button.map-photo-icon") as HTMLElement | null;
      if (!here) return;
      const step = e.key === "ArrowRight" || e.key === "ArrowDown" ? 1 : e.key === "ArrowLeft" || e.key === "ArrowUp" ? -1 : 0;
      if (!step) return;
      const all = pins(); const next = all[(all.indexOf(here) + step + all.length) % all.length];
      if (!next || next === here) return;
      e.preventDefault(); e.stopPropagation();
      here.tabIndex = -1; next.tabIndex = 0; next.focus();
    };
    el.addEventListener("keydown", onKey, true);
    settle();
    return () => { el.removeEventListener("click", onClick, true); el.removeEventListener("keydown", onKey, true); watcher.disconnect(); };
  }, []);
  // One map for the screen's life; the style is swapped when the appearance changes.
  useEffect(() => {
    const source = currentTileSource();
    installTileCache();
    const map = new maplibregl.Map({
      container: container.current!,
      transformRequest: (url) => ({ url: cachedURL(url) }),
      style: props.dark ? source.dark : source.light,
      attributionControl: { compact: true },
      dragRotate: false,
      pitchWithRotate: false,
      bounds: props.bounds ?? undefined,
      fitBoundsOptions: { padding: FIT_INSET },
      // Hangul and CJK names come from the style's glyph server like every other script, not from a
      // system font: Linux without CJK fonts otherwise draws them as empty boxes.
      localIdeographFontFamily: false,
    });
    map.touchZoomRotate.disableRotation();
    map.addControl(new maplibregl.NavigationControl({ showCompass: false }), "bottom-right");
    map.addControl(new maplibregl.ScaleControl({ unit: "metric" }), "bottom-left");
    let fellBack = false;
    map.on("error", (event: { error?: { message?: string } }) => {
      // The background could not be fetched (offline, or the tile service is down): keep the routes.
      if (!fellBack && !map.isStyleLoaded() && String(event.error?.message ?? "").match(/fetch|network|style/i)) {
        fellBack = true;
        map.setStyle(plainStyle(propsRef.current.dark));
      }
    });
    // The data credit starts folded to its (i) button, so it does not cover the legend or the route.
    map.once("load", () => container.current?.querySelector(".maplibregl-ctrl-attrib")?.classList.remove("maplibregl-compact-show"));
    map.on("style.load", () => {
      localizeLabels(map, navigator.language.split("-")[0] || "ko");
      addTripLayers(map);
      setReady((n) => n + 1);
    });
    map.on("click", "trip-photos", (event: maplibregl.MapLayerMouseEvent) => {
      const id = event.features?.[0]?.properties?.photoID as string | undefined;
      propsRef.current.onSelectPhoto(id ?? null);
    });
    // One click on lines: where several overlap (a road gone along more than once, two moves on one road), the
    // pointer's click lists them as a menu, as the Mac's pass menu does; a single line reveals its move at once.
    map.on("click", (event: maplibregl.MapMouseEvent) => {
      const pick = propsRef.current.pickPoint;
      if (pick) { pick.pick(event.lngLat.lng, event.lngLat.lat); return; }
      const layers = LINE_LAYERS.filter((l) => map.getLayer(l));
      if (layers.length === 0) return;
      const box: [maplibregl.PointLike, maplibregl.PointLike] = [[event.point.x - 5, event.point.y - 5], [event.point.x + 5, event.point.y + 5]];
      if (map.queryRenderedFeatures(box, { layers: ["trip-photos"].filter((l) => map.getLayer(l)) }).length > 0) return;
      const seen = new Set<string>();
      const hits: { start: string; end: string; day?: number; movementID?: string }[] = [];
      for (const f of map.queryRenderedFeatures(box, { layers })) {
        const p = f.properties as { start?: string; end?: string; day?: number; movementID?: string } | null;
        if (!p?.start || !p?.end) continue;
        const key = `${p.movementID ?? ""}|${p.start}|${p.end}`;
        if (seen.has(key)) continue;
        seen.add(key);
        hits.push({ start: p.start, end: p.end, day: typeof p.day === "number" ? p.day : undefined, movementID: p.movementID });
      }
      const props = propsRef.current;
      if (hits.length === 0) {
        const day = map.queryRenderedFeatures(box, { layers }).map((f) => (f.properties as { day?: number } | null)?.day).find((d) => typeof d === "number");
        if (day !== undefined) props.onSelectDay?.(day);
        return;
      }
      if (!props.onRevealLine) { if (hits[0].day !== undefined) props.onSelectDay?.(hits[0].day); return; }
      if (hits.length === 1) { props.onRevealLine(hits[0]); return; }
      const clock = (iso: string) => new Date(iso).toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit", hour12: false, timeZone: props.day?.timeZoneID });
      hits.sort((a, b) => a.start.localeCompare(b.start));
      showMenu(event.originalEvent.clientX, event.originalEvent.clientY, hits.map((h) => ({
        title: `${props.overview && h.day ? `${h.day}일차 · ` : ""}${clock(h.start)} → ${clock(h.end)}`,
        run: () => propsRef.current.onRevealLine?.(h),
      })));
    });
    map.on("contextmenu", (event: { lngLat: { lat: number; lng: number }; originalEvent: MouseEvent }) => {
      const add = propsRef.current.onAddPlaceAt;
      if (!add) return;
      event.originalEvent.preventDefault();
      showMenu(event.originalEvent.clientX, event.originalEvent.clientY, [{ title: "여기에 장소 추가…", run: () => add({ latitude: event.lngLat.lat, longitude: event.lngLat.lng }) }]);
    });
    for (const layer of LINE_LAYERS) {
      map.on("mouseenter", layer, () => { if (propsRef.current.onRevealLine) map.getCanvas().style.cursor = "pointer"; });
      map.on("mouseleave", layer, () => { map.getCanvas().style.cursor = ""; });
    }
    map.on("mouseenter", "trip-photos", () => { map.getCanvas().style.cursor = "pointer"; });
    map.on("mouseleave", "trip-photos", () => { map.getCanvas().style.cursor = ""; });
    // Until the owner pans or zooms, the map keeps its fit when it changes size (RecallMapStyle.fittedRect:
    // a fit made before the map has its size is framed again when the size arrives).
    map.on("movestart", (event: { originalEvent?: Event }) => { if (event.originalEvent) fitRef.current.held = false; });
    mapRef.current = map;
    // The end-to-end checks reach the map through this, only when the page asks for it with ?e2e.
    if (new URLSearchParams(location.search).has("e2e")) (window as unknown as { __trailbackMap?: MapLibreMap }).__trailbackMap = map;
    // Dev-only handle for the soak test; not in the packaged build.
    if (import.meta.env.DEV) (window as unknown as { __tbMap?: MapLibreMap }).__tbMap = map;
    const resize = new ResizeObserver(() => {
      map.resize();
      if (fitRef.current.held) fit(map, fitRef.current.bounds);
    });
    resize.observe(container.current!);
    return () => { resize.disconnect(); map.remove(); mapRef.current = null; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    const map = mapRef.current;
    if (!map) return;
    const source = currentTileSource();
    map.setStyle(props.dark ? source.dark : source.light);
  }, [props.dark]);

  // 설정 ▸ 배경 지도 changed: the new background, the routes laid on it again (style.load).
  useEffect(() => {
    const changed = () => {
      const map = mapRef.current;
      if (!map) return;
      const source = currentTileSource();
      map.setStyle(propsRef.current.dark ? source.dark : source.light);
    };
    window.addEventListener("trailback:tiles", changed);
    return () => window.removeEventListener("trailback:tiles", changed);
  }, []);

  // 지도 표시 > 기록된 위치 트랙: the recorded track is the observed line, drawn unless the owner turns it off.
  const trackKey = `recall.${props.overview ? "overview" : "day"}.track`;
  const [showsTrack, setShowsTrack] = useState(() => localStorage.getItem(trackKey) !== "false");
  const hasTrack = (props.collection?.features ?? []).some((f) => (f.properties as { recorded?: boolean } | null)?.recorded === true);

  // New lines and photos, and the frame around them.
  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready || !map.getSource(SOURCE)) return;
    const collection = props.collection ?? { type: "FeatureCollection" as const, features: [] };
    (map.getSource(SOURCE) as GeoJSONSource).setData(showsTrack ? collection
      : { ...collection, features: collection.features.filter((f) => (f.properties as { recorded?: boolean } | null)?.recorded !== true) });
    paintTripLayers(map, props);
  }, [ready, props.collection, props.days, props.severalDaysColor, props.day, props.dark, showsTrack]);

  useEffect(() => {
    const map = mapRef.current;
    fitRef.current = { bounds: props.bounds, held: true };
    if (map) fit(map, props.bounds);
  }, [props.bounds?.join(",")]);

  // 보기 > 지도 전체 보기 (Ctrl+0): frame the whole again.
  useEffect(() => {
    const command = (e: Event) => {
      const map = mapRef.current;
      if ((e as CustomEvent).detail !== "fitMap" || !map) return;
      fitRef.current = { bounds: fitRef.current.bounds, held: true };
      fit(map, fitRef.current.bounds);
    };
    window.addEventListener("trailback:command", command);
    return () => window.removeEventListener("trailback:command", command);
  }, []);

  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready || !map.getLayer("trip-photo-selected")) return;
    map.setFilter("trip-photo-selected", ["all", ["==", ["get", "kind"], "photo"], ["==", ["get", "photoID"], props.selectedPhotoID ?? ""]]);
  }, [ready, props.selectedPhotoID]);

  // The selected photo, when the app placed it away from where it was recorded: the ring and the dashes, at a zoom
  // where the ring stands clear of the icon (further out the icon's own label tells the move).
  useEffect(() => {
    const map = mapRef.current;
    const source = map?.getSource(MOVED) as GeoJSONSource | undefined;
    if (!map || !ready || !source) return;
    const feature = props.selectedPhotoID
      ? (props.collection?.features as any[] | undefined)?.find((x) => x.properties?.kind === "photo" && x.properties.photoID === props.selectedPhotoID && x.geometry?.type === "Point")
      : undefined;
    const draw = () => source.setData({ type: "FeatureCollection", features: movedMark(map, feature) });
    draw();
    map.on("zoomend", draw);
    return () => { map.off("zoomend", draw); };
  }, [ready, props.selectedPhotoID, props.collection]);

  // A hop's row asked for its stretch (RecallTripMapView.focusSpan): the lines that overlap its times and
  // the photos taken in them are framed, and the lines glow, settling after a moment to a steady
  useEffect(() => {
    const map = mapRef.current, ask = props.focusPhoto;
    if (!map || !ready || !ask) return;
    if (ask.point) { map.easeTo({ center: ask.point, zoom: Math.max(map.getZoom(), 15), duration: 400 }); return; }
    if (!props.collection) return;
    const f = (props.collection.features as any[]).find((x) => x.properties?.kind === "photo" && x.properties.photoID === ask.photoID && x.geometry?.type === "Point");
    if (f) map.easeTo({ center: f.geometry.coordinates as [number, number], zoom: Math.max(map.getZoom(), 15), duration: 400 });
  }, [props.focusPhoto?.token]);
  // highlight that stays until another stretch or day is chosen.
  const [glow, setGlow] = useState<{ token: number; parts: number[][][] } | null>(null);
  useEffect(() => {
    const map = mapRef.current, focus = props.spanFocus;
    if (!map || !ready || !focus || !props.collection) return;
    const from = Date.parse(focus.start) - 1000, to = Date.parse(focus.end) + 1000;
    if (!(to >= from)) return;
    const parts: number[][][] = [], points: number[][] = [];
    for (const f of props.collection.features as any[]) {
      const p = f.properties ?? {}, g = f.geometry;
      if (p.kind === "line" && g) {
        const start = Date.parse(p.start), end = Date.parse(p.end);
        if (!(start <= to && end >= from)) continue;
        // A line inside the stretch, or a flight, is taken whole. The Mac cuts a longer line to its records
        // in the stretch; the core's lines carry no times per point, so one that only touches an end of the
        // stretch (a line between the photos before or after) is left out, and one reaching into it kept.
        const inside = start >= from && end <= to;
        if (!inside && p.style !== "flight" && Math.min(end, to) - Math.max(start, from) <= 2000) continue;
        const lines: number[][][] = g.type === "LineString" ? [g.coordinates] : g.type === "MultiLineString" ? g.coordinates : [];
        for (const line of lines) if (line.length >= 2) { parts.push(line); points.push(...line); }
      } else if (p.kind === "photo" && g?.type === "Point" && p.placement !== "unreachable") {
        const time = Date.parse(p.time);
        if (time >= from && time <= to) points.push(g.coordinates);
      }
    }
    if (!points.length) return;
    const lons = points.map((c) => c[0]), lats = points.map((c) => c[1]);
    fitRef.current = { bounds: fitRef.current.bounds, held: false };
    fit(map, [Math.min(...lons), Math.min(...lats), Math.max(...lons), Math.max(...lats)], 500);
    setGlow(parts.length ? { token: focus.token, parts } : null);
  }, [ready, props.spanFocus?.token]);
  // The glow belongs to the day it was asked on, and to the lines it was read from.
  useEffect(() => setGlow(null), [props.day?.number, props.collection]);
  useEffect(() => {
    const map = mapRef.current;
    const source = map?.getSource(GLOW) as GeoJSONSource | undefined;
    if (!map || !ready || !source) return;
    source.setData({ type: "FeatureCollection", features: [
      ...(glow?.parts ?? []).map((coordinates) => ({ type: "Feature" as const, properties: {}, geometry: { type: "LineString" as const, coordinates } })),
      ...(glow?.parts.length ? [glow.parts[0][0], glow.parts[glow.parts.length - 1].slice(-1)[0]] : []).map((c) => ({ type: "Feature" as const, properties: {}, geometry: { type: "Point" as const, coordinates: c } })),
    ] });
    const ground: Ground = props.dark ? "dark" : "light";
    map.setPaintProperty("trip-glow", "line-color", props.day ? dayColor(props.day, ground) : "#ffd60a");
    map.setPaintProperty("trip-glow-ticks", "circle-stroke-color", props.day ? dayColor(props.day, ground) : "#ffd60a");
    const strength = (value: number) => {
      map.setPaintProperty("trip-glow-halo", "line-opacity", 0.6 * value);
      map.setPaintProperty("trip-glow", "line-opacity", value);
    };
    strength(1);
    if (!glow) return;
    // Full strength while the camera arrives, then six short steps down to a steady 0.55.
    const timers = [1, 2, 3, 4, 5, 6].map((step) => window.setTimeout(() => strength(1 - 0.45 * step / 6), 900 + step * 100));
    return () => timers.forEach((t) => window.clearTimeout(t));
  }, [ready, glow, props.dark, props.day?.number]);

  // 지도 표시 ▸ 사진 표시, kept per map (the day map and the whole-trip map).
  const overview = !!props.overview;
  const [display, setDisplay] = useState<PhotoDisplay>(() => storedPhotoDisplay(overview));
  useEffect(() => onPhotoDisplayChange(() => setDisplay(storedPhotoDisplay(overview))), [overview]);
  const shown = shownPhotoDisplay(display, overview);
  const grouped = !!props.loadGroups && shown !== "hidden";
  const [groups, setGroups] = useState<PhotoGroup[]>([]);

  // Dots: every photo where the map stands it, with the icons on a day's map, or alone while the core
  // cannot group photos yet.
  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready || !map.getLayer("trip-photos")) return;
    const dots = shown === "hidden" ? false : props.loadGroups ? shown === "groupsAndDots" : true;
    for (const layer of ["trip-photos", "trip-photo-selected"]) map.setLayoutProperty(layer, "visibility", dots ? "visible" : "none");
  }, [ready, shown, !!props.loadGroups]);

  // The dots as a list for screen readers and the keyboard (the Mac's map marks read their own text): the photos on screen, at most 40,
  // chosen the way a click on the dot chooses.
  const dotsShown = shown === "hidden" ? false : props.loadGroups ? shown === "groupsAndDots" : true;
  const [dotList, setDotList] = useState<{ photoID: string; text: string }[]>([]);
  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready || !props.collection || !dotsShown) { setDotList([]); return; }
    const list = () => {
      const bounds = map.getBounds();
      const items: { photoID: string; text: string }[] = [];
      for (const f of props.collection!.features) {
        const p = f.properties as { kind?: string; photoID?: string; day?: number; placement?: string; locationBasis?: string } | null;
        if (p?.kind !== "photo" || !p.photoID || p.placement === "unreachable" || f.geometry.type !== "Point") continue;
        const [lng, lat] = f.geometry.coordinates as [number, number];
        if (!bounds.contains([lng, lat])) continue;
        const estimated = p.placement === "estimated" || p.locationBasis === "estimated";
        items.push({ photoID: p.photoID, text: `${typeof p.day === "number" ? `${p.day}일차 · ` : ""}${estimated ? "추정 위치" : "촬영 지점"} · 사진 1장 열기` });
        if (items.length >= 40) break;
      }
      setDotList(items);
    };
    list();
    map.on("moveend", list);
    return () => { map.off("moveend", list); };
  }, [ready, props.collection, dotsShown]);

  // The groups for the camera now, asked again a moment after each pan or zoom (the core keeps the
  // grid cells, so a small pan keeps the same groups).
  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready || !grouped || !props.collection) { setGroups([]); return; }
    let live = true, timer = 0;
    const ask = () => {
      const box = map.getBounds(), center = map.getCenter();
      const { clientWidth: width, clientHeight: height } = map.getContainer();
      if (width <= 0 || height <= 0) return;
      const viewport: MapViewport = {
        latitude: center.lat, longitude: center.lng,
        latitudeSpan: Math.max(0.000001, box.getNorth() - box.getSouth()),
        longitudeSpan: Math.min(360, Math.max(0.000001, box.getEast() - box.getWest())),
        width, height,
        metresPerPoint: 40_075_016.686 * Math.cos(center.lat * Math.PI / 180) / (512 * 2 ** map.getZoom()),
      };
      propsRef.current.loadGroups!(viewport).then((result) => { if (live) setGroups(result); }).catch(() => { if (live) setGroups([]); });
    };
    const moved = () => { window.clearTimeout(timer); timer = window.setTimeout(ask, 120); };
    ask();
    map.on("moveend", moved);
    return () => { live = false; window.clearTimeout(timer); map.off("moveend", moved); };
  }, [ready, grouped, props.collection, props.groupsRevision]);

  // The hover preview of a spot: shown a moment after the pointer stays on its marker, kept while the
  // pointer is on the marker or the preview, never while photos are being placed or a route drawn.
  const [hover, setHover] = useState<{ group: PhotoGroup; dayLabel: string; photos: PreviewPhoto[] | null; expanded: boolean } | null>(null);
  const hoverTimer = useRef(0);
  const hoverInside = useRef({ marker: false, preview: false });
  const hoverGroup = useRef<string | null>(null);
  const hovered = useCallback((group: PhotoGroup | null, dayLabel = "") => {
    window.clearTimeout(hoverTimer.current);
    const inside = hoverInside.current.marker || hoverInside.current.preview;
    hoverTimer.current = window.setTimeout(() => {
      const p = propsRef.current;
      if (!inside || p.placing || p.drawing || !p.previewPhotos) { hoverGroup.current = null; setHover(null); return; }
      if (!group || hoverGroup.current === group.id) return;
      hoverGroup.current = group.id;
      setHover({ group, dayLabel, photos: null, expanded: false });
      p.previewPhotos(group).then((photos) => setHover((h) => (h && h.group.id === group.id ? { ...h, photos } : h)))
        .catch(() => setHover((h) => (h && h.group.id === group.id ? { ...h, photos: [] } : h)));
    }, inside ? 250 : 220);
  }, []);
  useEffect(() => { hoverGroup.current = null; setHover(null); }, [groups, props.placing, props.drawing]);

  // 묶음 펼치기 (RecallMapExpansion / RecallMapPeek): on a day map a group of several photos spreads out under the pointer, each photo
  // standing where it was taken; a click opens it up close (the rest of the map steps back, a capsule leads back).
  const [expansion, setExpansion] = useState<{ photoIDs: string[]; title: string; bundleID?: string; change?: "spread" | "gather" | null; reset?: boolean } | null>(null);
  const [peek, setPeek] = useState<{ photoIDs: string[] } | null>(null);
  const peekInside = useRef(new Set<string>());
  const peekTimer = useRef(0);
  const peekEnter = useCallback((part: string, open?: string[]) => {
    window.clearTimeout(peekTimer.current);
    if (open) setPeek((cur) => (cur && cur.photoIDs.join() === open.join() ? cur : (peekInside.current.clear(), { photoIDs: open })));
    peekInside.current.add(part);
  }, []);
  const peekLeave = useCallback((part: string) => {
    peekInside.current.delete(part);
    if (peekInside.current.size) return;
    window.clearTimeout(peekTimer.current);
    peekTimer.current = window.setTimeout(() => { if (!peekInside.current.size) setPeek(null); }, 350);
  }, []);
  const closeExpansion = useCallback(() => { setExpansion(null); setPeek(null); peekInside.current.clear(); }, []);
  // Another day, the whole-trip map, a drawn route or placing photos end it; so do Esc and a click on empty map.
  useEffect(() => { closeExpansion(); }, [props.day?.number, overview, props.placing, props.drawing, closeExpansion]);
  useEffect(() => {
    if (!expansion) return;
    const key = (e: KeyboardEvent) => { if (e.key === "Escape") { e.stopPropagation(); closeExpansion(); } };
    window.addEventListener("keydown", key, true);
    const map = mapRef.current;
    map?.on("click", closeExpansion);
    return () => { window.removeEventListener("keydown", key, true); map?.off("click", closeExpansion); };
  }, [expansion, closeExpansion]);

  // The icons or thumbnails, drawn by the page over the map (MapKit annotations on the Mac).
  const markersRef = useRef<maplibregl.Marker[]>([]);
  useEffect(() => {
    const map = mapRef.current;
    for (const marker of markersRef.current) marker.remove();
    markersRef.current = [];
    const waits: Array<() => void> = [];
    if (!map || !grouped) return;
    const ground: Ground = props.dark ? "dark" : "light";
    const thumbnails = shown === "thumbnails";
    // The day of each photo, for a group the core names no day for: its first photo's.
    const photoDay = new Map<string, number>();
    for (const f of props.collection?.features ?? []) {
      const p = f.properties as { kind?: string; photoID?: string; day?: number };
      if (p?.kind === "photo" && p.photoID && typeof p.day === "number") photoDay.set(p.photoID, p.day);
    }
    for (const group of groups) {
      const dayNumber = group.day ?? photoDay.get(group.photoIDs[0] ?? "");
      group.day = dayNumber;
      const day = props.days.find((d) => d.number === dayNumber) ?? props.day;
      const color = dayColor(day, ground);
      const element = document.createElement("button");
      element.type = "button";
      element.className = `${thumbnails ? "map-photo-pin" : "map-photo-icon"}${group.estimated ? " estimated" : ""}`;
      element.style.setProperty("--day", color);
      element.dataset.photos = group.photoIDs.join(" ");
      const dayLabel = group.dayLabel ?? (day ? `${day.number}일차` : "");
      element.title = (group.estimated ? "앞뒤 사진으로 추정한 위치입니다 · 지도에서 위치 옮기기로 바꿀 수 있습니다."
        : "촬영 지점") + " 두 번 클릭하면 일정에서 크게 봅니다.";
      element.setAttribute("aria-label", thumbnails
        ? `${group.place ? group.place + " · " : ""}${dayLabel} 사진 ${group.photoIDs.length}장 열기`
        : `${day?.number ?? ""}일차 · ${group.place ? group.place + " · " : ""}${group.estimated ? "추정 위치" : "촬영 지점"} · 사진 ${group.photoIDs.length}장 열기`);
      if (thumbnails) {
        // The picture is the small copy (photo.thumbs), asked for once the marker is on the visible map.
        const image = group.thumbPath || group.photoIDs[0] ? `<img alt="" draggable="false" decoding="async">` : `<span class="photo-missing"></span>`;
        element.innerHTML = `<span class="map-photo-pin-image">${image}</span>`
          + (group.place ? `<span class="map-photo-pin-place"></span>` : "")
          + `<span class="map-photo-pin-count"></span>` + (group.localTime ? `<span class="map-photo-pin-time"></span>` : "");
        element.querySelector(".map-photo-pin-place")?.append(group.place ?? "");
        element.querySelector(".map-photo-pin-count")!.append(`${dayLabel} · 사진 ${group.photoIDs.length}장`);
        element.querySelector(".map-photo-pin-time")?.append(group.localTime ?? "");
        const img = element.querySelector("img");
        const first = group.photoIDs[0];
        if (img && first) waits.push(loadThumb(img, first, group.thumbPath, map.getContainer()));
        else if (img && group.thumbPath) img.src = platform.fileUrl(group.thumbPath);
      } else {
        element.innerHTML = CAMERA;
      }
      const choose = (event: MouseEvent) => {
        event.stopPropagation();
        const p = propsRef.current;
        if (p.overview && group.day && group.day !== p.day?.number) p.onSelectDay?.(group.day);
        p.onSelectPhoto(group.photoIDs[0] ?? null);
        // On the day map a group of several photos opens up close (RecallTripMapView.selectPhotoGroup).
        if (!p.overview && !p.placing && !p.drawing && group.photoIDs.length > 1) {
          setPeek(null);
          setExpansion({ photoIDs: group.photoIDs, title: [group.place, `사진 ${group.photoIDs.length}장`].filter(Boolean).join(" · "),
            bundleID: group.bundleID, change: group.bundleChange, reset: group.bundleCanReset });
        }
      };
      element.addEventListener("click", choose);
      element.addEventListener("dblclick", (event) => {
        event.stopPropagation();
        const first = group.photoIDs[0];
        if (first) propsRef.current.onOpenPhoto?.(first, group.day);
      });
      const spreads = () => { const p = propsRef.current; return !p.overview && !p.placing && !p.drawing && group.photoIDs.length > 1; };
      element.addEventListener("mouseenter", () => { hoverInside.current.marker = true; hovered(group, dayLabel); if (spreads()) peekEnter(`group:${group.id}`, group.photoIDs); });
      element.addEventListener("mouseleave", () => { hoverInside.current.marker = false; hovered(null); if (spreads()) peekLeave(`group:${group.id}`); });
      element.addEventListener("mousedown", (e) => e.stopPropagation());
      markersRef.current.push(new maplibregl.Marker({ element, anchor: thumbnails ? "bottom" : "center" })
        .setLngLat([group.longitude, group.latitude]).addTo(map));
    }
    return () => { for (const stop of waits) stop(); };
  }, [groups, grouped, shown, props.dark, props.days, props.day, props.collection]);

  // The photos of an opened or spread group, each an icon of its own where it was taken.
  const spreadRef = useRef<maplibregl.Marker[]>([]);
  const spreadSource = expansion ?? peek;
  useEffect(() => {
    const map = mapRef.current;
    for (const marker of spreadRef.current) marker.remove();
    spreadRef.current = [];
    if (!map || !spreadSource || !props.collection) return;
    const wanted = new Set(spreadSource.photoIDs);
    const ground: Ground = props.dark ? "dark" : "light";
    for (const f of props.collection.features as any[]) {
      const p = f.properties as { kind?: string; photoID?: string; day?: number; placement?: string; locationBasis?: string } | null;
      if (p?.kind !== "photo" || !p.photoID || !wanted.has(p.photoID) || f.geometry?.type !== "Point" || p.placement === "unreachable") continue;
      const id = p.photoID;
      const day = props.days.find((d) => d.number === p.day) ?? props.day;
      const estimated = p.placement === "estimated" || p.locationBasis === "estimated";
      const element = document.createElement("button");
      element.type = "button";
      element.className = `map-photo-icon spread${estimated ? " estimated" : ""}`;
      element.style.setProperty("--day", dayColor(day, ground));
      element.setAttribute("aria-label", `${day?.number ?? ""}일차 · ${estimated ? "추정 위치" : "촬영 지점"} · 사진 1장 열기`);
      element.innerHTML = CAMERA;
      element.addEventListener("click", (event) => { event.stopPropagation(); propsRef.current.onSelectPhoto(id); });
      element.addEventListener("dblclick", (event) => { event.stopPropagation(); propsRef.current.onOpenPhoto?.(id, p.day); });
      element.addEventListener("mouseenter", () => peekEnter(`photo:${id}`));
      element.addEventListener("mouseleave", () => peekLeave(`photo:${id}`));
      element.addEventListener("mousedown", (e) => e.stopPropagation());
      spreadRef.current.push(new maplibregl.Marker({ element, anchor: "center" }).setLngLat(f.geometry.coordinates as [number, number]).addTo(map));
    }
    return () => { for (const marker of spreadRef.current) marker.remove(); spreadRef.current = []; };
  }, [spreadSource, props.collection, props.dark, props.days, props.day, peekEnter, peekLeave]);

  // The chosen photo's group is ringed thicker.
  useEffect(() => {
    for (const marker of markersRef.current) {
      const element = marker.getElement();
      const selected = !!props.selectedPhotoID && (element.dataset.photos ?? "").split(" ").includes(props.selectedPhotoID);
      element.classList.toggle("selected", selected);
      element.setAttribute("aria-pressed", String(selected));
    }
  }, [props.selectedPhotoID, groups, shown, props.dark]);

  // 연결한 장소·랜드마크: named places as capsules over their spot, most photos first, at most 80; a name that
  // would cover one with more photos waits for a closer zoom. A click lists the place's visits by date.
  const placesKey = `recall.${props.overview ? "overview" : "day"}.places`;
  const [showsPlaces, setShowsPlaces] = useState(() => localStorage.getItem(placesKey) !== "false");
  const [pins, setPins] = useState<PlacePin[]>([]);
  const [openPin, setOpenPin] = useState<{ pin: PlacePin; x: number; y: number } | null>(null);
  useEffect(() => {
    if (!showsPlaces || !props.loadPlaces) { setPins([]); setOpenPin(null); return; }
    let live = true;
    props.loadPlaces().then((p) => { if (live) setPins(p); }).catch(() => { if (live) setPins([]); });
    return () => { live = false; };
  }, [showsPlaces, props.loadPlaces, props.collection]);
  const pinMarkers = useRef<maplibregl.Marker[]>([]);
  useEffect(() => {
    const map = mapRef.current;
    const clear = () => { for (const m of pinMarkers.current) m.remove(); pinMarkers.current = []; };
    clear();
    if (!map || !ready || pins.length === 0) return;
    const clearance = grouped && shown !== "thumbnails" ? 30 : 0;
    const layout = () => {
      clear();
      const { clientWidth: width, clientHeight: height } = map.getContainer();
      const kept: { x: number; y: number; w: number }[] = [];
      const sorted = [...pins].sort((a, b) => b.photoCount - a.photoCount);
      for (const pin of sorted) {
        if (kept.length >= 80) break;
        const point = map.project(pin.coordinates as [number, number]);
        if (point.x < 0 || point.y < 0 || point.x > width || point.y > height) continue;
        const text = `${pin.title} · 사진 ${pin.photoCount.toLocaleString(locale)}장`;
        const w = Math.min(220, 24 + text.length * 7);
        // Capsules 22 pt high with 4 pt between: one that would overlap a kept one waits.
        if (kept.some((k) => Math.abs(k.x - point.x) < (k.w + w) / 2 + 4 && Math.abs(k.y - point.y) < 26)) continue;
        kept.push({ x: point.x, y: point.y, w });
        const element = document.createElement("button");
        element.type = "button";
        element.className = "map-place-pin";
        element.title = `촬영 묶음 ${pin.visits.length}개 · 날짜별 사진 보기`;
        element.innerHTML = `<span class="map-place-pin-icon" aria-hidden="true"></span><span class="map-place-pin-text"></span>`;
        element.querySelector(".map-place-pin-text")!.append(text);
        element.addEventListener("mousedown", (e) => e.stopPropagation());
        element.addEventListener("click", (event) => {
          event.stopPropagation();
          // While a route is drawn or photos placed on the day map, a click there is the map's.
          if (!props.overview && (propsRef.current.drawing || propsRef.current.placing)) return;
          const box = map.getContainer().getBoundingClientRect(), own = element.getBoundingClientRect();
          setOpenPin({ pin, x: own.left - box.left + own.width / 2, y: own.top - box.top });
        });
        pinMarkers.current.push(new maplibregl.Marker({ element, anchor: "bottom", offset: [0, -clearance] }).setLngLat(pin.coordinates as [number, number]).addTo(map));
      }
    };
    layout();
    map.on("moveend", layout);
    return () => { map.off("moveend", layout); clear(); };
  }, [ready, pins, grouped, shown]);
  useEffect(() => { setOpenPin(null); }, [pins]);

  const [findRequest, setFindRequest] = useState(0);
  useEffect(() => {
    if (!props.takesFind) return;
    const command = (e: Event) => { if ((e as CustomEvent).detail === "findPlace") setFindRequest((n) => n + 1); };
    window.addEventListener("trailback:command", command);
    return () => window.removeEventListener("trailback:command", command);
  }, [props.takesFind]);
  const showPhotos = useCallback((ids: string[]) => propsRef.current.onShowPhotos?.(ids), []);
  const search = useCallback((text: string, viewport: { latitude: number; longitude: number; latitudeSpan: number; longitudeSpan: number }) =>
    propsRef.current.searchPlaces!(text, viewport), []);

  // 지도 표시 ▸ 이동 방향, kept per map, on unless turned off (RecallMapPresentation.showsDirectionArrows).
  const arrowsKey = `recall.${overview ? "overview" : "day"}.directions`;
  const [arrows, setArrows] = useState(() => localStorage.getItem(arrowsKey) !== "false");
  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready || !map.getLayer("trip-arrows")) return;
    map.setLayoutProperty("trip-arrows", "visibility", arrows ? "visible" : "none");
    map.setLayoutProperty("trip-arrows", "symbol-spacing", overview ? 160 : 110);
    for (const id of [DISC_LAYER, GLYPH_LAYER]) if (map.getLayer(id)) map.setLayoutProperty(id, "visibility", arrows ? "visible" : "none");
  }, [ready, arrows, overview]);

  // 이동 수단 아이콘 are laid out in screen pixels: again when the lines change and after each camera move.
  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready || !map.getSource("trip-mode-marks")) return;
    let timer = 0;
    const lay = () => updateModeMarks(map, props.collection, overview);
    lay();
    const later = () => { window.clearTimeout(timer); timer = window.setTimeout(lay, 60); };
    map.on("moveend", later);
    return () => { window.clearTimeout(timer); map.off("moveend", later); };
  }, [ready, props.collection, overview]);

  // 지도 표시 ▸ 일차 표시 on the whole-trip map: a label where each day's first line starts, always, or
  // only for the day of the line under the pointer (RecallMapHover.DayLabels).
  const [dayLabels, setDayLabels] = useState<"onHover" | "always">(() => localStorage.getItem("recall.map.dayLabels") === "always" ? "always" : "onHover");
  const chooseDayLabels = (mode: "onHover" | "always") => { localStorage.setItem("recall.map.dayLabels", mode); setDayLabels(mode); };
  const [hoverDay, setHoverDay] = useState<{ day: number; x: number; y: number } | null>(null);
  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready || !overview) return;
    const layers = LINE_LAYERS;
    const move = (e: maplibregl.MapMouseEvent) => {
      const hit = map.queryRenderedFeatures(e.point, { layers: layers.filter((l) => map.getLayer(l)) })[0];
      const day = hit?.properties?.day;
      setHoverDay(typeof day === "number" && dayLabels === "onHover" ? { day, x: e.point.x, y: e.point.y } : null);
    };
    const out = () => setHoverDay(null);
    map.on("mousemove", move);
    map.on("mouseout", out);
    return () => { map.off("mousemove", move); map.off("mouseout", out); setHoverDay(null); };
  }, [ready, overview, dayLabels]);
  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready || !overview || dayLabels !== "always" || !props.collection) return;
    const firsts = new Map<number, { start: number; at: [number, number] }>();
    for (const f of props.collection.features as any[]) {
      const p = f.properties ?? {}, g = f.geometry;
      if (p.kind !== "line" || typeof p.day !== "number" || !g) continue;
      const first = g.type === "LineString" ? g.coordinates[0] : g.type === "MultiLineString" ? g.coordinates[0]?.[0] : undefined;
      const start = Date.parse(p.start);
      if (first && (!firsts.has(p.day) || start < firsts.get(p.day)!.start)) firsts.set(p.day, { start, at: first });
    }
    const ground: Ground = propsRef.current.dark ? "dark" : "light";
    const markers = [...firsts].map(([number, { at }]) => {
      const day = propsRef.current.days.find((d) => d.number === number);
      const element = document.createElement("button");
      element.type = "button";
      element.className = "map-day-label";
      element.textContent = shown === "thumbnails" ? `${number}일차` : String(number);
      element.style.borderColor = dayColor(day, ground);
      element.setAttribute("aria-label", `${number}일차 동선과 기록 선택`);
      element.addEventListener("click", (e) => { e.stopPropagation(); propsRef.current.onSelectDay?.(number); });
      return new maplibregl.Marker({ element }).setLngLat(at).addTo(map);
    });
    return () => markers.forEach((m) => m.remove());
  }, [ready, overview, dayLabels, props.collection, props.dark, shown]);

  // 옮기기 상태: each photo being placed is a pin that drags; with one photo, a click on the map puts it
  // there too (placing.armed). Its dot and group stay where the core puts it until the edit returns.
  const placing = props.placing;
  const framedPlacing = useRef<string | null>(null);
  useEffect(() => { if (!placing) framedPlacing.current = null; }, [!!placing]);
  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready || !placing || !props.collection) return;
    const at = new Map<string, [number, number]>();
    for (const f of props.collection.features as any[]) {
      if (f.properties?.kind === "photo" && placing.photoIDs.includes(f.properties.photoID) && f.geometry?.type === "Point") at.set(f.properties.photoID, f.geometry.coordinates);
    }
    const pins = [...at].map(([photoID, lngLat]) => {
      const element = document.createElement("div");
      element.className = "map-placing-pin";
      element.innerHTML = CAMERA;
      element.title = "끌어서 옮기기";
      const marker = new maplibregl.Marker({ element, draggable: true }).setLngLat(lngLat).addTo(map);
      marker.on("dragend", () => { const p = marker.getLngLat(); propsRef.current.placing?.place([photoID], p.lng, p.lat); });
      return marker;
    });
    // The map frames the photos being placed when placing starts: one up close, several together.
    const points = framedPlacing.current === placing.photoIDs.join(",") ? [] : [...at.values()];
    framedPlacing.current = placing.photoIDs.join(",");
    if (points.length === 1) map.easeTo({ center: points[0] as [number, number], zoom: Math.max(map.getZoom(), 15), duration: 400 });
    else if (points.length > 1) {
      const lons = points.map((c) => c[0]), lats = points.map((c) => c[1]);
      fit(map, [Math.min(...lons), Math.min(...lats), Math.max(...lons), Math.max(...lats)], 400);
    }
    fitRef.current.held = false;
    const click = (e: maplibregl.MapMouseEvent) => {
      const current = propsRef.current.placing;
      if (current && current.photoIDs.length === 1) current.place(current.photoIDs, e.lngLat.lng, e.lngLat.lat);
    };
    map.on("click", click);
    map.getCanvas().style.cursor = placing.photoIDs.length === 1 ? "crosshair" : "";
    return () => { pins.forEach((m) => m.remove()); map.off("click", click); map.getCanvas().style.cursor = ""; };
  }, [ready, placing?.photoIDs.join(","), props.collection]);
  useEffect(() => {
    if (!placing) return;
    const key = (e: KeyboardEvent) => {
      const typing = (e.target as HTMLElement | null)?.closest("input, textarea");
      if (typing) return;
      if (e.key === "Escape" || e.key === "Enter") { e.preventDefault(); propsRef.current.placing?.done(); }
      if (e.key === "Delete") { e.preventDefault(); const p = propsRef.current.placing; p?.restore(p.photoIDs); }
      const step = ({ ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] } as Record<string, [number, number]>)[e.key];
      const map = mapRef.current, p = propsRef.current.placing;
      if (step && map && p && !e.ctrlKey && !e.metaKey) {
        // 화살표: one pixel-step at a time on screen (Shift: ten times as far).
        e.preventDefault();
        const px = e.shiftKey ? 20 : 2;
        for (const id of p.photoIDs) {
          const f = (propsRef.current.collection?.features as any[] | undefined)?.find((x) => x.properties?.kind === "photo" && x.properties.photoID === id && x.geometry?.type === "Point");
          if (!f) continue;
          const at = map.project(f.geometry.coordinates as [number, number]);
          const to = map.unproject([at.x + step[0] * px, at.y + step[1] * px]);
          p.place([id], to.lng, to.lat);
        }
      }
    };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, [!!placing]);

  // 도로 후보 (roadFile.legs): road-network lines the owner has not reviewed, dashed over the day.
  const roadLegs = props.roadLegs;
  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready) return;
    const data = { type: "FeatureCollection" as const, features: (roadLegs ?? []).map((c) => ({ type: "Feature" as const, properties: {}, geometry: { type: "LineString" as const, coordinates: c } })) };
    const source = map.getSource("roadfile") as GeoJSONSource | undefined;
    if (source) { source.setData(data); return; }
    if (!roadLegs?.length) return;
    map.addSource("roadfile", { type: "geojson", data });
    map.addLayer({ id: "roadfile-casing", type: "line", source: "roadfile", layout: { "line-join": "round", "line-cap": "round" }, paint: { "line-width": 6, "line-color": "#ffffff", "line-opacity": 0.8 } });
    map.addLayer({ id: "roadfile-line", type: "line", source: "roadfile", layout: { "line-join": "round" }, paint: { "line-width": 3, "line-color": "#af52de", "line-dasharray": [2, 1.5] } });
  }, [ready, roadLegs]);
  const roadFit = props.roadFit;
  useEffect(() => {
    const map = mapRef.current;
    if (map && ready && roadFit) fit(map, roadFit.box, 400);
  }, [ready, roadFit?.key]);

  // 경로 그리기 (RecallRouteDrawingLayer): each leg along the roads in the accent colour on a white casing,
  // a leg no road joined as the unknown dots, a leg still being found thin and straight; the clicked points
  // as handles to drag, 출발 and 도착 at the two photos. A click on the map adds a point.
  const drawing = props.drawing;
  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready) return;
    const source = map.getSource("drawing") as GeoJSONSource | undefined;
    const features = (drawing?.legs ?? []).map((l) => ({ type: "Feature" as const, properties: { state: l.state },
      geometry: { type: "LineString" as const, coordinates: l.line.map(([lat, lon]) => [lon, lat]) } }));
    const data = { type: "FeatureCollection" as const, features };
    if (source) { source.setData(data); return; }
    if (!drawing) return;
    map.addSource("drawing", { type: "geojson", data });
    map.addLayer({ id: "drawing-casing", type: "line", source: "drawing", filter: ["==", ["get", "state"], "routed"],
      layout: { "line-join": "round", "line-cap": "round" }, paint: { "line-width": 7, "line-color": "#ffffff" } });
    map.addLayer({ id: "drawing-routed", type: "line", source: "drawing", filter: ["==", ["get", "state"], "routed"],
      layout: { "line-join": "round", "line-cap": "round" }, paint: { "line-width": 4, "line-color": "#0a84ff" } });
    map.addLayer({ id: "drawing-pending", type: "line", source: "drawing", filter: ["==", ["get", "state"], "pending"],
      layout: { "line-cap": "round" }, paint: { "line-width": 2, "line-color": "#0a84ff", "line-opacity": 0.5 } });
    map.addLayer({ id: "drawing-unrouted", type: "line", source: "drawing", filter: ["==", ["get", "state"], "unrouted"],
      layout: { "line-cap": "round" }, paint: { "line-width": LINE.unknownWidth, "line-color": unknownLineColor(propsRef.current.dark),
        "line-dasharray": dash(LINE.unknownDash, LINE.unknownWidth) } });
  }, [ready, drawing?.legs]);
  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready || !drawing) return;
    const markers = drawing.nodes.map((node) => {
      const element = document.createElement("div");
      if (node.role === "via") {
        element.className = node.id === drawing.selected ? "drawing-point selected" : "drawing-point";
        element.title = node.id === drawing.selected ? "고른 경로 점 · 끌어서 옮기기 · 오른쪽 클릭으로 지우기" : "경로 점 · 끌어서 옮기기 · 클릭해 고르기 · 오른쪽 클릭으로 지우기";
        element.setAttribute("aria-label", node.id === drawing.selected ? "고른 경로 점" : "경로 점");
        element.addEventListener("contextmenu", (e) => { e.preventDefault(); e.stopPropagation(); propsRef.current.drawing?.remove(node.id); });
        element.addEventListener("click", (e) => { e.stopPropagation(); propsRef.current.drawing?.select(node.id); });
      } else {
        element.className = "drawing-end";
        element.textContent = node.role === "start" ? "출발" : "도착";
      }
      const marker = new maplibregl.Marker({ element, draggable: node.role === "via", anchor: node.role === "via" ? "center" : "bottom" })
        .setLngLat([node.at[1], node.at[0]]).addTo(map);
      marker.on("dragend", () => { const p = marker.getLngLat(); propsRef.current.drawing?.move(node.id, [p.lat, p.lng]); });
      return marker;
    });
    return () => markers.forEach((m) => m.remove());
  }, [ready, drawing?.nodes, drawing?.selected]);
  useEffect(() => {
    const map = mapRef.current;
    if (!map || !ready || !drawing) return;
    const click = (e: maplibregl.MapMouseEvent) => propsRef.current.drawing?.add([e.lngLat.lat, e.lngLat.lng]);
    map.on("click", click);
    map.getCanvas().style.cursor = "crosshair";
    // The drawing frames its own stretch when it opens.
    const points = drawing.nodes.map((n) => n.at);
    const lats = points.map((p) => p[0]), lons = points.map((p) => p[1]);
    fit(map, [Math.min(...lons), Math.min(...lats), Math.max(...lons), Math.max(...lats)], 400);
    fitRef.current.held = false;
    return () => { map.off("click", click); map.getCanvas().style.cursor = ""; };
  }, [ready, !!drawing]);

  // 표시할 일차 고르기… (RecallMapDayFilterView), shown under the 지도 표시 button.
  const [choosingDays, setChoosingDays] = useState(false);

  const openDisplayMenu = (event: React.MouseEvent<HTMLButtonElement>) => {
    const box = event.currentTarget.getBoundingClientRect();
    showMenu(box.left, box.bottom + 4, [
      { title: "사진 표시", heading: true, run() {} },
      ...offeredPhotoDisplays(overview).map((d) => ({ title: PHOTO_DISPLAY_TITLES[d], checked: d === shown, run: () => setPhotoDisplay(d, overview) })),
      { title: "", divider: true, run() {} },
      ...(hasTrack ? [{ title: "기록된 위치 트랙", checked: showsTrack, run: () => { localStorage.setItem(trackKey, String(!showsTrack)); setShowsTrack(!showsTrack); } }] : []),
      // 경로 지점 (RecallRoutePoints): kept like the Mac's choice, one for every map.
      { title: "", divider: true, run() {} },
      { title: "경로 지점", heading: true, run() {} },
      ...([["places", "큰 장소마다"], ["photos", "사진마다"]] as const).map(([value, title]) => ({ title,
        checked: (localStorage.getItem("recall.itinerary.routePoints") ?? "places") === value,
        run: () => localStorage.setItem("recall.itinerary.routePoints", value) })),
      { title: "", divider: true, run() {} },
      { title: "이동 방향", checked: arrows, run: () => { localStorage.setItem(arrowsKey, String(!arrows)); setArrows(!arrows); } },
      ...(props.loadPlaces ? [{ title: "연결한 장소·랜드마크", checked: showsPlaces, run: () => { localStorage.setItem(placesKey, String(!showsPlaces)); setShowsPlaces(!showsPlaces); } }] : []),
      ...(overview ? [
        { title: "", divider: true, run() {} },
        { title: "일차 표시", heading: true, run() {} },
        { title: "마우스를 대면 일차 표시", checked: dayLabels === "onHover", run: () => chooseDayLabels("onHover") },
        { title: "모든 일차 항상 표시", checked: dayLabels === "always", run: () => chooseDayLabels("always") },
        ...(props.onIncludedDays ? [
          { title: "", divider: true, run() {} },
          { title: "표시할 일차 고르기…", run: () => setChoosingDays(true) },
          ...(props.includedDays ? [{ title: "모든 일차 표시", run: () => props.onIncludedDays!(null) }] : []),
        ] : []),
      ] : []),
    ]);
  };

  return (
    <div className={`map${expansion ? " map-expanded" : ""}`}
      onDragOver={props.onDropPhotos ? (e) => { if (e.dataTransfer.types.includes("application/x-trailback-photo")) { e.preventDefault(); e.dataTransfer.dropEffect = "move"; } } : undefined}
      onDrop={props.onDropPhotos ? (e) => {
        const id = e.dataTransfer.getData("application/x-trailback-photo");
        const map = mapRef.current, box = container.current?.getBoundingClientRect();
        if (!id || !map || !box) return;
        e.preventDefault();
        const at = map.unproject([e.clientX - box.left, e.clientY - box.top]);
        props.onDropPhotos?.([id], at.lng, at.lat);
      } : undefined}>
      <div ref={container} className="map-canvas" style={props.pickPoint ? { cursor: "crosshair" } : undefined} />
      {expansion && (
        <div className="map-expansion-capsule" role="group" aria-label="펼친 사진 묶음" onMouseDown={(e) => e.stopPropagation()}>
          <button type="button" onClick={closeExpansion} title="묶음을 닫고 앞서 보던 지도로 돌아갑니다 (지도에서 Esc)"><span aria-hidden="true">‹ </span>지도로 돌아가기</button>
          <span>{expansion.title}</span>
          {props.onSetBundle && expansion.bundleID && expansion.change && (
            <button type="button" onClick={() => { props.onSetBundle?.(expansion.bundleID!, expansion.change === "spread" ? "spread" : "gather"); closeExpansion(); }}>
              {expansion.change === "spread" ? "나눠 보기" : "한 곳으로 모으기"}</button>
          )}
          {props.onSetBundle && expansion.bundleID && expansion.reset && (
            <button type="button" onClick={() => { props.onSetBundle?.(expansion.bundleID!, "app"); closeExpansion(); }}>앱 판단으로 되돌리기</button>
          )}
        </div>
      )}
      {dotList.length > 0 && (
        <ul className="sr-only" aria-label="지도에 보이는 사진 점">
          {dotList.map((d) => (
            <li key={d.photoID}><button type="button" aria-pressed={props.selectedPhotoID === d.photoID} onClick={() => props.onSelectPhoto(d.photoID)}>{d.text}</button></li>
          ))}
        </ul>
      )}
      {props.pickPoint && (
        <div className="moving-bar map-pick-bar" role="status">
          <span>{props.pickPoint.label}</span>
          <button type="button" onClick={props.pickPoint.cancel}>취소 (Esc)</button>
        </div>
      )}
      <div className="map-top-left">
        {props.label && <div className="map-label">{props.label}</div>}
        {props.searchPlaces && <MapSearch map={ready ? mapRef.current : null} search={search} onShowPhotos={showPhotos} focusRequest={findRequest} />}
        <button type="button" className="map-display-button" onMouseDown={(e) => e.stopPropagation()} onClick={openDisplayMenu}
          aria-label={overview ? "전체 지도 표시 설정" : "하루 지도 표시 설정"} aria-haspopup="menu" title="지도 표시">
          <svg width="15" height="13" viewBox="0 0 15 13" aria-hidden="true"><g stroke="currentColor" strokeWidth="1.4" strokeLinecap="round">
            <line x1="1" y1="2.5" x2="14" y2="2.5" /><line x1="1" y1="6.5" x2="14" y2="6.5" /><line x1="1" y1="10.5" x2="14" y2="10.5" /></g>
            <g fill="var(--bg)" stroke="currentColor" strokeWidth="1.3"><circle cx="10" cy="2.5" r="1.8" /><circle cx="4.5" cy="6.5" r="1.8" /><circle cx="8" cy="10.5" r="1.8" /></g></svg>
          지도 표시
        </button>
      </div>
      {hoverDay && (() => {
        const day = props.days.find((d) => d.number === hoverDay.day);
        return <div className="map-day-label hovering" style={{ left: hoverDay.x + 12, top: hoverDay.y - 28, borderColor: dayColor(day, props.dark ? "dark" : "light") }}>{hoverDay.day}일차</div>;
      })()}
      {hover && mapRef.current && (() => {
        const map = mapRef.current;
        const point = map.project([hover.group.longitude, hover.group.latitude]);
        const { clientWidth, clientHeight } = map.getContainer();
        const size = previewSize(hover.group.photoIDs.length, hover.expanded);
        const gap = 16;
        // Above the marker when there is room (it then grows upward, the caption under the photos), else below.
        const above = point.y - gap - size.height >= 0 || point.y > clientHeight / 2;
        const left = Math.min(Math.max(8, point.x - size.width / 2), Math.max(8, clientWidth - size.width - 8));
        const style: React.CSSProperties = above ? { left, bottom: clientHeight - point.y + gap + (shown === "thumbnails" ? 70 : 6) } : { left, top: point.y + gap };
        return (
          <PhotoHoverPreview key={hover.group.id} photos={hover.photos} count={hover.group.photoIDs.length} dayLabel={hover.dayLabel}
            selectedID={props.selectedPhotoID} captionBelow={above} style={style}
            onChoose={(id) => {
              const p = propsRef.current;
              if (p.overview && hover.group.day && hover.group.day !== p.day?.number) p.onSelectDay?.(hover.group.day);
              p.onSelectPhoto(id);
            }}
            onOpen={(id) => propsRef.current.onOpenPhoto?.(id, hover.group.day)}
            onHover={(inside) => { hoverInside.current.preview = inside; hovered(inside ? hover.group : null, hover.dayLabel); }}
            onResize={(expanded) => setHover((h) => (h ? { ...h, expanded } : h))} />
        );
      })()}
      {openPin && (
        <div className="map-place-visits" role="dialog" aria-label={openPin.pin.title} onMouseDown={(e) => e.stopPropagation()}
          style={openPin.y > 240 ? { left: Math.max(8, openPin.x - 140), top: openPin.y - 8, transform: "translateY(-100%)" }
            : { left: Math.max(8, openPin.x - 140), top: openPin.y + 30 }}>
          <div className="map-place-visits-head">
            <span className="headline">{openPin.pin.title}</span>
            <button type="button" className="borderless" aria-label="닫기" onClick={() => setOpenPin(null)}>✕</button>
          </div>
          {openPin.pin.visits.map((v) => (
            <div key={v.id} className="map-place-visit-item">
            <button type="button" className="map-place-visit" title={v.basis}
              onClick={() => {
                const p = propsRef.current, first = v.photoIDs[0];
                if (!first) return;
                if (p.overview && v.day && v.day !== p.day?.number) p.onSelectDay?.(v.day);
                p.onSelectPhoto(first);
                setOpenPin(null);
              }}>
              <span>{v.title}</span>
              <span className="caption supporting tabular">{v.dateLine} · 사진 {v.photoIDs.length}장</span>
              {v.context ? <span className="caption supporting">{v.context.headline}</span> : v.basis && <span className="caption supporting">{v.basis}</span>}
            </button>
            {v.context && v.context.details.length > 0 && (
              <details className="map-place-visit-evidence"><summary>묶은 근거</summary>
                {v.context.details.map((line, i) => <p key={i} className="caption supporting">{line}</p>)}
              </details>
            )}
            </div>
          ))}
        </div>
      )}
      {choosingDays && props.onIncludedDays && (
        <DayFilter days={props.days} included={props.includedDays ?? null} dark={props.dark}
          onApply={(d) => { props.onIncludedDays!(d); setChoosingDays(false); }} onClose={() => setChoosingDays(false)} />
      )}
      {!placing && props.editPanel}
      {placing && (
        <div className="map-placing-panel" role="toolbar" aria-label="위치 옮기기"
          title="화살표: 조금씩 옮기기 (Shift: 크게) · Delete: 원래 위치로 · Ctrl+Z: 되돌리기 · Enter·Esc: 완료">
          <span className="supporting tabular">
            {(placing.photoIDs.length > 1 ? `사진 ${placing.photoIDs.length}장 · ` : "")
              + (placing.photoIDs.length === 1 ? "사진을 끌거나 지도를 눌러 옮기세요" : "사진을 끌어 옮기세요")
              + (placing.movedCount > 0 ? ` · ${placing.movedCount}장 옮김` : "")}
          </span>
          <span className="spacer" />
          {props.searchPlaces && (
            <button type="button" onClick={() => setFindRequest((n) => n + 1)}
              title={placing.photoIDs.length === 1 ? "지도 검색에서 장소를 찾아 사진을 그곳으로 옮깁니다 · Ctrl+F" : "지도 검색에서 장소를 찾아 지도를 옮깁니다 · Ctrl+F"}>장소 이름으로 찾기</button>
          )}
          <button type="button" title="고른 사진을 사진에 기록된 위치(없으면 앱이 짐작한 위치)로 되돌립니다 · Delete"
            onClick={() => placing.restore(placing.photoIDs)}>원래 위치로</button>
          <button type="button" className="prominent" title="옮기기를 마칩니다 · 옮긴 위치는 그대로 남습니다 · Enter·Esc" onClick={placing.done}>완료</button>
        </div>
      )}
      <MapLegend dark={props.dark} />
    </div>
  );
}

/** RecallMapDayFilterView: the days the whole-trip map gathers, any of them, not only one run. */
function DayFilter({ days, included, dark, onApply, onClose }: { days: Props["days"]; included: number[] | null; dark: boolean;
  onApply(days: number[] | null): void; onClose(): void }) {
  const [chosen, setChosen] = useState(() => new Set(days.filter((d) => included?.includes(d.number) ?? true).map((d) => d.number)));
  useEffect(() => {
    const key = (e: KeyboardEvent) => { if (e.key === "Escape") onClose(); };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, [onClose]);
  const toggle = (n: number) => setChosen((c) => { const next = new Set(c); if (next.has(n)) next.delete(n); else next.add(n); return next; });
  return (
    <div className="map-day-filter" role="dialog" aria-label="전체 지도에 모아 볼 일차" onMouseDown={(e) => e.stopPropagation()}>
      <h3 className="headline">전체 지도에 모아 볼 일차</h3>
      <div className="map-day-filter-list">
        {days.map((d) => (
          <label key={d.id} className="map-day-filter-row">
            <input type="checkbox" checked={chosen.has(d.number)} onChange={() => toggle(d.number)} />
            <span className="map-day-dot" style={{ background: dayColor(d, dark ? "dark" : "light") }} aria-hidden="true" />
            {d.number}일차 · {d.date}
          </label>
        ))}
      </div>
      <p className="caption">각 일차는 여행지의 현지 시간을 따릅니다. 하루 지도와 선택한 사진은 그대로 두고 전체 지도의 범위만 바꿉니다.</p>
      <div className="map-day-filter-buttons">
        <button type="button" onClick={() => onApply(null)}>모든 일차</button>
        <button type="button" className="prominent" disabled={chosen.size === 0}
          onClick={() => onApply(chosen.size === days.length ? null : [...chosen].sort((a, b) => a - b))}>적용</button>
      </div>
    </div>
  );
}

function fit(map: MapLibreMap, box: Props["bounds"], duration = 0) {
  if (!box) return;
  const [w, s, e, n] = box;
  const bounds: LngLatBoundsLike = w === e && s === n ? [[w - 0.01, s - 0.01], [e + 0.01, n + 0.01]] : [[w, s], [e, n]];
  const { clientWidth, clientHeight } = map.getContainer();
  // The inset is kept clear of the photo dots too, which stand half outside the box at its edge.
  const inset = Math.min(FIT_INSET + PHOTO_RADIUS, clientWidth / 4, clientHeight / 4);
  // The legend stands at the bottom: the frame stays above it.
  const bottom = Math.min(inset + LEGEND_HEIGHT, clientHeight / 3);
  map.fitBounds(bounds, { padding: { top: inset, right: inset, bottom, left: inset }, maxZoom: 16, duration });
}

/** SF Symbols camera.fill, drawn small in the day's colour. */
const CAMERA = `<svg width="14" height="12" viewBox="0 0 14 12" aria-hidden="true"><path fill="currentColor" d="M4.6 0.6h4.8l1 1.6h1.9A1.7 1.7 0 0 1 14 3.9v6.4A1.7 1.7 0 0 1 12.3 12H1.7A1.7 1.7 0 0 1 0 10.3V3.9A1.7 1.7 0 0 1 1.7 2.2h1.9zM7 4a3 3 0 1 0 0 6a3 3 0 0 0 0-6z"/></svg>`;

/** The one legend under the map: the three line styles in plain words (Mac: legend.confirmed, 추정, 미확인). */
function MapLegend({ dark }: { dark: boolean }) {
  // The long credit when the map is wide enough for it, like the Mac's ViewThatFits.
  const box = useRef<HTMLDivElement>(null);
  const [wide, setWide] = useState(false);
  useEffect(() => {
    const parent = box.current?.parentElement; if (!parent) return;
    const watch = () => setWide(parent.clientWidth >= 640);
    watch(); const ro = new ResizeObserver(watch); ro.observe(parent); return () => ro.disconnect();
  }, []);
  const ink = dark ? "#e8e8ec" : "#3d3d42";
  const sample = (style: "confirmed" | "inferred" | "unknown") => {
    const width = style === "confirmed" ? LINE.confirmedWidth : style === "inferred" ? LINE.inferredWidth : LINE.unknownWidth;
    const array = style === "inferred" ? LINE.inferredDash.join(" ") : style === "unknown" ? LINE.unknownDash.join(" ") : undefined;
    return (
      <svg width="22" height="6" aria-hidden="true">
        <line x1="1" y1="3" x2="21" y2="3" stroke={style === "unknown" ? unknownLineColor(dark) : ink} strokeWidth={width}
          strokeDasharray={array} strokeLinecap={style === "inferred" ? "butt" : "round"} />
      </svg>
    );
  };
  return (
    <div ref={box} className={`map-legend${wide ? " wide" : ""}`} role="note" aria-label="경로 범례">
      <span>{sample("confirmed")}확인</span>
      <span>{sample("inferred")}추정</span>
      <span className="faint">{sample("unknown")}미확인</span>
      <a className="map-credit" href="https://www.openstreetmap.org/copyright" title="이 지도의 도로·철도 경로는 OpenStreetMap 자료(ODbL)로 계산했습니다."
        onClick={(e) => { e.preventDefault(); void platform.openUrl("https://www.openstreetmap.org/copyright"); }}><span className="long">© OpenStreetMap contributors, ODbL</span><span className="short">© OpenStreetMap</span></a>
    </div>
  );
}

import * as maplibregl from "maplibre-gl";
import { platform } from "../platform";
import { currentTileSource } from "./tiles";

/**
 * map.snapshot: trailbackd asks for a map picture while it makes a book (the Mac takes one from
 * MKMapSnapshotter). `frame` is in Web Mercator units 0..1, y 0 at the north edge; x may pass 1 across
 * the date line. The answer is a JPEG in the temporary folder and the frame it really covers.
 */
export interface SnapshotRequest {
  frame: { x: number; y: number; width: number; height: number };
  width: number;
  height: number;
  style?: "light" | "dark";
  poi?: boolean;
}
export interface SnapshotResult {
  path: string; frame: SnapshotRequest["frame"];
  /** The tile sources' own credit, as plain text; the book prints it under the map ("지도: …"). */
  attribution: string;
}

const TIMEOUT = 25_000;
let serial = 0;

const lngOf = (x: number) => x * 360 - 180;
const latOf = (y: number) => (Math.atan(Math.sinh(Math.PI * (1 - 2 * y))) * 180) / Math.PI;
const xOf = (lng: number) => (lng + 180) / 360;
const yOf = (lat: number) => {
  const s = Math.sin((lat * Math.PI) / 180);
  return 0.5 - Math.log((1 + s) / (1 - s)) / (4 * Math.PI);
};

export async function mapSnapshot(request: SnapshotRequest): Promise<SnapshotResult> {
  const { frame, width, height } = request;
  if (!(width > 0 && height > 0 && frame.width > 0 && frame.height > 0)) throw new Error("map.snapshot: empty frame");
  const holder = document.createElement("div");
  holder.style.cssText = `position:fixed;left:-${width + 100}px;top:0;width:${width}px;height:${height}px;pointer-events:none;`;
  document.body.appendChild(holder);
  const source = currentTileSource();
  const centerX = frame.x + frame.width / 2, centerY = frame.y + frame.height / 2;
  // MapLibre draws 512-pixel tiles: the zoom at which `frame.width` of the world is `width` pixels.
  const zoom = Math.log2(width / (frame.width * 512));
  const map = new maplibregl.Map({
    container: holder,
    style: request.style === "dark" ? source.dark : source.light,
    center: [lngOf(((centerX % 1) + 1) % 1), latOf(centerY)],
    zoom,
    interactive: false,
    attributionControl: false,
    pixelRatio: 1,
    fadeDuration: 0,
    renderWorldCopies: true,
    canvasContextAttributes: { preserveDrawingBuffer: true },
    localIdeographFontFamily: false,
  } as maplibregl.MapOptions);
  try {
    await withTimeout(new Promise<void>((resolve, reject) => {
      map.once("style.load", () => {
        // Points of interest off unless asked for (the Mac's pointOfInterestFilter = .excludingAll).
        if (!request.poi) {
          for (const layer of map.getStyle().layers ?? []) {
            if (layer.type === "symbol" && /poi/i.test(layer.id)) map.setLayoutProperty(layer.id, "visibility", "none");
          }
        }
        map.once("idle", () => resolve());
      });
      map.on("error", (e: any) => { if (!map.isStyleLoaded()) reject(e?.error ?? new Error("map style failed")); });
    }), TIMEOUT);
    const blob = await new Promise<Blob>((resolve, reject) =>
      map.getCanvas().toBlob((b) => (b ? resolve(b) : reject(new Error("no picture"))), "image/jpeg", 0.82));
    const path = await platform.writeTempFile(`map-${Date.now()}-${++serial}.jpg`, new Uint8Array(await blob.arrayBuffer()));
    const b = map.getBounds();
    const x = xOf(b.getWest()), right = xOf(b.getEast());
    return { path, frame: { x, y: yOf(b.getNorth()), width: right - x, height: yOf(b.getSouth()) - yOf(b.getNorth()) },
      attribution: attributionOf(map) };
  } finally {
    map.remove();
    holder.remove();
  }
}

/** The credits the style's sources carry (HTML links), as one plain line without repeats. */
function attributionOf(map: maplibregl.Map) {
  const parts: string[] = [];
  for (const source of Object.values(map.getStyle().sources ?? {})) {
    const html = (source as { attribution?: string }).attribution;
    if (!html) continue;
    const text = new DOMParser().parseFromString(html, "text/html").body.textContent ?? "";
    for (const part of text.split(/\s{2,}|\n/).map((t) => t.trim()).filter(Boolean)) if (!parts.includes(part)) parts.push(part);
  }
  return parts.join(" ") || "© OpenStreetMap contributors";
}

function withTimeout<T>(promise: Promise<T>, ms: number) {
  return Promise.race([promise, new Promise<T>((_, reject) => setTimeout(() => reject(new Error("map.snapshot timed out")), ms))]);
}

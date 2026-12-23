import type { StyleSpecification } from "maplibre-gl";

/**
 * The background map. A setting: a MapLibre style URL per appearance. The default is OpenFreeMap (https://openfreemap.org): OpenStreetMap vector tiles,
 * free, no key, no account, no usage limit, and the tiles can later be self-hosted from the same
 * planet file if Trailback ever needs its own copy.
 */
export interface TileSource {
  id: string;
  name: string;
  light: string;
  dark: string;
}

export const tileSources: TileSource[] = [
  { id: "openfreemap", name: "OpenFreeMap (OpenStreetMap)", light: "https://tiles.openfreemap.org/styles/liberty", dark: "https://tiles.openfreemap.org/styles/dark" },
  { id: "openfreemap-positron", name: "OpenFreeMap Positron (흐린 지도)", light: "https://tiles.openfreemap.org/styles/positron", dark: "https://tiles.openfreemap.org/styles/fiord" },
];

const STORAGE_KEY = "map.tileSource";
const CUSTOM_KEY = "map.customStyleURL";

export function currentTileSource(): TileSource {
  const custom = localStorage.getItem(CUSTOM_KEY);
  if (custom) return { id: "custom", name: custom, light: custom, dark: custom };
  const id = localStorage.getItem(STORAGE_KEY);
  return tileSources.find((s) => s.id === id) ?? tileSources[0];
}

export function setTileSource(id: string, customURL?: string) {
  if (id === "custom" && customURL) localStorage.setItem(CUSTOM_KEY, customURL);
  else { localStorage.removeItem(CUSTOM_KEY); localStorage.setItem(STORAGE_KEY, id); }
}

/** Drawn when the background cannot be fetched (offline): the routes still show on a plain ground. */
export function plainStyle(dark: boolean): StyleSpecification {
  return {
    version: 8,
    sources: {},
    layers: [{ id: "background", type: "background", paint: { "background-color": dark ? "#1e1f22" : "#eef0f2" } }],
  };
}

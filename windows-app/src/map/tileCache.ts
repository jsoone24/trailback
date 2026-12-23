import * as maplibregl from "maplibre-gl";

/**
 * The background map seen once is kept on this PC, so it still shows with no connection (the Mac's map keeps
 * what it has shown). Only OpenFreeMap's own address is kept, and only what the map asked for while it was
 * looked at: nothing is fetched ahead, which is what OpenFreeMap's terms ask for.
 *
 * Tiles, glyphs and sprites are named by version and do not change: they are read from the kept copy first.
 * The style and tile description change now and then: they come from the network first, the kept copy only
 * when there is no connection. The cache is trimmed to about 200 MB (oldest first).
 */
const PROTOCOL = "tbcache";
const CACHE = "trailback-map-v1";
const HOSTS = ["https://tiles.openfreemap.org/"];
const LIMIT_BYTES = 200 * 1024 * 1024;
const NETWORK_WAIT_MS = 6000;

/** The address MapLibre is asked to fetch: OpenFreeMap's go through the cache. */
export function cachedURL(url: string): string {
  return typeof caches !== "undefined" && HOSTS.some((h) => url.startsWith(h)) ? `${PROTOCOL}://${url}` : url;
}

let installed = false;
export function installTileCache() {
  if (installed || typeof caches === "undefined") return;
  installed = true;
  maplibregl.addProtocol(PROTOCOL, async (params, abort) => {
    const url = params.url.slice(PROTOCOL.length + 3);
    const cache = await caches.open(CACHE);
    const request = new Request(url);
    const changes = params.type === "json" || params.type === "string"; // style, tile description
    const fromCache = async () => {
      const hit = await cache.match(request);
      return hit ? hit : null;
    };
    let response: Response | null = null;
    if (!changes) response = await fromCache();
    if (!response) {
      try {
        const timeout = new AbortController();
        const timer = setTimeout(() => timeout.abort(), changes ? NETWORK_WAIT_MS : 30000);
        abort.signal.addEventListener("abort", () => timeout.abort());
        const fetched = await fetch(url, { signal: timeout.signal });
        clearTimeout(timer);
        if (!fetched.ok) throw new Error(`map fetch failed: ${fetched.status} ${fetched.statusText}`);
        void cache.put(request, fetched.clone()).then(trimSoon).catch(() => undefined);
        response = fetched;
      } catch (error) {
        if (abort.signal.aborted) throw error;
        response = await fromCache();
        if (!response) throw error;
      }
    }
    if (params.type === "json") return { data: await response.json() };
    if (params.type === "string") return { data: await response.text() };
    if (params.type === "image") return { data: await createImageBitmap(await response.blob()) };
    return { data: await response.arrayBuffer() };
  });
}

let trimming: number | undefined;
function trimSoon() {
  if (trimming) return;
  trimming = window.setTimeout(async () => {
    trimming = undefined;
    try {
      const cache = await caches.open(CACHE);
      const keys = await cache.keys();
      if (keys.length < 400) return;
      // Sizes are only known by reading the bodies: kept as a count limit, about 8 kB a tile.
      const limit = Math.floor(LIMIT_BYTES / 8192);
      if (keys.length > limit) for (const key of keys.slice(0, keys.length - limit)) await cache.delete(key);
    } catch { /* a cache that cannot be trimmed is left as it is */ }
  }, 20000);
}

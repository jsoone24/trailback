import { useEffect, useRef, useState } from "react";
import * as maplibregl from "maplibre-gl";
import type { FoundPlace, PlacesResult } from "../core/api";

/**
 * RecallMapSearchField + RecallMapSearchResults + RecallMapSearchMarker: 지도에서 장소 찾기. Each
 * keystroke asks the core after a short pause; an answer for older text is dropped. Choosing a place
 * moves the map to it and marks it; 이 근처 사진 보기 picks the trip's photos there.
 */
export function MapSearch({ map, search, onShowPhotos, focusRequest }: {
  map: maplibregl.Map | null;
  search(text: string, viewport: { latitude: number; longitude: number; latitudeSpan: number; longitudeSpan: number }): Promise<PlacesResult>;
  onShowPhotos(photoIDs: string[]): void;
  /** Bumped by 지도에서 장소 찾기 (Ctrl+F): the field takes the focus. */
  focusRequest: number;
}) {
  const [text, setText] = useState("");
  const [answer, setAnswer] = useState<PlacesResult | null>(null);
  const [searching, setSearching] = useState(false);
  const [open, setOpen] = useState(false);
  const [highlighted, setHighlighted] = useState<number | null>(null);
  const [chosen, setChosen] = useState<FoundPlace | null>(null);
  const field = useRef<HTMLInputElement>(null);
  const latest = useRef("");
  const marker = useRef<maplibregl.Marker | null>(null);

  useEffect(() => { if (focusRequest > 0) { field.current?.focus(); field.current?.select(); } }, [focusRequest]);

  const clear = () => { setText(""); setAnswer(null); setOpen(false); setHighlighted(null); setChosen(null); latest.current = ""; };

  useEffect(() => {
    latest.current = text;
    if (text.trim().length <= 1 || !map) { setAnswer(null); setSearching(false); return; }
    setSearching(true);
    const timer = setTimeout(() => {
      const b = map.getBounds(), c = map.getCenter();
      search(text, { latitude: c.lat, longitude: c.lng, latitudeSpan: b.getNorth() - b.getSouth(), longitudeSpan: b.getEast() - b.getWest() })
        .then((result) => {
          if (latest.current !== result.text) return;
          setAnswer(result); setSearching(false); setOpen(true);
          setHighlighted(result.places.length ? 0 : null);
        })
        .catch(() => { if (latest.current === text) setSearching(false); });
    }, 150);
    return () => clearTimeout(timer);
  }, [text, map, search]);

  const choose = (place: FoundPlace) => {
    if (!map) return;
    const [lng, lat] = place.coordinates;
    const box = place.bounds && radiusMetres(place.bounds) > 60
      ? place.bounds
      : around(lng, lat, place.cameraRadiusMetres);
    map.fitBounds([[box[0], box[1]], [box[2], box[3]]], { padding: 40, maxZoom: 17, duration: 300 });
    setChosen(place); setOpen(false);
  };
  const showPhotos = (place: FoundPlace) => {
    if (!place.nearbyPhotoIDs.length) return;
    if (chosen?.id !== place.id) choose(place);
    onShowPhotos(place.nearbyPhotoIDs);
  };

  // The chosen place's card and pin on the map.
  useEffect(() => {
    marker.current?.remove(); marker.current = null;
    if (!map || !chosen) return;
    const element = document.createElement("div");
    element.className = "map-search-marker";
    element.setAttribute("role", "group");
    element.setAttribute("aria-label", `찾은 장소: ${chosen.title}, ${chosen.kindLabel}`);
    const card = document.createElement("div"); card.className = "map-search-card";
    const words = document.createElement("div");
    const title = document.createElement("div"); title.className = "headline"; title.textContent = chosen.title;
    const kind = document.createElement("div"); kind.className = "caption supporting"; kind.textContent = chosen.kindLabel;
    words.append(title, kind); card.append(words);
    if (chosen.nearbyPhotoIDs.length) {
      const photos = document.createElement("button"); photos.type = "button"; photos.className = "small-button";
      photos.textContent = `이 근처 사진 보기 · ${chosen.nearbyPhotoIDs.length}장`;
      photos.onclick = () => onShowPhotos(chosen.nearbyPhotoIDs);
      card.append(photos);
    }
    const close = document.createElement("button"); close.type = "button"; close.className = "icon-button";
    close.textContent = "✕"; close.title = "찾은 장소 표시 지우기 (Esc)"; close.setAttribute("aria-label", "표시 지우기");
    close.onclick = clear;
    card.append(close);
    const pin = document.createElement("div"); pin.className = "map-search-pin"; pin.setAttribute("aria-hidden", "true");
    element.append(card, pin);
    for (const event of ["mousedown", "click", "dblclick"]) element.addEventListener(event, (e) => e.stopPropagation());
    marker.current = new maplibregl.Marker({ element, anchor: "bottom" }).setLngLat(chosen.coordinates).addTo(map);
    return () => { marker.current?.remove(); marker.current = null; };
  }, [map, chosen, onShowPhotos]);

  const places = answer?.places ?? [];
  const note = noteText(answer?.notes ?? []);
  return (
    <div className="map-search" onMouseDown={(e) => e.stopPropagation()}>
      <input ref={field} type="search" className="map-search-field" value={text} placeholder="지도에서 장소 찾기"
        aria-label="지도에서 장소 찾기" title="명소·지명·역·공항, 이 여행의 장소를 찾아 지도를 옮깁니다 (Ctrl+F)"
        onChange={(e) => { if (e.target.value) setText(e.target.value); else clear(); }}
        onFocus={() => { if (answer) setOpen(true); }}
        onBlur={() => setTimeout(() => setOpen(false), 150)}
        onKeyDown={(e) => {
          if (e.key === "ArrowDown" || e.key === "ArrowUp") {
            e.preventDefault();
            if (!places.length) return;
            const by = e.key === "ArrowDown" ? 1 : -1;
            setOpen(true);
            setHighlighted((h) => (h === null ? 0 : Math.min(places.length - 1, Math.max(0, h + by))));
          } else if (e.key === "Enter") {
            e.preventDefault();
            const place = places[highlighted ?? 0];
            if (place) choose(place);
          } else if (e.key === "Escape") {
            e.preventDefault();
            if (!text && !chosen) field.current?.blur(); else clear();
          }
        }} />
      {open && text.trim().length > 1 && (
        <div className="map-search-results" role="listbox" aria-label="찾은 장소">
          {places.map((place, index) => (
            <div key={place.id} className={`map-search-row ${index === highlighted ? "highlighted" : ""}`} role="option"
              aria-selected={index === highlighted} onMouseEnter={() => setHighlighted(index)}>
              <button type="button" className="map-search-choose" onMouseDown={(e) => e.preventDefault()} onClick={() => choose(place)}
                aria-label={`${place.title}, ${detailText(place)}, 지도에서 보기`}>
                <span className="map-search-symbol" aria-hidden="true">{SYMBOL[place.kind] ?? "•"}</span>
                <span className="map-search-words">
                  <span className="map-search-title">{place.title}</span>
                  <span className="map-search-detail caption">{detailText(place)}</span>
                </span>
              </button>
              <button type="button" className="map-search-photos" onMouseDown={(e) => e.preventDefault()} onClick={() => showPhotos(place)}
                disabled={!place.nearbyPhotoIDs.length} style={{ visibility: place.nearbyPhotoIDs.length ? "visible" : "hidden" }}
                title={`이 근처 사진 보기 · ${place.nearbyPhotoIDs.length}장`} aria-label={`이 근처 사진 보기, ${place.nearbyPhotoIDs.length}장`}>
                ▣
              </button>
            </div>
          ))}
          {!places.length && <div className="map-search-empty supporting">{searching ? "찾는 중…" : "찾은 장소가 없습니다"}</div>}
          {note && <div className="map-search-note caption supporting">{note}</div>}
        </div>
      )}
    </div>
  );
}

/** RecallMapSearchText.symbol, drawn as plain marks. */
const SYMBOL: Record<string, string> = { landmark: "⌂", settlement: "▦", station: "═", airport: "✈", visit: "✓", photoSpot: "◉", tripPlace: "⌖" };

/** The kind, then the name it matched under (when it is not the one shown) or the place's detail. */
function detailText(place: FoundPlace) {
  const shown = place.title.replace(/\s+/g, "").toLowerCase();
  const matched = place.matchedName && place.matchedName.replace(/\s+/g, "").toLowerCase() !== shown ? place.matchedName : null;
  return [place.kindLabel, matched ?? place.detail].filter(Boolean).join(" · ");
}

function noteText(notes: string[]) {
  if (notes.includes("placeStoreMissing")) return "이 여행의 장소에서 찾았습니다.";
  if (notes.includes("placeSearchListMissing")) return "장소 목록이 없어 지금은 지도 주변과 여행지 근처에서만 찾습니다.";
  return null;
}

/** Half the bounds' diagonal, in metres. */
function radiusMetres([w, s, e, n]: [number, number, number, number]) {
  const lat = ((s + n) / 2) * Math.PI / 180;
  const dx = (e - w) * 111_320 * Math.cos(lat), dy = (n - s) * 110_540;
  return Math.hypot(dx, dy) / 2;
}
function around(lng: number, lat: number, metres: number): [number, number, number, number] {
  const dLat = metres / 110_540, dLng = metres / (111_320 * Math.max(0.01, Math.cos(lat * Math.PI / 180)));
  return [lng - dLng, lat - dLat, lng + dLng, lat + dLat];
}

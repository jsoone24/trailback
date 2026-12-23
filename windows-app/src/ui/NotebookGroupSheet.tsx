import { useEffect, useRef, useState } from "react";
import * as maplibregl from "maplibre-gl";
import { platform } from "../platform";
import { currentTileSource } from "../map/tiles";
import { Dialog } from "./Dialog";
import type { Core, DayPhoto, NotebookGroup } from "../core/api";

/** RecallNotebookPlaceView: a group's pins on a small map, its photos in a strip, and the way back to its day. */
export function NotebookGroupSheet({ core, tripID, group, dark, onReveal, onClose }: {
  core: Core; tripID: string; group: NotebookGroup; dark: boolean;
  onReveal(group: NotebookGroup, photoID: string | null): void; onClose(): void;
}) {
  const [selected, setSelected] = useState<string | null>(group.cover ?? group.photos[0]?.id ?? null);
  const [thumbs, setThumbs] = useState<Map<string, DayPhoto>>(new Map());
  const box = useRef<HTMLDivElement>(null);
  const mapRef = useRef<maplibregl.Map | null>(null);
  const markers = useRef<{ marker: maplibregl.Marker; element: HTMLElement; ids: string[] }[]>([]);

  useEffect(() => {
    let live = true;
    core.dayPhotos(tripID, group.day).then((r) => { if (live) setThumbs(new Map(r.photos.map((p) => [p.photoID, p]))); }).catch(() => {});
    return () => { live = false; };
  }, [core, tripID, group.day]);

  useEffect(() => {
    if (!box.current || group.points.length === 0) return;
    const source = currentTileSource();
    const map = new maplibregl.Map({ container: box.current, style: dark ? source.dark : source.light, attributionControl: { compact: true }, dragRotate: false, localIdeographFontFamily: false });
    mapRef.current = map;
    const bounds = new maplibregl.LngLatBounds();
    markers.current = group.points.map((point) => {
      const element = document.createElement("button");
      element.className = "notebook-pin";
      element.textContent = point.photoIDs.length === 1 ? `${point.number}` : `${point.number} · ${point.photoIDs.length}장`;
      element.addEventListener("click", (e) => {
        e.stopPropagation();
        setSelected((cur) => { const i = cur ? point.photoIDs.indexOf(cur) : -1; return i >= 0 ? point.photoIDs[(i + 1) % point.photoIDs.length] : point.photoIDs[0]; });
      });
      bounds.extend([point.longitude, point.latitude]);
      return { marker: new maplibregl.Marker({ element }).setLngLat([point.longitude, point.latitude]).addTo(map), element, ids: point.photoIDs };
    });
    map.fitBounds(bounds, { padding: 40, maxZoom: 16, duration: 0 });
    return () => { markers.current.forEach((m) => m.marker.remove()); map.remove(); mapRef.current = null; };
  }, [group, dark]);
  useEffect(() => { markers.current.forEach((m) => m.element.classList.toggle("on", !!selected && m.ids.includes(selected))); }, [selected, group]);

  const info = group.photos.find((p) => p.id === selected);
  const point = group.points.find((p) => selected && p.photoIDs.includes(selected));
  return (
    <Dialog title={group.title} onCancel={onClose} width={560}>
      <div className="notebook-sheet">
        {group.chapter && <div className="caption supporting">{group.chapter}</div>}
        {group.points.length > 0 ? <div className="notebook-map" ref={box} /> : <div className="supporting">표시할 촬영 위치가 없습니다.</div>}
        {info && (
          <div className="caption notebook-basis">
            {info.mapped && point
              ? <><span>{info.basisWords}</span><span className="spacer" />
                  <button type="button" onClick={() => mapRef.current?.easeTo({ center: [point.longitude, point.latitude], zoom: 17 })}>이 사진 위치 확대</button>
                  <button type="button" onClick={() => { const b = new maplibregl.LngLatBounds(); group.points.forEach((q) => b.extend([q.longitude, q.latitude])); mapRef.current?.fitBounds(b, { padding: 40, maxZoom: 16 }); }}>전체 보기</button></>
              : <span className="supporting">선택한 사진은 지도에 표시할 위치 근거가 없습니다.</span>}
          </div>
        )}
        <div className="notebook-strip">
          {group.photos.map((p) => {
            const t = thumbs.get(p.id);
            return (
              <button key={p.id} type="button" className={`notebook-photo ${p.id === selected ? "selected" : ""}`} onClick={() => setSelected(p.id)}>
                {t?.thumbPath ? <img src={platform.fileUrl(t.thumbPath)} alt="" draggable={false} /> : <span className="photo-missing" />}
                <span className="caption">{p.number}{p.mapped ? "" : " · 위치 미표시"}</span>
              </button>
            );
          })}
        </div>
        <div className="sheet-actions">
          <button type="button" onClick={() => { onReveal(group, selected); onClose(); }}>일정에서 이 묶음 보기</button>
          <span className="spacer" />
          <button type="button" onClick={onClose}>닫기</button>
        </div>
      </div>
    </Dialog>
  );
}

import { useCallback, useEffect, useRef, useState } from "react";
import type { Core, DrawMode, EditResult, RouteDraft } from "../core/api";

/**
 * 경로 그리기 (RecallOwnerRouteDraft + RecallRouteDrawingPanel): a route the owner draws between two photos
 * on the day map. Each click adds a point after the chosen one; each leg between two points is asked of
 * the core (route.leg) in the leg's mode; 저장 sends the points and legs back (route.save).
 */

export const DRAW_MODES: { mode: DrawMode; title: string }[] = [
  { mode: "Walking", title: "걷기" }, { mode: "Road vehicle", title: "차량" }, { mode: "Cycling", title: "자전거" }, { mode: "Unknown", title: "직선" },
];
/** RecallOwnerRoute.maximumWaypoints. */
const MAX_POINTS = 64;

export interface DrawNode { id: string; at: [number, number]; role: "start" | "via" | "end" }
export interface DrawLeg { key: string; line: [number, number][]; state: "pending" | "routed" | "unrouted"; leg?: unknown }
export interface Drawing {
  nodes: DrawNode[];
  legs: DrawLeg[];
  selected: string | null;
  add(at: [number, number]): void;
  move(id: string, at: [number, number]): void;
  select(id: string): void;
  remove(id: string): void;
}

const legKey = (a: [number, number], b: [number, number], mode: DrawMode) => `${a.join(",")}>${b.join(",")}:${mode}`;
const meters = (line: [number, number][]) => {
  let total = 0;
  for (let i = 1; i < line.length; i++) {
    const [la1, lo1] = line[i - 1].map((d) => (d * Math.PI) / 180), [la2, lo2] = line[i].map((d) => (d * Math.PI) / 180);
    const h = Math.sin((la2 - la1) / 2) ** 2 + Math.cos(la1) * Math.cos(la2) * Math.sin((lo2 - lo1) / 2) ** 2;
    total += 2 * 6371000 * Math.asin(Math.sqrt(h));
  }
  return total;
};
const distanceText = (m: number) => (m < 1000 ? `${Math.round(m)}m` : `${(m / 1000).toFixed(1)}km`);

export function useRouteDrawing(core: Core, tripID: string, onSaved: (result: EditResult) => void, onStatus: (text: string) => void) {
  const [draft, setDraft] = useState<RouteDraft | null>(null);
  const [nodes, setNodes] = useState<DrawNode[]>([]);
  const [modes, setModes] = useState<DrawMode[]>([]);
  const [selected, setSelected] = useState<string | null>(null);
  const [pickerMode, setPickerMode] = useState<DrawMode>(() => (localStorage.getItem("route.drawMode") as DrawMode) || "Walking");
  const [saving, setSaving] = useState(false);
  // Legs found so far, by their two points and mode, kept while the drawing is open.
  const [found, setFound] = useState<Map<string, { line: [number, number][]; leg: unknown; routed: boolean }>>(new Map());
  const asked = useRef(new Set<string>());

  const start = useCallback(async (params: { movementID?: string; routeID?: string; startPhotoID?: string; endPhotoID?: string }, mode?: DrawMode) => {
    try {
      const d = await core.routeDraft({ tripID, ...params });
      const points = d.waypoints?.length ? d.waypoints : [d.start.coordinates, d.end.coordinates];
      const list: DrawNode[] = points.map((at, i) => ({ id: `n${i}-${Date.now()}`, at, role: i === 0 ? "start" : i === points.length - 1 ? "end" : "via" }));
      const first = mode ?? pickerMode;
      setDraft(d); setNodes(list); setModes(list.slice(1).map(() => first)); setSelected(null); setPickerMode(first);
      setFound(new Map()); asked.current = new Set();
      return true;
    } catch (e) { onStatus((e as Error).message); return false; }
  }, [core, tripID, pickerMode, onStatus]);

  // Every leg the drawing needs, asked once each.
  useEffect(() => {
    if (!draft) return;
    for (let i = 1; i < nodes.length; i++) {
      const a = nodes[i - 1].at, b = nodes[i].at, mode = modes[i - 1] ?? pickerMode, key = legKey(a, b, mode);
      if (asked.current.has(key)) continue;
      asked.current.add(key);
      core.routeLeg(tripID, a, b, mode).then((r) => {
        const routed = mode !== "Unknown" && r.coordinates.length > 2;
        setFound((m) => new Map(m).set(key, { line: r.coordinates, leg: r.leg, routed: routed || mode === "Unknown" }));
      }).catch(() => setFound((m) => new Map(m).set(key, { line: [a, b], leg: undefined, routed: false })));
    }
  }, [draft, nodes, modes, pickerMode, core, tripID]);

  const legs: DrawLeg[] = nodes.slice(1).map((node, i) => {
    const a = nodes[i].at, mode = modes[i] ?? pickerMode, key = legKey(a, node.at, mode);
    const leg = found.get(key);
    return leg ? { key, line: leg.line, state: leg.routed ? "routed" : "unrouted", leg: leg.leg } : { key, line: [a, node.at], state: "pending" };
  });

  const add = useCallback((at: [number, number]) => {
    setNodes((list) => {
      if (list.length >= MAX_POINTS) return list;
      let index = list.findIndex((n) => n.id === selected);
      if (index < 0) index = list.length - 1;
      if (list[index].role === "end") index -= 1;
      const node: DrawNode = { id: `v${Date.now()}`, at, role: "via" };
      setModes((m) => { const next = [...m]; next.splice(index, 0, m[index] ?? pickerMode); return next; });
      setSelected(node.id);
      return [...list.slice(0, index + 1), node, ...list.slice(index + 1)];
    });
  }, [selected, pickerMode]);
  const move = useCallback((id: string, at: [number, number]) => {
    setNodes((list) => list.map((n) => (n.id === id && n.role === "via" ? { ...n, at } : n)));
    setSelected(id);
  }, []);
  /** 점 지우기 / Delete: the chosen point, else the last one added. */
  const removePoint = useCallback((id?: string) => {
    setNodes((list) => {
      const vias = list.filter((n) => n.role === "via");
      const target = vias.find((n) => n.id === (id ?? selected)) ?? (id ? undefined : vias.at(-1));
      if (!target) return list;
      const index = list.indexOf(target);
      setModes((m) => { const next = [...m]; next.splice(index, 1); return next; });
      setSelected(null);
      return list.filter((n) => n !== target);
    });
  }, [selected]);
  /** The picker sets the mode from the chosen point to the end ("고른 점부터 도착까지의 이동 수단"). */
  const chooseMode = useCallback((mode: DrawMode) => {
    localStorage.setItem("route.drawMode", mode);
    setPickerMode(mode);
    setModes((m) => {
      const from = Math.max(0, nodes.findIndex((n) => n.id === selected));
      return m.map((x, i) => (i >= from ? mode : x));
    });
  }, [nodes, selected]);
  const cancel = useCallback(() => { setDraft(null); setNodes([]); setModes([]); setSelected(null); }, []);
  const save = useCallback(async () => {
    if (!draft || saving) return;
    if (legs.some((l) => l.state === "pending")) { onStatus("경로를 찾는 중입니다 · 잠시 후 다시 저장하세요"); return; }
    setSaving(true);
    try {
      const result = await core.saveRoute({ tripID, startPhotoID: draft.start.photoID, endPhotoID: draft.end.photoID,
        waypoints: nodes.map((n) => n.at), legs: legs.map((l) => l.leg), routeID: draft.editingRouteID ?? undefined, dayKey: draft.dayKey });
      cancel();
      onSaved(result);
    } catch (e) { onStatus((e as Error).message); }
    finally { setSaving(false); }
  }, [draft, saving, legs, nodes, core, tripID, cancel, onSaved, onStatus]);

  const vias = nodes.filter((n) => n.role === "via").length;
  const length = legs.reduce((sum, l) => sum + meters(l.line), 0);
  const time = (iso?: string) => (iso && draft ? new Date(iso).toLocaleTimeString("en-GB", { timeZone: draft.zoneID, hour: "2-digit", minute: "2-digit" }) : "");
  const statusText = draft ? [`${time(draft.start.time)} → ${time(draft.end.time)}`, vias > 0 ? `점 ${vias}개` : null, distanceText(length),
    vias === 0 ? "지도를 누르면 지나간 점이 더해집니다" : null].filter(Boolean).join(" · ") : "";
  const drawing: Drawing | null = draft ? { nodes, legs, selected, add, move, select: setSelected, remove: (id) => removePoint(id) } : null;
  return { active: !!draft, drawing, start, cancel, save, removePoint, chooseMode, pickerMode, statusText, saving,
    finding: legs.some((l) => l.state === "pending"), hasSelectedVia: nodes.some((n) => n.id === selected && n.role === "via") };
}

export type RouteDrawingState = ReturnType<typeof useRouteDrawing>;

/** The one row under the day map while a route is drawn: the mode, where the drawing stands, 취소 and 저장. */
export function RouteDrawingPanel({ state }: { state: RouteDrawingState }) {
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if ((e.target as HTMLElement | null)?.closest("input, textarea")) return;
      if (e.key === "Escape") { e.preventDefault(); state.cancel(); }
      else if (e.key === "Enter") { e.preventDefault(); void state.save(); }
      else if (e.key === "Delete" || e.key === "Backspace") { e.preventDefault(); state.removePoint(); }
      else if ((e.ctrlKey || e.metaKey) && e.altKey && /^[1-4]$/.test(e.key)) { e.preventDefault(); state.chooseMode(DRAW_MODES[Number(e.key) - 1].mode); }
    };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, [state]);
  return (
    <div className="map-placing-panel" role="toolbar" aria-label="경로 그리기">
      <div className="segmented" role="radiogroup" aria-label="이동 수단"
        title={"고른 점부터 도착까지의 이동 수단 · " + DRAW_MODES.map((m, i) => `${m.title} Ctrl+Alt+${i + 1}`).join(" · ")}>
        {DRAW_MODES.map((m, i) => (
          <button key={m.mode} type="button" role="radio" aria-checked={state.pickerMode === m.mode} className={state.pickerMode === m.mode ? "on" : ""}
            title={`${m.title} · Ctrl+Alt+${i + 1}`} onClick={() => state.chooseMode(m.mode)}>{m.title}</button>
        ))}
      </div>
      <span className="supporting tabular">{state.statusText}</span>
      {(state.finding || state.saving) && <span className="spinner small" aria-hidden="true" />}
      <span className="spacer" />
      {state.hasSelectedVia && <button type="button" title="고른 점을 지웁니다 · Delete" onClick={() => state.removePoint()}>점 지우기</button>}
      <button type="button" title="그리던 경로를 닫습니다 · Esc" onClick={state.cancel}>취소</button>
      <button type="button" className="prominent" title="이 경로를 저장합니다 · Enter" disabled={state.saving} onClick={() => void state.save()}>저장</button>
    </div>
  );
}

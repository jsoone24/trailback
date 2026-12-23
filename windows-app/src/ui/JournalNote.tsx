import { Fragment, useEffect, useRef, useState } from "react";
import { blocks as readBlocks, inline, STYLE, type Block, type InlineRun } from "./markdown";
import { showMenu, type MenuItem } from "./ContextMenu";
import { platform } from "../platform";

/** The screen that owns the core says where a memo's attachment (journey-attachment:ID) is on disk. */
let attachmentPath: (id: string) => Promise<string | null> = async () => null;
let attachmentOpener: ((path: string, label: string) => void) | null = null;
export function setAttachmentOpener(open: ((path: string, label: string) => void) | null) { attachmentOpener = open; }
const openAttachment = (p: string, label: string) => { if (attachmentOpener) attachmentOpener(p, label); else void platform.openFile(p); };
export function setAttachmentResolver(resolve: (id: string) => Promise<string | null>) { attachmentPath = resolve; }

function AttachedImage({ id, label }: { id: string; label: string }) {
  const [src, setSrc] = useState<string | null>(null);
  useEffect(() => { let live = true; void attachmentPath(id).then((p) => { if (live && p) setSrc(platform.fileUrl(p)); }); return () => { live = false; }; }, [id]);
  return src ? <img className="memo-image" src={src} alt={label} title={`${label || "첨부 사진"} · 클릭하면 크게 엽니다`} draggable={false} role="button" tabIndex={0}
    onClick={(e) => { e.stopPropagation(); void attachmentPath(id).then((p) => { if (p) openAttachment(p, label); }); }}
    onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); e.stopPropagation(); void attachmentPath(id).then((p) => { if (p) openAttachment(p, label); }); } }} /> : <span className="caption supporting">[{label || "이미지"}]</span>;
}

/**
 * A memo where it stands in the day's itinerary (JournalNotebookBlock): its text as it reads, a click
 * goes on writing it (Esc ends that), and it saves after a pause in typing and when it is left.
 */
const NOTE_DRAG = "application/x-trailback-note";

export function JournalNote({ text, blocks, index, count, autofocus, onSave, onMove, onRemove, onLeaveEmpty, onDone, onAttach }: {
  /** 사진·파일 넣기: the Markdown for the files the owner chose (journal.attach); absent when the core cannot. */
  onAttach?(paths?: string[], pasted?: File[]): Promise<string[]>;
  text: string;
  blocks?: Block[];
  index: number;
  count: number;
  autofocus?: boolean;
  onSave(text: string): Promise<void | boolean>;
  onMove(by: number): void;
  onRemove(): void;
  /** Left while still empty: a new memo with nothing in it goes away (dropNewNoteIfEmpty). */
  onLeaveEmpty(): void;
  /** Left with words in it. */
  onDone?(): void;
}) {
  const [over, setOver] = useState(false);
  const [writing, setWriting] = useState(autofocus || !text);
  const [draft, setDraft] = useState(text);
  const field = useRef<HTMLTextAreaElement>(null);
  const saved = useRef(text);
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);

  // A new text from the core (read again) replaces what shows, unless the owner is typing.
  const writingRef = useRef(writing);
  writingRef.current = writing;
  useEffect(() => { if (!writingRef.current) { setDraft(text); saved.current = text; } }, [text]);
  useEffect(() => { if (writing && autofocus) field.current?.focus(); }, [writing, autofocus]);
  useEffect(() => {
    const el = field.current;
    if (el) { el.style.height = "auto"; el.style.height = `${el.scrollHeight + 2}px`; }
  }, [draft, writing]);

  // Quitting (or closing the window) while a memo is still waiting for its pause: it is written first.
  const draftRef = useRef(draft); draftRef.current = draft;
  const onSaveRef = useRef(onSave); onSaveRef.current = onSave;
  useEffect(() => {
    const flush = (e: Event) => {
      const value = draftRef.current;
      if (value === saved.current) return;
      clearTimeout(timer.current);
      const before = saved.current;
      saved.current = value;
      // Resolves false when the write failed, so quitting can ask; the text stays unsaved for another try.
      (e as CustomEvent<{ pending: Promise<unknown>[] }>).detail.pending.push(Promise.resolve(onSaveRef.current(value)).then((r) => {
        if (r === false) saved.current = before;
        return r !== false;
      }).catch(() => { saved.current = before; return false; }));
    };
    window.addEventListener("trailback:flush", flush);
    return () => window.removeEventListener("trailback:flush", flush);
  }, []);

  const save = (value: string) => {
    clearTimeout(timer.current);
    if (value === saved.current) return;
    saved.current = value;
    void onSave(value);
  };
  const change = (value: string) => {
    setDraft(value);
    clearTimeout(timer.current);
    timer.current = setTimeout(() => save(value), 800);
  };
  const leave = () => {
    save(draft);
    if (!draft.trim()) onLeaveEmpty(); else { setWriting(false); onDone?.(); }
  };
  const begin = () => { setWriting(true); requestAnimationFrame(() => field.current?.focus()); };
  // Files let go on the memo (JournalNotebookCellEditor's onDrop(.fileURL)) go in like 사진·파일 넣기….
  const box = useRef<HTMLDivElement>(null);
  const attach = (paths?: string[], pasted?: File[], at?: number) => {
    void onAttach?.(paths, pasted).then((md) => {
      if (md.length === 0) return;
      // Pasted files go in at the cursor, like the Mac editor; chosen or dropped ones at the end.
      const add = md.join("\n\n");
      const next = at !== undefined ? draft.slice(0, at) + (at > 0 && !draft.slice(0, at).endsWith("\n") ? "\n\n" : "") + add + "\n\n" + draft.slice(at).replace(/^\n+/, "")
        : (draft.trim() ? draft.replace(/\s+$/, "") + "\n\n" : "") + add;
      setDraft(next); save(next.trimEnd());
    });
  };
  const attachRef = useRef(attach); attachRef.current = attach;
  useEffect(() => {
    if (!onAttach) return;
    let off: (() => void) | undefined, dead = false;
    void platform.onFileDrop((paths, x, y) => {
      const r = box.current?.getBoundingClientRect();
      if (r && x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) attachRef.current(paths);
    }).then((u) => { if (dead) u(); else off = u; });
    return () => { dead = true; off?.(); };
  }, [!!onAttach]);
  const menu = (x: number, y: number) => {
    const items: MenuItem[] = [
      { title: "글 편집", run: begin },
      ...(onAttach ? [{ title: "사진·파일 넣기…", run: () => attach() }] : []),
      { title: "", divider: true, run: () => {} },
      { title: "위로 이동", disabled: index === 0, run: () => onMove(-1) },
      { title: "아래로 이동", disabled: index >= count - 1, run: () => onMove(1) },
      { title: "", divider: true, run: () => {} },
      { title: "지우기", destructive: true, run: onRemove },
    ];
    showMenu(x, y, items);
  };

  return (
    <div ref={box} className={`journal-note${over ? " drop-over" : ""}`} onContextMenu={(e) => { e.preventDefault(); menu(e.clientX, e.clientY); }}
      onDragOver={(e) => { if (e.dataTransfer.types.includes(NOTE_DRAG)) { e.preventDefault(); setOver(true); } }}
      onDragLeave={() => setOver(false)}
      onDrop={(e) => {
        setOver(false);
        const from = e.dataTransfer.getData(NOTE_DRAG);
        if (!from) return;
        e.preventDefault();
        const delta = index - Number(from);
        if (delta !== 0) onMove(delta);
      }}>
      {writing ? (
        <textarea ref={field} className="journal-field" value={draft} placeholder="글 쓰기" rows={2}
          aria-label={`메모 글 · ${index + 1}`} title="마크다운"
          onChange={(e) => change(e.target.value)} onBlur={leave}
          onPaste={onAttach ? (e) => {
            // Files copied in Explorer, screenshots and images arrive as Files; plain text pastes as usual.
            const files = Array.from(e.clipboardData.files);
            if (files.length === 0) return;
            e.preventDefault(); attach(undefined, files, e.currentTarget.selectionStart);
          } : undefined}
          onKeyDown={(e) => { if (e.key === "Escape") { e.preventDefault(); (e.target as HTMLTextAreaElement).blur(); } }} />
      ) : (
        <div className="journal-text selectable" onClick={begin} role="button" tabIndex={0} aria-label="글 편집"
          onKeyDown={(e) => { if (e.key === "Enter") begin(); }}>
          <Markdown blocks={blocks && draft === text ? blocks : readBlocks(draft)} />
        </div>
      )}
      <span className="journal-grip" draggable title="끌어서 순서 바꾸기" aria-hidden="true"
        onDragStart={(e) => { e.dataTransfer.setData(NOTE_DRAG, String(index)); e.dataTransfer.effectAllowed = "move"; }}>⠿</span>
      <button className="journal-tools" aria-label="메모 작업" title="메모 작업"
        onClick={(e) => { const r = (e.target as HTMLElement).getBoundingClientRect(); menu(r.left, r.bottom + 2); }}>…</button>
    </div>
  );
}

export function Markdown({ blocks }: { blocks: Block[] }) {
  return (
    <div className="markdown">
      {blocks.map((b, i) => {
        switch (b.type) {
          case "paragraph": return <p key={i}><Inline runs={b.runs ?? inline(b.text)} /></p>;
          case "heading": { const H = (b.level === 1 ? "h2" : b.level === 2 ? "h3" : "h4") as "h2"; return <H key={i} className={`md-h${Math.min(b.level, 3)}`}><Inline runs={b.runs ?? inline(b.text)} /></H>; }
          case "listItem": return <div key={i} className="md-li" style={{ paddingLeft: Math.min(b.depth, 6) * 18 }}><span className="md-marker">{b.marker}</span><span><Inline runs={b.runs ?? inline(b.text)} /></span></div>;
          case "quote": return <blockquote key={i}><Inline runs={b.runs ?? inline(b.text)} /></blockquote>;
          case "code": return <pre key={i} className="md-code">{b.text}</pre>;
          case "rule": return <hr key={i} />;
          case "image": return <AttachedImage key={i} id={b.id} label={b.label} />;
        }
      })}
    </div>
  );
}

function Inline({ runs }: { runs: InlineRun[] }) {
  return (
    <>
      {runs.map((r, i) => {
        const s = r.style ?? 0;
        let node: React.ReactNode = r.text;
        if (s & STYLE.code) node = <code>{node}</code>;
        if (s & STYLE.strong) node = <strong>{node}</strong>;
        if (s & STYLE.emphasized) node = <em>{node}</em>;
        if (s & STYLE.strikethrough) node = <s>{node}</s>;
        if (r.link?.startsWith("journey-attachment:")) {
          const id = r.link.slice("journey-attachment:".length);
          node = <a href="#" onClick={(e) => { e.preventDefault(); e.stopPropagation(); void attachmentPath(id).then((p) => { if (p) void platform.openFile(p); }); }}>{node}</a>;
        } else if (r.link) node = <a href={r.link} target="_blank" rel="noreferrer" onClick={(e) => { if (/^https?:\/\//i.test(r.link ?? "")) { e.preventDefault(); e.stopPropagation(); void platform.openUrl(r.link!).catch(() => {}); } }}>{node}</a>;
        return <Fragment key={i}>{node}</Fragment>;
      })}
    </>
  );
}

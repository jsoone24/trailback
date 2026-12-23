import { useCallback, useEffect, useRef, useState } from "react";
import { useFocusTrap } from "./modalFocus";
import type { BookComposition, BookResult, BookSettings, Core } from "../core/api";
import { platform } from "../platform";
import { Confirm } from "./Dialog";

/** Jobs this sheet runs; the window's status line leaves them to it. */
export const sheetJobs = new Set<string>();

const sameSettings = (a: BookSettings | null, b: BookSettings) => !!a && JSON.stringify(a) === JSON.stringify(b);

/**
 * BookExportSheet (책 만들기, Ctrl+Shift+E): title, look, map and days on the left, the A4 preview on
 * the right, PDF로 저장… below. The choices save with the trip as they change; the preview is built again
 * a moment after they settle.
 */
export function BookExport({ core, tripID, tripTitle, day, onClose }: {
  core: Core; tripID: string; tripTitle: string; day?: string; onClose(): void;
}) {
  const [composition, setComposition] = useState<BookComposition | null>(null);
  const [settings, setSettings] = useState<BookSettings | null>(null);
  const [saveState, setSaveState] = useState<string | null>(null);
  const [result, setResult] = useState<BookResult | null>(null);
  const [rendered, setRendered] = useState<BookSettings | null>(null);
  const [rendering, setRendering] = useState<string | null>(null);
  const [progress, setProgress] = useState<number | null>(null);
  const [stopped, setStopped] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState<{ text: string; path?: string } | null>(null);
  const [saving, setSaving] = useState(false);
  const [page, setPage] = useState<number | null>(null);
  const [showsIssues, setShowsIssues] = useState(false);
  const [confirmsClose, setConfirmsClose] = useState(false);
  const sheet = useRef<HTMLDivElement>(null);
  useFocusTrap(sheet);
  const revision = useRef<string | undefined>(undefined);
  const savedSettings = useRef<BookSettings | null>(null);

  useEffect(() => {
    core.bookComposition(tripID, day).then((c) => {
      setComposition(c); revision.current = c.revisionID;
      const s: BookSettings = { title: c.title, layout: c.layout, includesMap: c.includesMap, includesRetainedPreviews: c.includesRetainedPreviews, order: c.order, selected: c.selected, captions: c.captions ?? [] };
      setSettings(s); savedSettings.current = s;
    }).catch((e) => setError(`책을 불러오지 못했습니다: ${(e as Error).message}`));
  }, [core, tripID, day]);

  // The choices save with the trip a moment after they change.
  useEffect(() => {
    if (!settings || sameSettings(savedSettings.current, settings)) return;
    const t = setTimeout(() => {
      setSaveState("저장 중…");
      const sent = settings;
      core.saveBookComposition({ tripID, ...sent, expectedRevisionID: revision.current })
        .then((r) => { revision.current = r.revisionID; savedSettings.current = sent; setSaveState("저장됨"); })
        .catch((e) => { setSaveState("저장하지 못함"); setError((e as Error).message); });
    }, 600);
    return () => clearTimeout(t);
  }, [core, tripID, settings]);

  const canRender = !!settings && !!settings.title.trim() && settings.selected.length > 0
    && settings.captions.every((c) => new TextEncoder().encode(c.text).length <= 1600);
  const render = useCallback(() => {
    if (!settings || !canRender) return;
    setError(""); setNotice(null); setStopped(false); setProgress(null);
    const sent = settings;
    core.renderBook({ tripID, ...sent }).then(({ jobID }) => { sheetJobs.add(jobID); setRendering(jobID); setRendered(sent); })
      .catch((e) => setError((e as Error).message));
  }, [core, tripID, settings, canRender]);

  // The preview is made again once the choices have settled.
  useEffect(() => {
    if (!canRender || sameSettings(rendered, settings!) || stopped) return;
    const t = setTimeout(render, 900);
    return () => clearTimeout(t);
  }, [settings, canRender, rendered, stopped, render]);

  useEffect(() => {
    const offProgress = core.onJobProgress((p) => { if (p.jobID === rendering) setProgress(p.fraction); });
    const offDone = core.onJobDone((d) => {
      if (d.jobID !== rendering) return;
      sheetJobs.delete(d.jobID); setRendering(null);
      if (d.outcome === "done" && d.book) { setResult(d.book); setPage(null); void platform.allowDirectory(d.book.pdfPath.replace(/[\\/][^\\/]*$/, "")); }
      else if (d.outcome === "cancelled") setStopped(true);
      else { setStopped(true); setError(d.failure?.message ?? "책을 만들지 못했습니다."); }
    });
    return () => { offProgress(); offDone(); };
  }, [core, rendering]);

  const stop = () => { if (rendering) { setStopped(true); void core.cancelJob(rendering).catch(() => undefined); } };
  const savePDF = async () => {
    if (!result || !settings) return;
    const to = await platform.pickSaveFile(`${settings.title.trim() || tripTitle}.pdf`, { name: "PDF", extensions: ["pdf"] });
    if (!to) return;
    setSaving(true); setError("");
    try { const r = await core.saveBookPDF({ pdfPath: result.pdfPath, to }); setNotice({ text: r.status, path: to }); }
    catch (e) { setError((e as Error).message); }
    finally { setSaving(false); }
  };
  const requestClose = () => {
    if (saving) { setError("PDF 저장이 끝난 뒤 다시 닫아주세요."); return; }
    if (rendering) void core.cancelJob(rendering).catch(() => undefined); // a finished job is no error
    if (saveState === "저장하지 못함") setConfirmsClose(true); else onClose();
  };
  useEffect(() => {
    const key = (e: KeyboardEvent) => { if (e.key === "Escape" && !confirmsClose) { e.preventDefault(); requestClose(); } };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  });

  const set = (change: Partial<BookSettings>) => { setSettings((s) => (s ? { ...s, ...change } : s)); setNotice(null); };
  const toggleDay = (id: string) => set({ selected: settings!.selected.includes(id) ? settings!.selected.filter((d) => d !== id) : [...settings!.selected, id] });
  const swap = (i: number, j: number) => { const order = [...settings!.order]; [order[i], order[j]] = [order[j], order[i]]; set({ order }); };
  const captionOf = (journalID: string, photoID: string) => settings!.captions.find((c) => c.journalID === journalID && c.photoID === photoID)?.text ?? "";
  const setCaption = (journalID: string, photoID: string, text: string) => {
    const rest = settings!.captions.filter((c) => !(c.journalID === journalID && c.photoID === photoID));
    set({ captions: text ? [...rest, { journalID, photoID, text }] : rest });
  };
  const dayByID = new Map(composition?.days.map((d) => [d.id, d]) ?? []);

  let footerText: React.ReactNode = null;
  if (composition && settings && !rendering) {
    if (!settings.title.trim()) footerText = "미리보기를 만들려면 책 제목을 입력하세요.";
    else if (settings.selected.length === 0) footerText = "넣을 날을 하나 이상 고르세요.";
    else if (error) footerText = <span className="error-text">⚠ {error}</span>;
    else if (notice) footerText = <>{notice.text} {notice.path && <button className="link" title="저장한 PDF를 기본 앱으로 엽니다" onClick={() => void platform.openFile(notice.path!)}>열기</button>}</>;
  } else if (error) footerText = <span className="error-text">⚠ {error}</span>;

  return (
    <div className="dialog-backdrop">
      <div className="dialog book-sheet" role="dialog" aria-modal="true" aria-label="책 만들기" ref={sheet}>
        <header className="book-head">
          <div>
            <div className="book-head-title"><h2 className="dialog-title">책 만들기</h2>{saveState && <span className="caption supporting">{saveState}</span>}</div>
            <div className="caption">{tripTitle}</div>
          </div>
          <button onClick={requestClose} disabled={saving}>닫기</button>
        </header>
        <div className="book-body">
          <div className="book-controls">
            {!settings ? (error ? null : <div className="unavailable"><div className="spinner" aria-hidden="true" /><p className="callout supporting">여행의 날 불러오는 중…</p></div>) : (
              <fieldset disabled={saving}>
                <div className="book-block">
                  <label className="headline" htmlFor="book-title">책 제목</label>
                  <input id="book-title" className="text-field" value={settings.title} placeholder="책 제목" onChange={(e) => set({ title: e.target.value })} />
                </div>
                <div className="book-block">
                  <span className="headline">모양</span>
                  <div className="segmented" role="radiogroup" aria-label="모양">
                    {([["journal", "글과 사진"], ["photobook", "사진 중심"]] as const).map(([v, t]) => (
                      <button key={v} type="button" role="radio" aria-checked={settings.layout === v} className={settings.layout === v ? "on" : ""} onClick={() => set({ layout: v })}>{t}</button>
                    ))}
                  </div>
                  <label className="check"><input type="checkbox" checked={settings.includesMap} onChange={(e) => set({ includesMap: e.target.checked })} /> 지도 포함</label>
                  <p className="caption supporting">여행 전체와 하루마다 경로를 그린 지도를 넣습니다.</p>
                  <p className="caption supporting">사진이 많은 날은 {composition!.photoLimit}장을 고르게 담습니다.</p>
                  <label className="check" title="이번 PDF에만 적용합니다. 미리보기로 넣은 사진은 '확인할 쪽'에 나옵니다.">
                    <input type="checkbox" checked={settings.includesRetainedPreviews} onChange={(e) => set({ includesRetainedPreviews: e.target.checked })} /> 원본이 없으면 저해상도 미리보기 사용
                  </label>
                </div>
                <div className="editor-divider" />
                <div className="book-days-head"><span className="headline">넣을 날</span><span className="caption">{settings.selected.length}개 선택</span></div>
                {composition!.offeredDay && (
                  <div className="book-quick">
                    <button type="button" title="지금 보던 날만 넣습니다" onClick={() => set({ selected: [composition!.offeredDay!] })}>이날만</button>
                    <button type="button" title="사진이 있는 날을 모두 넣습니다" onClick={() => set({ selected: settings.order.slice(0, 180) })}>여행 전체</button>
                  </div>
                )}
                {settings.order.length === 0 && <p className="callout">이 여행에는 아직 사진이 있는 날이 없습니다. 여행에 사진을 추가하면 날마다 일정 순서대로 담깁니다.</p>}
                <ul className="book-days">
                  {settings.order.map((id, i) => {
                    const d = dayByID.get(id);
                    if (!d) return null;
                    return (
                      <li key={id}>
                        <label className="check"><input type="checkbox" checked={settings.selected.includes(id)} onChange={() => toggleDay(id)} />
                          <span><span className="book-day-title">{d.title}</span><br /><span className="caption supporting">{d.detail}</span></span></label>
                        {d.photoIDs?.length > 0 && (
                          <details className="book-captions">
                            <summary>사진 설명 {d.photoIDs.length}장</summary>
                            <p className="caption supporting">여기 쓴 설명은 책에서 사진 아래에 들어갑니다.</p>
                            {d.photoIDs.map((pid) => <CaptionField key={pid} core={core} tripID={tripID} photoID={pid}
                              text={captionOf(id, pid)} onChange={(t) => setCaption(id, pid, t)} />)}
                          </details>
                        )}
                        <span className="book-day-move">
                          <button type="button" aria-label="위로" disabled={i === 0} onClick={() => swap(i, i - 1)}>↑</button>
                          <button type="button" aria-label="아래로" disabled={i === settings.order.length - 1} onClick={() => swap(i, i + 1)}>↓</button>
                        </span>
                      </li>
                    );
                  })}
                </ul>
                <p className="caption supporting">사진이 있는 날을 일정 순서대로 넣고, 쓴 글이 있으면 함께 넣습니다. 고른 날과 순서는 바로 저장됩니다.</p>
              </fieldset>
            )}
          </div>
          <div className="book-preview">
            {result ? (
              <>
                <h3 className="headline">A4 · {result.pageCount}쪽</h3>
                <iframe className="book-pdf" title="책 미리보기" key={`${result.sha256}:${page ?? 0}`}
                  src={`${platform.fileUrl(result.pdfPath)}${page ? `#page=${page}` : ""}`} />
                {result.issues.length > 0 && (
                  <div className="book-issues">
                    <button className="disclosure" aria-expanded={showsIssues} onClick={() => setShowsIssues(!showsIssues)}>
                      <span className={`chevron ${showsIssues ? "open" : ""}`} aria-hidden="true">›</span>확인할 쪽 {result.issues.length}개
                    </button>
                    {showsIssues && (
                      <div className="book-issue-list">
                        {result.issues.map((issue, i) => (
                          <div key={i} className="book-issue">
                            <div className="book-issue-head"><span className="headline">{issue.chapterDay} · {issue.filename}</span>
                              <button className="link" onClick={() => setPage(issue.pageNumber)}>{issue.pageNumber}쪽 보기</button></div>
                            <div>{issue.message}</div>
                            <div className="supporting">{issue.recovery}</div>
                          </div>
                        ))}
                      </div>
                    )}
                  </div>
                )}
              </>
            ) : !composition && !error ? (
              <div className="unavailable"><div className="spinner" aria-hidden="true" /></div>
            ) : rendering || (canRender && !error && !stopped) ? (
              <div className="unavailable"><div className="spinner" aria-hidden="true" /><p className="callout supporting">미리보기 만드는 중…</p></div>
            ) : composition && settings?.selected.length === 0 ? (
              <EmptyPreview title="넣을 날을 고르세요" message="넣을 날을 고르면 미리보기가 나타납니다." />
            ) : (
              <EmptyPreview title="미리보기가 없습니다" message="아래 안내를 확인한 뒤 다시 만들어 보세요." />
            )}
          </div>
        </div>
        <footer className="book-foot">
          {footerText && <div className="callout">{footerText}</div>}
          <div className="book-foot-row">
            {rendering && (
              <>
                <progress className={`status-progress ${progress === null ? "indeterminate" : ""}`} max={1} value={progress ?? undefined} />
                <span className="callout">책을 만드는 중…</span>
                <button onClick={stop}>멈추기</button>
              </>
            )}
            {!rendering && stopped && canRender && <button onClick={render}>미리보기 만들기</button>}
            <span className="status-spacer" />
            <button className="prominent" onClick={() => void savePDF()}
              disabled={!result || !settings || !sameSettings(rendered, settings) || !!rendering || saving}>{saving ? "저장 중…" : "PDF로 저장…"}</button>
          </div>
        </footer>
      </div>
      {confirmsClose && (
        <Confirm title="저장하지 못한 편집이 있습니다" message={composition ? "책 편집 내용을 저장하지 못했습니다. 일기와 저장한 PDF는 그대로입니다." : "책 제목·사진 설명의 길이나 고른 날 수가 한도를 넘었습니다. 일기와 저장한 PDF는 그대로입니다."}
          action="버리고 닫기" cancelLabel="계속 편집" destructive onCancel={() => setConfirmsClose(false)} onConfirm={onClose} />
      )}
    </div>
  );
}

/** BookPhotoCaptionField: the photo, its file name, and the text that goes under it in the book. */
function CaptionField({ core, tripID, photoID, text, onChange }: { core: Core; tripID: string; photoID: string; text: string; onChange(t: string): void }) {
  const [info, setInfo] = useState<{ filename: string; thumbPath?: string } | null>(null);
  useEffect(() => { core.photoInfo(photoID, tripID).then((i) => setInfo(i)).catch(() => undefined); }, [core, tripID, photoID]);
  const name = info?.filename ?? "이름 없는 사진";
  const valid = new TextEncoder().encode(text).length <= 1600 && !/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/.test(text);
  return (
    <div className="book-caption">
      <div className="book-caption-head">
        {info?.thumbPath && <img src={platform.fileUrl(info.thumbPath)} alt="" width={64} height={48} style={{ objectFit: "contain" }} />}
        <span className="caption">{name}</span>
      </div>
      <label className="caption">이 사진에 남길 설명
        <textarea className="text-field" rows={4} value={text} aria-label={`${name} 책 사진 설명`} onChange={(e) => onChange(e.target.value)} />
      </label>
      {valid ? <span className="caption supporting">책에만 들어가는 설명 · {[...text].length}자</span>
        : <span className="caption error-text">설명이 너무 길거나 사용할 수 없는 문자가 있습니다. 문장을 줄이거나 해당 문자를 지워주세요.</span>}
    </div>
  );
}

function EmptyPreview({ title, message }: { title: string; message: string }) {
  return (
    <div className="unavailable">
      <svg width="40" height="40" viewBox="0 0 24 24" aria-hidden="true"><path d="M4 5h7a2 2 0 0 1 2 2v12a2 2 0 0 0-2-2H4z M20 5h-7a2 2 0 0 0-2 2v12a2 2 0 0 1 2-2h7z" fill="none" stroke="currentColor" strokeWidth="1.4" strokeLinejoin="round" /></svg>
      <h2>{title}</h2>
      <p className="callout supporting">{message}</p>
    </div>
  );
}

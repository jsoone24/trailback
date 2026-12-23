import { useEffect, useState, type ReactNode } from "react";
import type { Core, LocalAI, MapSettings } from "../core/api";
import { currentTileSource, setTileSource, tileSources } from "../map/tiles";
import { PHOTO_DISPLAY_TITLES, setPhotoDisplay, storedPhotoDisplay, type PhotoDisplay } from "../map/photoDisplay";
import { Confirm, Dialog } from "./Dialog";
import { NoticesView } from "./NoticesView";
import notices from "../../../THIRD_PARTY_NOTICES.md?raw";

/**
 * JourneySettingsView (설정, Ctrl+,): the background map, the offline OpenStreetMap data and the
 * route cache kept on this PC. The background map stands where the Mac uses Apple Maps.
 */
export function Settings({ core, onClose, windowed }: { core: Core; onClose(): void; windowed?: boolean }) {
  const current = currentTileSource();
  const [tiles, setTiles] = useState(current.id);
  const [custom, setCustom] = useState(current.id === "custom" ? current.light : "");
  const [maps, setMaps] = useState<MapSettings | null>(null);
  const [failure, setFailure] = useState<string | null>(null);
  const [message, setMessage] = useState("");
  const [confirmsDeleteAll, setConfirmsDeleteAll] = useState(false);
  const [showsFiles, setShowsFiles] = useState(false);
  const [showsNotices, setShowsNotices] = useState(false);
  const hasMaps = core.supports("settings.maps");
  const hasLocalAI = core.supports("settings.localAI");
  const [localAI, setLocalAI] = useState<LocalAI | null>(null);
  useEffect(() => {
    if (!hasLocalAI) return;
    core.localAI().then(setLocalAI).catch((e) => setFailure((e as Error).message));
  }, [core, hasLocalAI]);
  // Settings shows the day map's choice and sets both maps'.
  const [photoDisplay, setShownPhotoDisplay] = useState<PhotoDisplay>(() => storedPhotoDisplay(false));

  useEffect(() => {
    if (!hasMaps) return;
    core.mapSettings().then(setMaps).catch((e) => setFailure((e as Error).message));
  }, [core, hasMaps]);

  const chooseTiles = (id: string, url = custom) => {
    setTiles(id);
    if (id === "custom" && !url.trim()) return;
    setTileSource(id, url.trim());
    window.dispatchEvent(new Event("trailback:tiles"));
  };
  const act = (call: Promise<MapSettings & { status?: string }>) => {
    setFailure(null);
    call.then((m) => { setMaps(m); setMessage(m.status ?? ""); }).catch((e) => setFailure((e as Error).message));
  };
  const host = (() => { try { return new URL(tiles === "custom" ? custom : current.light).host; } catch { return "지도 서버"; } })();

  return (
    <Shell windowed={windowed} onClose={onClose}>
      <div className="settings">
        <section className="settings-section">
          <h3 className="settings-header">지도</h3>
          <div className="settings-group">
            <label className="settings-row" title="지도에 일정의 사진 묶음을 어떻게 보일지 고릅니다. 지도 위 지도 표시 메뉴의 사진 표시와 같은 설정입니다.">
              <span>사진 표시</span>
              <select value={photoDisplay} onChange={(e) => { const d = e.target.value as PhotoDisplay; setShownPhotoDisplay(d); setPhotoDisplay(d); }}>
                {(Object.keys(PHOTO_DISPLAY_TITLES) as PhotoDisplay[]).map((d) => <option key={d} value={d}>{PHOTO_DISPLAY_TITLES[d]}</option>)}
              </select>
            </label>
            <label className="settings-row"><span>배경 지도</span>
              <select value={tiles} onChange={(e) => chooseTiles(e.target.value)}>
                {tileSources.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
                <option value="custom">직접 입력 (MapLibre 스타일 주소)</option>
              </select>
            </label>
            {tiles === "custom" && (
              <label className="settings-row"><span>스타일 주소</span>
                <input value={custom} placeholder="https://…/style.json" onChange={(e) => setCustom(e.target.value)}
                  onBlur={() => chooseTiles("custom", custom)} onKeyDown={(e) => { if (e.key === "Enter") chooseTiles("custom", custom); }} />
              </label>
            )}
          </div>
          <p className="settings-footer">경로는 이 PC에 있는 OpenStreetMap 지도 자료로 계산하며, 이동 좌표를 지도 서버에 보내지 않습니다. 배경 지도는 {host}에서 받으므로 보고 있는 지역이 그곳에 전해질 수 있습니다.</p>
        </section>

        {hasLocalAI && (
          <section className="settings-section">
            <h3 className="settings-header">이 PC의 AI (고급)</h3>
            <div className="settings-group">
              <label className="settings-row"><span>사진 장면 읽기</span>
                <input type="checkbox" className="switch" checked={!!localAI?.sceneReading} disabled={!localAI}
                  onChange={(e) => core.setLocalAI(e.target.checked).then(setLocalAI).catch((err) => setFailure((err as Error).message))} />
              </label>
              {localAI?.sceneReading && (
                <>
                  <ModelRow core={core} fallback={localAI.model ?? "gemma4:12b"} onFailure={setFailure} />
                  {localAI.problem && !core.supports("settings.models") && (
                    <div className="settings-row caption">⚠ {localAI.problem === "unavailable"
                      ? "Ollama가 실행 중이 아니어서 설치된 모델을 확인하지 못했습니다. 그동안 사진 장면은 읽지 않습니다."
                      : `${localAI.model ?? "gemma4:12b"} 모델이 이 PC에 없어 사진 장면을 읽지 않습니다. Ollama에 설치하세요.`}</div>
                  )}
                </>
              )}
            </div>
            <p className="settings-footer">이 PC의 Ollama 이미지 모델이 사진마다 기차 안·공항·거리 같은 장면을 한 번 읽어 보관함에 남기고, 명소로 짐작한 곳이 사진에 보이는지, 위치가 튄 사진이 같은 곳에서 찍은 것인지도 확인합니다. 물을 때는 앱이 계산한 시각·해 높이·위치와 장소 이름·앞뒤 이동 속도·앞뒤 사진 가운데 그 질문에 맞는 것을 함께 보내고, 모델은 앱이 낸 선택지 가운데서만 고릅니다. 읽어 둔 결과는 꺼도 보관함에 남아 계속 쓰입니다. 사진과 글자는 이 PC를 떠나지 않으며, 켜려면 Ollama와 gemma4:12b 같은 모델이 있어야 합니다.</p>
          </section>
        )}

        {hasMaps && (
          <section className="settings-section">
            <h3 className="settings-header">오프라인 지도 (OpenStreetMap)</h3>
            {!maps ? <div className="settings-group"><div className="spinner" aria-hidden="true" /></div> : (
              <div className="settings-group">
                <div className="settings-row"><span>오프라인 지도</span><span className="supporting">{maps.offlineSummary}</span></div>
                {maps.stores && maps.stores.length > 1 && (
                  <label className="settings-row"><span>위치</span>
                    <select value={maps.storePath} onChange={(e) => act(core.setMapSettings({ storePath: e.target.value }))}>
                      <option value="">자동</option>
                      {maps.stores.map((s) => <option key={s.path} value={s.path}>{s.label}</option>)}
                    </select>
                  </label>
                )}
                <div className="settings-row"><span>장소·노선 자료</span><span className="supporting">{maps.placeSummary}</span></div>
                <label className="settings-row"><span>오프라인 지도에 없으면 인터넷에서 받기</span>
                  <input type="checkbox" className="switch" checked={maps.fetchesFromInternet}
                    onChange={(e) => act(core.setMapSettings({ fetchesFromInternet: e.target.checked }))} />
                </label>
                {maps.emptyText && <div className="settings-row supporting">{maps.emptyText}</div>}
                {maps.automaticLine && (
                  <div className="settings-row"><span>자동으로 받은 지역</span>
                    <span className="settings-value"><span className="supporting tabular">{maps.automaticLine}</span>
                      <button className="destructive-text" onClick={() => setConfirmsDeleteAll(true)}>모두 지우기…</button></span>
                  </div>
                )}
                {maps.importedLine && (
                  <div className="settings-row" title="직접 가져온 파일은 여기서 지우지 않습니다."><span>직접 가져온 파일</span><span className="supporting tabular">{maps.importedLine}</span></div>
                )}
                {maps.areas.length > 0 && (
                  <div className="settings-row settings-files">
                    <button className="disclosure" aria-expanded={showsFiles} onClick={() => setShowsFiles(!showsFiles)}>
                      <span className={`chevron ${showsFiles ? "open" : ""}`} aria-hidden="true">›</span>파일 보기
                    </button>
                    {showsFiles && maps.areas.map((a) => <div key={a.id} className="caption"><span>{a.title}</span> <span className="supporting">{a.detail}</span></div>)}
                  </div>
                )}
                {message && <div className="settings-row caption">{message}</div>}
                {failure && <div className="settings-row caption error-text">{failure}</div>}
              </div>
            )}
            {maps && <p className="settings-footer">{maps.note}</p>}
          </section>
        )}

        {hasMaps && maps && (
          <section className="settings-section">
            <h3 className="settings-header">임시 파일</h3>
            <div className="settings-group">
              <div className="settings-row"><span>경로 계산 임시 파일</span>
                <span className="settings-value"><span className="supporting">{maps.cacheText}</span>
                  <button disabled={maps.cacheBytes === 0} onClick={() => act(core.clearRouteCache())}>지우기</button></span>
              </div>
            </div>
            <p className="settings-footer">경로 계산 임시 파일은 큰 지역의 지도를 빨리 다시 열려고 이 PC에 둔 것입니다. 지우면 필요할 때 다시 만듭니다. 사진 묶음과 하루의 지역 이름은 다시 계산할 때 이 PC의 장소·노선 자료나 인터넷에서 받은 장소 묶음(OpenStreetMap)에서 붙입니다.</p>
          </section>
        )}
        <section className="settings-section">
          <h3 className="settings-header">오픈소스 라이선스</h3>
          <div className="settings-group">
            <div className="settings-row"><span>사용한 외부 구성요소와 지도 출처</span>
              <span className="settings-value"><button onClick={() => setShowsNotices(true)}>보기</button></span></div>
          </div>
        </section>
      </div>
      {showsNotices && (
        <Dialog title="오픈소스 라이선스" width={720} onCancel={() => setShowsNotices(false)}>
          <NoticesView source={notices} />
          <div className="dialog-buttons"><button className="prominent" onClick={() => setShowsNotices(false)}>닫기</button></div>
        </Dialog>
      )}
      {!windowed && <div className="dialog-buttons"><button className="prominent" onClick={onClose}>닫기</button></div>}
      {confirmsDeleteAll && maps && (
        <Confirm title="자동으로 받은 지역을 모두 지울까요?"
          message={`${maps.automaticLine}. 확인·저장한 경로가 쓰는 지역과 직접 가져온 파일은 남깁니다. 다음에 경로를 찾을 때 필요한 지역을 다시 받습니다.`}
          action="모두 지우기" destructive onCancel={() => setConfirmsDeleteAll(false)}
          onConfirm={() => { setConfirmsDeleteAll(false); act(core.deleteAutomaticAreas()); }} />
      )}
    </Shell>
  );
}

/** 사진 읽기 모델: the model Ollama reads photos with, and 결과 미확인 사진 다시 읽기. */
function ModelRow({ core, fallback, onFailure }: { core: Core; fallback: string; onFailure(m: string): void }) {
  const [info, setInfo] = useState<Awaited<ReturnType<Core["models"]>> | null>(null);
  const [message, setMessage] = useState("");
  const load = () => core.models().then(setInfo).catch(() => setInfo(null));
  useEffect(() => { if (core.supports("settings.models")) void load(); }, [core]);
  if (!info) return <div className="settings-row"><span>사진 읽기 모델</span><span className="supporting">{fallback} (기본)</span></div>;
  const chosen = info.chosen ?? "";
  const names = Array.from(new Set([info.defaultModel, ...(info.installed ?? []), ...(chosen ? [chosen] : [])]));
  return (
    <>
      <div className="settings-row"><span>사진 읽기 모델</span>
        <select value={chosen} onChange={(e) => core.setModel(e.target.value).then(load).catch((err) => onFailure((err as Error).message))}>
          <option value="">{info.defaultModel} (기본)</option>
          {names.filter((n) => n !== info.defaultModel).map((n) => <option key={n} value={n}>{n}</option>)}
        </select>
      </div>
      {info.notice && <div className="settings-row caption">{info.notice}</div>}
      {info.unanswered > 0 && core.supports("settings.rereadScenes") && (
        <div className="settings-row"><span>결과 미확인 {info.unanswered}장</span>
          <span className="settings-value">
            {message && <span className="supporting">{message}</span>}
            <button onClick={() => core.rereadScenes().then((r) => { setMessage(`${r.cleared}장은 다음 경로 계산 때 다시 읽습니다`); void load(); }).catch((err) => onFailure((err as Error).message))}>다시 읽기</button>
          </span>
        </div>
      )}
    </>
  );
}

/** The sheet over the main window, or the whole page of the settings window (no title, no 닫기: the window has its own). */
function Shell({ windowed, onClose, children }: { windowed?: boolean; onClose(): void; children: ReactNode }) {
  if (!windowed) return <Dialog title="설정" onCancel={onClose} width={560}>{children}</Dialog>;
  return <div className="settings-window">{children}</div>;
}

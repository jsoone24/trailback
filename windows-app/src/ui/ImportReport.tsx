import { useEffect, useState } from "react";
import type { Core, ImportReport as Report, LibraryPhoto } from "../core/api";
import { platform } from "../platform";
import { Dialog } from "./Dialog";

/** ArchiveText.importSummary. */
export function importSummary(r: Report) {
  return `추가 ${r.imported} · 유지 ${r.unchanged} · 보류 ${r.deferred} · 변경 ${r.changed} · 실패 ${r.failed} · 미지원 ${r.unsupported}`;
}

/** ImportReportView: what one 사진 가져오기 did. */
export function ImportReport({ core, report, onClose, onShowPhoto, onBrowseAdded, onMakeTrip }: {
  core: Core;
  report: Report;
  onClose(): void;
  onShowPhoto(photo: LibraryPhoto): void;
  onBrowseAdded(): void;
  onMakeTrip?(): void;
}) {
  const [showsIssues, setShowsIssues] = useState(false);
  const [examples, setExamples] = useState<LibraryPhoto[]>([]);
  useEffect(() => {
    if (report.examples.length === 0) return;
    core.photoDays({ photoIDs: report.examples }).then((r) => {
      const byID = new Map(r.days.flatMap((d) => d.photos).map((p) => [p.photoID, p]));
      setExamples(report.examples.map((id) => byID.get(id)).filter((p): p is LibraryPhoto => !!p));
    }).catch(() => setExamples([]));
  }, [core, report]);
  // HEIC the PC cannot decode: Windows needs Microsoft's HEVC extension (no decoder ships with the app).
  const heicIssue = report.issues.some((text) => /\.(heic|heif|hif)\b/i.test(text) && !/클라우드|열 수 없는 이름|보류|바뀌었/.test(text));
  const isWindows = /Windows/i.test(navigator.userAgent);
  const isLinux = /Linux/i.test(navigator.userAgent) && !/Android/i.test(navigator.userAgent);
  return (
    <Dialog title="사진 가져오기 결과" onCancel={onClose} width={580}>
      <div className="report">
        <p className="selectable">{importSummary(report)}</p>
        {examples.length > 0 && (
          <>
            <h3 className="headline">{examples.length === report.imported ? "이번에 추가한 사진" : `이번에 추가한 사진 중 ${examples.length}장`}</h3>
            <div className="report-examples">
              {examples.map((photo) => (
                <button key={photo.photoID} className="report-example" title={`모든 사진에서 ${photo.filename} 보기`} onClick={() => onShowPhoto(photo)}>
                  <span className="report-thumb">
                    {photo.thumbPath ? <img src={platform.fileUrl(photo.thumbPath)} alt="" /> : <span className="photo-missing" />}
                  </span>
                  <span className="caption report-name">{photo.filename}</span>
                </button>
              ))}
            </div>
          </>
        )}
        {report.imported > 0 && (
          <>
            <p className="callout">촬영 시각 {report.withCaptureTime}장 · GPS {report.withCoordinates}장 · 미리보기 {report.withPreview}장</p>
            <div><button onClick={onBrowseAdded}>추가한 사진 {report.imported}장 모아 보기</button></div>
            <p>원본은 폴더에 그대로 있습니다.</p>
          </>
        )}
        {report.deferred > 0 && <p>내보내는 중이거나 아직 안정되지 않은 파일은 보류했습니다. 내보내기가 끝나면 ‘새 사진 가져오기’를 누르세요.</p>}
        {report.changed > 0 && <p>원본이 바뀐 파일은 검토 전까지 이전 정보를 유지합니다.</p>}
        {report.unsupported > 0 && <p>영상 등 지원하지 않는 파일은 건너뛰었습니다.</p>}
        {heicIssue && isWindows && (
          <div className="callout">
            <p>HEIC 사진을 읽지 못했습니다. Windows에 ‘HEVC 비디오 확장’이 없으면 HEIC를 열 수 없습니다. Microsoft Store에서 설치한 뒤 ‘새 사진 가져오기’를 다시 누르세요.</p>
            <button onClick={() => void platform.openUrl("ms-windows-store://pdp/?productid=9NMZLZ57R3T7").catch(() => platform.openUrl("https://apps.microsoft.com/detail/9nmzlz57r3t7"))}>Microsoft Store에서 열기</button>
          </div>
        )}
        {heicIssue && isLinux && (
          <div className="callout">
            <p>HEIC 사진을 읽지 못했습니다. 이 앱은 HEIC의 HEVC 디코더(libde265)를 싣지 않습니다. 배포판에서 설치한 뒤 ‘새 사진 가져오기’를 다시 누르세요.</p>
            <p className="selectable">Ubuntu·Debian: sudo apt install libde265-0 · Fedora: RPM Fusion을 켠 뒤 sudo dnf install libheif-freeworld · 그 밖의 배포판: libde265 패키지</p>
          </div>
        )}
        {report.issues.length > 0 && (
          <div>
            <button className="disclosure" aria-expanded={showsIssues} onClick={() => setShowsIssues(!showsIssues)}>
              <span className={`chevron ${showsIssues ? "open" : ""}`} aria-hidden="true">›</span>파일별 결과 · 최대 100건
            </button>
            {showsIssues && <pre className="report-issues selectable">{report.issues.join("\n\n")}</pre>}
          </div>
        )}
      </div>
      <div className="dialog-buttons">
        {report.unassignedPhotoID && onMakeTrip && <button className="dialog-status-button" onClick={onMakeTrip}>이 사진으로 여행 만들기…</button>}
        <button className="prominent" onClick={onClose} autoFocus>닫기</button>
      </div>
    </Dialog>
  );
}

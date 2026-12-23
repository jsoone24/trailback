import { platform } from "../platform";
import type { DayPhoto } from "../core/api";

/** The quiet blocks at the end of a day (RecallUnplacedPhotosBlock): photos too roughly placed to draw, and,
 *  after the trip's last day, the photos without a time. */
export function UnplacedPhotos({ rough, away = [], hidden = [], untimed, selectedPhotoID, onSelect, onOpen, onUseRecorded, onPlace, onPlaceAt, onSetTimeAt, onHide, onRemove }: {
  rough: DayPhoto[];
  /** 지도 동선에서 뺀 사진: taken somewhere the traveller could not have gone and come back from. */
  away?: DayPhoto[];
  /** Off-route photos the owner hid from the itinerary and the map. */
  hidden?: DayPhoto[];
  untimed: DayPhoto[];
  selectedPhotoID: string | null;
  onSelect(id: string): void;
  onOpen(photo: DayPhoto): void;
  /** 기록된 위치 쓰기: the device's rough position is accepted for the map line. */
  onUseRecorded?(photo: DayPhoto): void;
  /** 지도에서 위치 옮기기. */
  onPlace?(photo: DayPhoto): void;
  /** 그 자리에서 옮기기: the photo is put at the place the other photos say the traveller was, then dragged to fit. */
  onPlaceAt?(photo: DayPhoto, latitude: number, longitude: number): void;
  /** 이 시각으로 맞추기: the photo's time is estimated as the time the traveller was near its place. */
  onSetTimeAt?(photo: DayPhoto, time: string, zone: string): void;
  /** 일정·지도에서 숨김 / 숨긴 사진 다시 보이기. */
  onHide?(photos: DayPhoto[], hidden: boolean): void;
  /** 여행에서 빼기. */
  onRemove?(photos: DayPhoto[]): void;
}) {
  if (rough.length === 0 && untimed.length === 0 && away.length === 0 && hidden.length === 0) return null;
  const grid = (photos: DayPhoto[]) => (
    <div className="photo-grid">
      {photos.map((photo) => (
        <button key={photo.photoID} data-photo={photo.photoID} type="button"
          className={`photo-tile ${photo.photoID === selectedPhotoID ? "selected" : ""}`}
          onClick={() => onSelect(photo.photoID)} onDoubleClick={() => onOpen(photo)}
          title={[photo.filename, photo.localTime].filter(Boolean).join(" · ")}>
          {photo.thumbPath
            ? <img src={platform.fileUrl(photo.thumbPath)} alt="" loading="lazy" draggable={false} />
            : <span className="photo-missing" aria-hidden="true" />}
          {photo.localTime && <span className="photo-time">{photo.localTime}</span>}
        </button>
      ))}
    </div>
  );
  // The two lines under a photo the route leaves out (RecallPhotoPlacementRow).
  const lines = (photo: DayPhoto) => {
    const hint = photo.offRoute;
    return (
      <div className="quiet-lines supporting">
        {hint?.place && (
          <div><span>{`이 시각에는 ${hint.place.areaName ? `${hint.place.areaName} 주변` : "앞뒤 사진을 찍은 곳"}에 있었습니다.`}</span>{" "}
            {onPlaceAt && <button type="button" className="link-button" title="하루 지도에서 이 사진을 그 자리에 놓고 끌어 맞춥니다"
              onClick={() => onPlaceAt(photo, hint.place!.latitude, hint.place!.longitude)}>그 자리에서 옮기기</button>}</div>
        )}
        {hint?.visit && (
          <div><span>{`사진에 기록된 곳 근처에는 ${hint.visit.when} 무렵에 있었습니다.`}</span>{" "}
            {onSetTimeAt && <button type="button" className="link-button" title="이 사진의 시각을 그 무렵으로 짐작해 둡니다. 원본 사진은 그대로이고 Ctrl+Z로 되돌립니다."
              onClick={() => onSetTimeAt(photo, hint.visit!.time, hint.visit!.timeZoneID)}>이 시각으로 맞추기</button>}</div>
        )}
        {!hint?.place && !hint?.visit && <div>이 사진의 위치나 시각을 추정할 다른 사진이 없습니다.</div>}
      </div>
    );
  };
  return (
    <>
      {rough.length > 0 && (
        <section className="quiet-block" aria-label="동선에 넣지 못한 사진">
          <div className="quiet-title">동선에 넣지 못한 사진 {rough.length}장</div>
          <p className="supporting">기기가 기록한 위치 오차가 1km를 넘고 앞뒤 사진으로도 자리를 추정하지 못해 지도 동선에서만 뺐습니다. 일정과 원본에는 그대로 있습니다.</p>
          {grid(rough)}
          {(onUseRecorded || onPlace) && rough.some((p) => p.photoID === selectedPhotoID) && (() => {
            const chosen = rough.find((p) => p.photoID === selectedPhotoID)!;
            return (
              <div className="quiet-actions">
                {lines(chosen)}
                {onUseRecorded && <button type="button" onClick={() => onUseRecorded(chosen)} title="기기가 어림한 위치가 맞다면 그대로 지도 동선에 넣습니다. ‘앱 추정으로 되돌리기’로 다시 뺄 수 있습니다.">기록된 위치 쓰기</button>}
                {onPlace && <button type="button" onClick={() => onPlace(chosen)} title="지도에서 이 사진을 찍은 곳을 직접 고릅니다. 원본 사진은 그대로입니다.">지도에서 위치 옮기기</button>}
              </div>
            );
          })()}
        </section>
      )}
      {away.length > 0 && (
        <section className="quiet-block" aria-label="지도 동선에서 뺀 사진">
          <div className="quiet-title">지도 동선에서 뺀 사진 {away.length}장</div>
          <p className="supporting">앞뒤 사진과 너무 멀어 이 시각에 다녀올 수 없는 곳에서 찍혔습니다. 다른 사람이 보낸 사진일 수 있습니다. 사진마다 정해 주세요.</p>
          {away.map((photo) => (
            <div key={photo.photoID} className="quiet-row">
              <div className="photo-grid">
                <button type="button" data-photo={photo.photoID} className={`photo-tile ${photo.photoID === selectedPhotoID ? "selected" : ""}`}
                  onClick={() => onSelect(photo.photoID)} onDoubleClick={() => onOpen(photo)} title={[photo.filename, photo.localTime].filter(Boolean).join(" · ")}>
                  {photo.thumbPath ? <img src={platform.fileUrl(photo.thumbPath)} alt="" loading="lazy" draggable={false} /> : <span className="photo-missing" aria-hidden="true" />}
                  {photo.localTime && <span className="photo-time">{photo.localTime}</span>}
                </button>
              </div>
              {lines(photo)}
              <div className="quiet-actions">
                {onUseRecorded && <button type="button" onClick={() => onUseRecorded(photo)} title="이 여행에서 찍은 사진이 맞습니다. 기록된 위치 그대로 일정과 지도 동선에 넣습니다.">일정에 넣고 지도에 표시</button>}
                {onHide && <button type="button" onClick={() => onHide([photo], true)} title="일정과 지도에서 보이지 않게 합니다. 여행과 원본에는 그대로 있고, 이날 일정 끝의 ‘숨긴 사진 다시 보이기’나 실행 취소로 되돌립니다.">일정·지도에서 숨김</button>}
                {onRemove && <button type="button" onClick={() => onRemove([photo])} title="이 여행 사진이 아닙니다. 여행에서 빼고 보관함에는 남깁니다. 실행 취소로 되돌립니다.">여행에서 빼기</button>}
              </div>
            </div>
          ))}
        </section>
      )}
      {hidden.length > 0 && onHide && (
        <button type="button" className="link-button" title="일정과 지도에서만 숨긴 사진 · 여행과 원본에는 그대로" onClick={() => onHide(hidden, false)}>숨긴 사진 {hidden.length}장 다시 보이기</button>
      )}
      {untimed.length > 0 && (
        <section className="quiet-block" aria-label="시각 미확인">
          <div className="quiet-title">시각 미확인</div>
          {grid(untimed)}
        </section>
      )}
    </>
  );
}

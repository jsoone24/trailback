/**
 * What could not be done, in the Mac's words, for the status line's "<what> · <reason>" (ArchiveStore.reportOnStatusLine's
 * first argument at each call). A call without a line here reports the reason alone.
 */
export const failureWords: Record<string, string | ((params: any) => string)> = {
  "hop.setMode": "이동 수단을 저장하지 못했습니다",
  "hop.revert": "이동 수단을 저장하지 못했습니다",
  "day.setUnusedMode": "이날 이동 수단을 저장하지 못했습니다",
  "day.modes": "이날 이동 수단을 읽어 오지 못했습니다",
  "photo.moveToDay": "사진을 다른 날로 옮기지 못했습니다",
  "photo.returnToCaptureDay": "사진을 다른 날로 옮기지 못했습니다",
  "photo.setPlaces": "위치를 저장하지 못했습니다",
  "placeStop.save": "위치를 저장하지 못했습니다",
  "route.save": "구간을 저장하지 못했습니다",
  "route.leg": "구간을 저장하지 못했습니다",
  "landmark.answer": "명소 답을 저장하지 못했습니다",
  "signs.accept": "간판 글자로 찾은 장소를 저장하지 못했습니다",
  "photo.choosePlacement": "사진 위치 선택을 저장하지 못했습니다",
  "photo.decideEstimate": "받은 사진 추정을 저장하지 못했습니다",
  "photo.hide": (p) => (p?.hidden === false ? "숨긴 사진을 다시 보이지 못했습니다" : "사진을 숨기지 못했습니다"),
  "move.join": "이동을 합치거나 나누지 못했습니다",
  "day.itinerary": "하루 기록을 열지 못했습니다",
  "trip.map": "필요한 지도를 알아보지 못했습니다",
  "trip.open": "여행 구간을 읽지 못했습니다",
};

export const failureWord = (method: string, params?: unknown): string | undefined => {
  const w = failureWords[method];
  return typeof w === "function" ? w(params) : w;
};

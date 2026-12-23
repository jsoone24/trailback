/** RecallMapPhotoDisplay: how a trip map shows its photos. One key per map, chosen in 지도 표시 ▸ 사진 표시 and in 설정 ▸ 지도. */
export type PhotoDisplay = "hidden" | "groups" | "groupsAndDots" | "thumbnails";

export const PHOTO_DISPLAY_TITLES: Record<PhotoDisplay, string> = {
  hidden: "사진 숨김",
  groups: "묶음 아이콘",
  groupsAndDots: "묶음 아이콘과 사진 점",
  thumbnails: "사진 썸네일",
};
const ALL: PhotoDisplay[] = ["hidden", "groups", "groupsAndDots", "thumbnails"];
export const STANDARD_PHOTO_DISPLAY: PhotoDisplay = "groupsAndDots";

/** The choices a map offers: the whole-trip map draws no photo dots, so it leaves that one out. */
export function offeredPhotoDisplays(overview: boolean): PhotoDisplay[] {
  return overview ? ALL.filter((d) => d !== "groupsAndDots") : ALL;
}
/** The choice as a map shows it: on the whole-trip map the dots choice is the icons alone. */
export function shownPhotoDisplay(display: PhotoDisplay, overview: boolean): PhotoDisplay {
  return overview && display === "groupsAndDots" ? "groups" : display;
}

const key = (overview: boolean) => `recall.${overview ? "overview" : "day"}.photos`;
/** A stored choice, read from the values earlier versions saved ("dots" was the camera icon alone). */
export function storedPhotoDisplay(overview: boolean): PhotoDisplay {
  const raw = localStorage.getItem(key(overview));
  if (raw === "dots" || raw === null) return STANDARD_PHOTO_DISPLAY;
  return (ALL as string[]).includes(raw) ? (raw as PhotoDisplay) : STANDARD_PHOTO_DISPLAY;
}
const EVENT = "trailback:photoDisplay";
/** Sets one map's choice, or both maps' (설정 does that), and tells the maps on screen. */
export function setPhotoDisplay(display: PhotoDisplay, overview?: boolean) {
  for (const o of overview === undefined ? [false, true] : [overview]) localStorage.setItem(key(o), display);
  window.dispatchEvent(new CustomEvent(EVENT));
}
export function onPhotoDisplayChange(run: () => void) {
  window.addEventListener(EVENT, run);
  return () => window.removeEventListener(EVENT, run);
}

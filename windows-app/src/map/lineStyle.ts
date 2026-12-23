import type { ExpressionSpecification } from "maplibre-gl";
import type { DayColors, DaySummary } from "../core/api";

// The Mac app's line rules (Sources/Journey/Support/RecallMapStyle.swift), in MapLibre terms. MapLibre
// counts dashes in line widths, so the Mac's point lengths are divided by the width.
export const LINE = {
  // RecallMapStyle.confirmed(selected:): the shown day's routes 2.2, the other days' 1.6 (the legend shows 1.6).
  confirmedWidth: 1.6,
  selectedWidth: 2.2,
  inferredWidth: 2.0,
  inferredDash: [3, 3.5],
  unknownWidth: 1.6,
  unknownDash: [1, 7],
};

export const dash = (points: number[], width: number) => points.map((p) => p / width);

/** RecallMapStyle.unknownLine: a faint gray whatever the day. */
export const unknownLineColor = (dark: boolean) => (dark ? "rgba(235,235,245,0.62)" : "rgba(61,61,66,0.75)");

export type Ground = keyof DayColors;

/** The colour of each line by its `day`, gray (several days) when it has none. */
export function dayColorExpression(days: DaySummary[], severalDays: DayColors | undefined, ground: Ground,
  fallbackColor?: string): ExpressionSpecification | string {
  const fallback = fallbackColor ?? severalDays?.[ground] ?? (ground === "dark" ? "#b3b3b3" : "#666666");
  const pairs = days.filter((d) => d.color).flatMap((d) => [d.number, d.color![ground]]);
  if (pairs.length === 0) return fallback;
  return ["case", ["has", "day"], ["match", ["get", "day"], ...pairs, fallback], fallback] as unknown as ExpressionSpecification;
}

export function dayColor(day: DaySummary | undefined, ground: Ground): string {
  return day?.color?.[ground] ?? (ground === "dark" ? "#5ec8c0" : "#0f8a83");
}

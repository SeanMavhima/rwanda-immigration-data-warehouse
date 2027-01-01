import { SERIES, type Series } from "@/components/charts";

export type MetricResponse = { metric: string; label: string; unit: string; rows: { period: string; dimension: string | null; value: number | null }[] };

/** Pivot semantic-layer rows into chart series, in a FIXED entity order (colour follows the entity). */
export function toSeries(m: MetricResponse | null, order?: string[], label?: (d: string) => string): Series[] {
  if (!m) return [];
  const by = new Map<string, Series>();
  for (const r of m.rows) {
    const key = r.dimension ?? m.label;
    if (!by.has(key)) by.set(key, { name: label ? label(key) : key, points: [] });
    by.get(key)!.points.push({ x: r.period, y: r.value });
  }
  const keys = order ? order.filter((k) => by.has(k)).concat([...by.keys()].filter((k) => !order.includes(k))) : [...by.keys()].sort();
  // colour is bound to the entity's slot in `order`, so filtering never repaints survivors
  return keys.map((k, i) => ({ ...by.get(k)!, color: SERIES[(order ? (order.indexOf(k) >= 0 ? order.indexOf(k) : i) : i) % SERIES.length] }));
}

export const SERVICE_ORDER = ["VISA", "PASSPORT", "RES_PERMIT", "WORK_PERMIT", "CITIZENSHIP"];
export const SERVICE_LABEL: Record<string, string> = {
  VISA: "Visa", PASSPORT: "e-Passport", RES_PERMIT: "Residence permit", WORK_PERMIT: "Work permit", CITIZENSHIP: "Citizenship",
};
export const GROUP_ORDER = ["Rwandan", "EAC partner", "Other Africa", "Rest of world", "Special", "Unknown"];

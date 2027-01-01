"use client";
import { useState } from "react";

// APPROXIMATE public locations of the entry points in common/network.py (generated from it)
// (decimal degrees, rounded). The view is SCHEMATIC: a lat/lon frame with neighbour labels,
// with no national boundary drawn. It is not an official map, and post codes are fictional.
export const POST_COORDS: Record<string, [number, number]> = {
  KGL: [-1.97, 30.14], BIA: [-2.22, 30.17], KME: [-2.46, 28.91], NKR: [-1.86, 29.24], RGD: [-2.08, 29.33],
  GTN: [-1.43, 30.01], KGT: [-1.06, 30.45], CYK: [-1.34, 29.74], BHT: [-1.39, 29.93], BZB: [-1.06, 30.25],
  RWP: [-1.12, 30.30], RBG: [-1.68, 29.26], RBP: [-1.70, 29.24], PLD: [-1.69, 29.25], KBH: [-1.60, 29.30],
  RZ1: [-2.48, 28.90], RZ2: [-2.50, 28.93], BGR: [-2.62, 29.01], NMB: [-2.63, 30.10], AKH: [-2.83, 29.62],
  AKB: [-2.79, 29.79], BWY: [-2.68, 29.21], NSH: [-2.83, 29.37], RHW: [-2.71, 29.05], RSM: [-2.38, 30.78],
};
const LAT = [-2.9, -0.95], LON = [28.75, 31.0];
const W = 520, H = 400, PAD = 28;

type PostTotal = { post_code: string; post_name: string; post_type: string; total: number; entries: number; exits: number };

type Box = { x0: number; y0: number; x1: number; y1: number };
type Circle = { code: string; cx: number; cy: number; r: number };
export type LabelSpot = { code: string; x: number; y: number; anchor: "start" | "middle" | "end"; leader: boolean; box: Box };

const FONT = 11, CHAR_W = 7, LABEL_H = 15;   // LABEL_H: rendered 11px text box (ascent + descent) plus padding
const boxesOverlap = (a: Box, b: Box) => a.x0 < b.x1 && b.x0 < a.x1 && a.y0 < b.y1 && b.y0 < a.y1;
const boxHitsCircle = (b: Box, c: Circle) => {
  const nx = Math.max(b.x0, Math.min(c.cx, b.x1)), ny = Math.max(b.y0, Math.min(c.cy, b.y1));
  return (nx - c.cx) ** 2 + (ny - c.cy) ** 2 < c.r * c.r;
};

/** Greedy label placement: posts in the given order (largest first) take the nearest free spot
 *  around their circle (8 directions, then further out with a leader line). A spot is free if it
 *  overlaps no placed label, no other circle and stays inside the frame. Pure, so it is testable. */
export function placeLabels(circles: Circle[], frame: Box, obstacles: Box[] = []): LabelSpot[] {
  const placed: LabelSpot[] = [];
  const dirs = [0, 180, -45, 45, -135, 135, -90, 90];          // right, left, diagonals, above, below
  for (const c of circles) {
    const w = c.code.length * CHAR_W;
    let spot: LabelSpot | null = null;
    for (const gap of [4, 14, 26, 40, 56]) {
      for (const deg of dirs) {
        const a = (deg * Math.PI) / 180, d = c.r + gap;
        const px = c.cx + Math.cos(a) * d, py = c.cy + Math.sin(a) * d;
        const anchor = Math.abs(Math.cos(a)) < 0.3 ? "middle" : Math.cos(a) > 0 ? "start" : "end";
        const x0 = anchor === "start" ? px : anchor === "end" ? px - w : px - w / 2;
        const yc = py + (Math.abs(Math.sin(a)) < 0.3 ? 0 : Math.sign(Math.sin(a)) * LABEL_H / 2);
        const box = { x0: x0 - 1, y0: yc - LABEL_H / 2, x1: x0 + w + 1, y1: yc + LABEL_H / 2 };
        if (box.x0 < frame.x0 || box.x1 > frame.x1 || box.y0 < frame.y0 || box.y1 > frame.y1) continue;
        if (placed.some((p) => boxesOverlap(p.box, box)) || obstacles.some((o) => boxesOverlap(o, box))) continue;
        if (circles.some((o) => o.code !== c.code && boxHitsCircle(box, o))) continue;
        spot = { code: c.code, x: px, y: yc + FONT * 0.35, anchor, leader: gap > 4, box };
        break;
      }
      if (spot) break;
    }
    // Last resort (never reached with the current posts): default spot, possibly overlapping.
    placed.push(spot ?? { code: c.code, x: c.cx + c.r + 4, y: c.cy + 4, anchor: "start", leader: false,
      box: { x0: c.cx + c.r + 3, y0: c.cy - 6, x1: c.cx + c.r + 5 + w, y1: c.cy + 6 } });
  }
  return placed;
}

export function BorderMap({ posts, selected, onSelect, format }: {
  posts: PostTotal[]; selected?: string; onSelect?: (code: string) => void; format: (v: number) => string;
}) {
  const [hover, setHover] = useState<string | null>(null);
  const x = (lon: number) => PAD + ((lon - LON[0]) / (LON[1] - LON[0])) * (W - 2 * PAD);
  const y = (lat: number) => PAD + ((LAT[1] - lat) / (LAT[1] - LAT[0])) * (H - 2 * PAD);
  const max = Math.max(1, ...posts.map((p) => p.total));
  const r = (v: number) => 5 + 22 * Math.sqrt(v / max);
  const placed = posts.filter((p) => POST_COORDS[p.post_code]).sort((a, b) => b.total - a.total);   // big first, small on top
  const unplaced = posts.filter((p) => !POST_COORDS[p.post_code]);
  const h = placed.find((p) => p.post_code === hover);
  const circles = placed.map((p) => {
    const [lat, lon] = POST_COORDS[p.post_code];
    return { code: p.post_code, cx: x(lon), cy: y(lat), r: r(p.total) };
  });
  const LAT_TICKS = [-1, -1.5, -2, -2.5], LON_TICKS = [29, 29.5, 30, 30.5];
  const tickBoxes: Box[] = LAT_TICKS.map((lat) => ({ x0: W - PAD - 34, y0: y(lat) - 13, x1: W - PAD - 2, y1: y(lat) }));
  const labels = new Map(placeLabels(circles, { x0: PAD + 2, y0: PAD + 2, x1: W - PAD - 2, y1: H - PAD - 16 }, tickBoxes)
    .map((l) => [l.code, l]));

  return (
    <div className="relative">
      <svg viewBox={`0 0 ${W} ${H}`} className="w-full" role="img"
        aria-label="Schematic map of border posts sized by movements. Use the bar chart's table view for exact values.">
        <rect x={PAD} y={PAD} width={W - 2 * PAD} height={H - 2 * PAD} fill="var(--surface-2, #f7f8fa)" stroke="#d9dde3" rx={6} />
        {LAT_TICKS.map((lat) => (
          <line key={lat} x1={PAD} x2={W - PAD} y1={y(lat)} y2={y(lat)} stroke="#e6e9ee" />
        ))}
        {LON_TICKS.map((lon) => (
          <g key={lon}>
            <line y1={PAD} y2={H - PAD} x1={x(lon)} x2={x(lon)} stroke="#e6e9ee" />
            <text y={H - PAD - 4} x={x(lon) + 3} fontSize={10} fill="#8a93a0">{lon}°E</text>
          </g>
        ))}
        <text x={W / 2} y={PAD - 9} textAnchor="middle" fontSize={11} fill="#5b6472">Uganda ↑</text>
        <text x={W / 2} y={H - 8} textAnchor="middle" fontSize={11} fill="#5b6472">↓ Burundi</text>
        <text x={12} y={H / 2} textAnchor="middle" fontSize={11} fill="#5b6472" transform={`rotate(-90 12 ${H / 2})`}>← DR Congo</text>
        <text x={W - 12} y={H / 2} textAnchor="middle" fontSize={11} fill="#5b6472" transform={`rotate(90 ${W - 12} ${H / 2})`}>Tanzania →</text>
        {placed.map((p) => {
          const [lat, lon] = POST_COORDS[p.post_code];
          const isSel = selected === p.post_code;
          return (
            <g key={p.post_code} className="cursor-pointer" onClick={() => onSelect?.(p.post_code)}
              onMouseEnter={() => setHover(p.post_code)} onMouseLeave={() => setHover(null)}
              role="button" tabIndex={0} aria-label={`${p.post_name}: ${format(p.total)} movements`}
              onKeyDown={(e) => { if (e.key === "Enter" || e.key === " ") onSelect?.(p.post_code); }}>
              <circle cx={x(lon)} cy={y(lat)} r={r(p.total) + 8} fill="transparent" />
              <circle cx={x(lon)} cy={y(lat)} r={r(p.total)} fill="var(--series-1)"
                fillOpacity={hover && hover !== p.post_code ? 0.35 : 0.7} stroke={isSel ? "#1f2937" : "#fff"} strokeWidth={isSel ? 2.5 : 2} />
              {p.post_type === "AIR" && <text x={x(lon)} y={y(lat) + 4} textAnchor="middle" fontSize={11} fill="#fff" aria-hidden>✈</text>}
            </g>
          );
        })}
        {/* Latitude ticks on the right edge (the west edge is crowded with posts), above circles, with a halo. */}
        {LAT_TICKS.map((lat) => (
          <text key={`tick-${lat}`} x={W - PAD - 4} y={y(lat) - 3} textAnchor="end" fontSize={10} fill="#8a93a0"
            stroke="var(--surface-2, #f7f8fa)" strokeWidth={3} paintOrder="stroke" pointerEvents="none">{Math.abs(lat)}°S</text>
        ))}
        {/* Labels in their own layer, above every circle. Each is also a click target, so a post
            whose circle is covered by a neighbour's can still be selected. */}
        {placed.map((p) => {
          const l = labels.get(p.post_code);
          const c = circles.find((k) => k.code === p.post_code);
          if (!l || !c) return null;
          const tx = Math.max(l.box.x0, Math.min(c.cx, l.box.x1)), ty = Math.max(l.box.y0, Math.min(c.cy, l.box.y1));
          const d = Math.hypot(tx - c.cx, ty - c.cy) || 1;
          const isSel = selected === p.post_code;
          return (
            <g key={`label-${p.post_code}`} className="cursor-pointer" onClick={() => onSelect?.(p.post_code)}
              onMouseEnter={() => setHover(p.post_code)} onMouseLeave={() => setHover(null)} aria-hidden>
              {l.leader && (
                <line x1={c.cx + ((tx - c.cx) / d) * c.r} y1={c.cy + ((ty - c.cy) / d) * c.r} x2={tx} y2={ty}
                  stroke="#9aa3af" strokeWidth={1} />
              )}
              <rect x={l.box.x0} y={l.box.y0} width={l.box.x1 - l.box.x0} height={l.box.y1 - l.box.y0}
                fill="var(--surface-2, #f7f8fa)" fillOpacity={0.85} rx={2} />
              <text x={l.x} y={l.y} textAnchor={l.anchor} fontSize={FONT} fill="#374151"
                fontWeight={isSel ? 600 : 400}>{p.post_code}</text>
            </g>
          );
        })}
      </svg>
      {h && (
        <div className="pointer-events-none absolute right-2 top-2 rounded border border-gray-200 bg-white px-2 py-1 text-xs shadow-sm">
          <div className="font-medium text-gray-900">{h.post_name}</div>
          <div className="tabular text-gray-700">{format(h.total)} movements · {format(h.entries)} in · {format(h.exits)} out</div>
        </div>
      )}
      <p className="mt-1 text-[11px] text-gray-500">
        Schematic: approximate public locations, no boundaries drawn, not an official map. Circle area ∝ movements. Click a post to drill down.
        {unplaced.length > 0 && ` Not placed: ${unplaced.map((p) => p.post_code).join(", ")}.`}
      </p>
    </div>
  );
}

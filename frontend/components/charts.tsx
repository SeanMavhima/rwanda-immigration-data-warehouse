"use client";
// Dependency-free SVG charts following the dataviz method: fixed categorical slot order,
// 2px lines, recessive grid, one y-axis, hover crosshair/tooltip, legend for >= 2 series,
// and a table view for accessibility.
import { useEffect, useMemo, useRef, useState } from "react";

/** Measure a container so SVG text renders at true pixel size instead of being scaled. */
function useWidth(fallback = 720) {
  const ref = useRef<HTMLDivElement>(null);
  const [w, setW] = useState(fallback);
  useEffect(() => {
    if (!ref.current) return;
    const ro = new ResizeObserver(([e]) => setW(Math.max(280, Math.round(e.contentRect.width))));
    ro.observe(ref.current);
    return () => ro.disconnect();
  }, []);
  return [ref, w] as const;
}

export const SERIES = ["var(--series-1)", "var(--series-2)", "var(--series-3)", "var(--series-4)",
  "var(--series-5)", "var(--series-6)", "var(--series-7)", "var(--series-8)"];

export type Series = { name: string; points: { x: string; y: number | null }[]; dashed?: boolean; color?: string };
const col = (s: { color?: string }, i: number) => s.color ?? SERIES[i];
export type Band = { points: { x: string; lo: number; hi: number }[]; label: string };

function niceMax(v: number) {
  if (v <= 0) return 1;
  const p = Math.pow(10, Math.floor(Math.log10(v)));
  const n = v / p;
  return (n <= 1 ? 1 : n <= 2 ? 2 : n <= 5 ? 5 : 10) * p;
}
const compact = (v: number) => Intl.NumberFormat("en-GB", { notation: "compact", maximumFractionDigits: 1 }).format(v);

function TableView({ headers, rows }: { headers: string[]; rows: (string | number | null)[][] }) {
  return (
    <div className="max-h-64 overflow-auto rounded border border-gray-200">
      <table className="w-full text-xs tabular">
        <thead className="sticky top-0 bg-gray-50">
          <tr>{headers.map((h) => <th key={h} className="px-2 py-1 text-left font-medium text-gray-600">{h}</th>)}</tr>
        </thead>
        <tbody>
          {rows.map((r, i) => (
            <tr key={i} className="border-t border-gray-100">
              {r.map((c, j) => <td key={j} className="px-2 py-1">{c === null ? "-" : typeof c === "number" ? c.toLocaleString("en-GB") : c}</td>)}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Legend({ series }: { series: { name: string; dashed?: boolean; color?: string }[] }) {
  if (series.length < 2) return null;
  return (
    <div className="mb-2 flex flex-wrap gap-x-4 gap-y-1 text-xs" style={{ color: "var(--text-secondary)" }}>
      {series.map((s, i) => (
        <span key={s.name} className="inline-flex items-center gap-1.5">
          <svg width="16" height="8" aria-hidden><line x1="0" y1="4" x2="16" y2="4" stroke={col(s, i)} strokeWidth="2" strokeDasharray={s.dashed ? "4 3" : undefined} /></svg>
          {s.name}
        </span>
      ))}
    </div>
  );
}

export function LineChart({ series, band, height = 240, yLabel, xFormat }: {
  series: Series[]; band?: Band; height?: number; yLabel?: string; xFormat?: (x: string) => string;
}) {
  const [hover, setHover] = useState<number | null>(null);
  const [showTable, setShowTable] = useState(false);
  const ref = useRef<SVGSVGElement>(null);
  const [box, width] = useWidth();
  const padL = 48, padR = 16, padT = 10, padB = 26;
  const xs = useMemo(() => {
    const set = new Set<string>();
    series.forEach((s) => s.points.forEach((p) => set.add(p.x)));
    band?.points.forEach((p) => set.add(p.x));
    return [...set].sort();
  }, [series, band]);
  const maxY = niceMax(Math.max(1, ...series.flatMap((s) => s.points.map((p) => p.y ?? 0)), ...(band?.points.map((p) => p.hi) ?? [])));
  const X = (i: number) => padL + (xs.length <= 1 ? 0 : (i / (xs.length - 1)) * (width - padL - padR));
  const Y = (v: number) => padT + (1 - v / maxY) * (height - padT - padB);
  const idx = new Map(xs.map((x, i) => [x, i]));
  const f = xFormat ?? ((x: string) => x);
  const ticks = [0, 0.25, 0.5, 0.75, 1].map((t) => t * maxY);
  const xTickEvery = Math.max(1, Math.ceil(xs.length / Math.max(3, Math.floor(width / 80))));

  function onMove(e: React.MouseEvent) {
    const svg = ref.current;
    if (!svg || xs.length === 0) return;
    const r = svg.getBoundingClientRect();
    const px = ((e.clientX - r.left) / r.width) * width;
    const i = Math.round(((px - padL) / (width - padL - padR)) * (xs.length - 1));
    setHover(Math.max(0, Math.min(xs.length - 1, i)));
  }

  return (
    <div ref={box}>
      {xs.length === 0 ? <p className="text-sm text-gray-500">No data for this selection.</p> : <>
      <div className="flex items-start justify-between">
        <Legend series={series} />
        <button className="ml-auto text-xs text-blue-700 hover:underline" onClick={() => setShowTable(!showTable)}>
          {showTable ? "Show chart" : "Show table"}
        </button>
      </div>
      {showTable ? (
        <TableView headers={["Period", ...series.map((s) => s.name), ...(band ? [`${band.label} low`, `${band.label} high`] : [])]}
          rows={xs.map((x) => [f(x), ...series.map((s) => s.points.find((p) => p.x === x)?.y ?? null),
            ...(band ? [band.points.find((p) => p.x === x)?.lo ?? null, band.points.find((p) => p.x === x)?.hi ?? null] : [])])} />
      ) : (
        <div className="relative">
          <svg ref={ref} viewBox={`0 0 ${width} ${height}`} className="w-full" role="img"
            aria-label={`Line chart${yLabel ? " of " + yLabel : ""}`} onMouseMove={onMove} onMouseLeave={() => setHover(null)}>
            {ticks.map((t) => (
              <g key={t}>
                <line x1={padL} x2={width - padR} y1={Y(t)} y2={Y(t)} stroke="var(--grid)" strokeWidth="1" />
                <text x={padL - 6} y={Y(t) + 4} textAnchor="end" fontSize="11" fill="var(--text-secondary)" className="tabular">{compact(t)}</text>
              </g>
            ))}
            <line x1={padL} x2={width - padR} y1={Y(0)} y2={Y(0)} stroke="var(--axis)" />
            {xs.map((x, i) => i % xTickEvery === 0 && (
              <text key={x} x={X(i)} y={height - 8} textAnchor="middle" fontSize="11" fill="var(--text-secondary)">{f(x)}</text>
            ))}
            {band && band.points.length > 0 && (
              <path d={[...band.points.map((p, k) => `${k ? "L" : "M"}${X(idx.get(p.x)!)},${Y(p.hi)}`),
                ...[...band.points].reverse().map((p) => `L${X(idx.get(p.x)!)},${Y(p.lo)}`), "Z"].join(" ")}
                fill="var(--series-1)" opacity="0.12" />
            )}
            {series.map((s, si) => {
              const pts = s.points.filter((p) => p.y !== null).sort((a, b) => a.x.localeCompare(b.x));
              const d = pts.map((p, k) => `${k ? "L" : "M"}${X(idx.get(p.x)!)},${Y(p.y!)}`).join(" ");
              return (
                <g key={s.name}>
                  <path d={d} fill="none" stroke={col(s, si)} strokeWidth="2" className="chart-mark"
                    strokeDasharray={s.dashed ? "5 4" : undefined} strokeLinejoin="round" />
                  {/* sparse series get visible markers, otherwise a single point would draw nothing */}
                  {pts.length <= 3 && pts.map((p) => <circle key={p.x} cx={X(idx.get(p.x)!)} cy={Y(p.y!)} r="4" fill={col(s, si)} stroke="var(--surface-1)" strokeWidth="2" />)}
                </g>
              );
            })}
            {hover !== null && (
              <g>
                <line x1={X(hover)} x2={X(hover)} y1={padT} y2={Y(0)} stroke="var(--axis)" strokeDasharray="3 3" />
                {series.map((s, si) => {
                  const p = s.points.find((q) => q.x === xs[hover]);
                  return p && p.y !== null ? <circle key={s.name} cx={X(hover)} cy={Y(p.y)} r="4" fill={col(s, si)} stroke="var(--surface-1)" strokeWidth="2" /> : null;
                })}
              </g>
            )}
          </svg>
          {hover !== null && (
            <div className="pointer-events-none absolute top-1 rounded-md border border-gray-200 bg-white px-2.5 py-1.5 text-xs shadow-sm"
              style={{ left: `${Math.min(70, (X(hover) / width) * 100)}%` }}>
              <div className="mb-0.5 font-medium">{f(xs[hover])}</div>
              {series.map((s, si) => {
                const p = s.points.find((q) => q.x === xs[hover]);
                return p ? (
                  <div key={s.name} className="flex items-center gap-1.5 tabular">
                    <span className="inline-block h-2 w-2 rounded-full" style={{ background: col(s, si) }} />
                    <span className="text-gray-600">{s.name}</span>
                    <span className="ml-auto pl-3 font-medium">{p.y === null ? "-" : p.y.toLocaleString("en-GB")}</span>
                  </div>
                ) : null;
              })}
              {band && (() => {
                const b = band.points.find((q) => q.x === xs[hover]);
                return b ? <div className="text-gray-500 tabular">{band.label}: {b.lo.toLocaleString("en-GB")}–{b.hi.toLocaleString("en-GB")}</div> : null;
              })()}
            </div>
          )}
        </div>
      )}
      </>}
    </div>
  );
}

export function BarChart({ data, valueLabel = "Value", format = (v: number) => v.toLocaleString("en-GB"), maxBars = 15, selected, onSelect }: {
  data: { label: string; value: number | null; detail?: string; key?: string }[]; valueLabel?: string; format?: (v: number) => string; maxBars?: number;
  /** Drill-down: the key of the selected bar, and a handler called with a bar's key (or label) on click. */
  selected?: string; onSelect?: (key: string) => void;
}) {
  const [hover, setHover] = useState<number | null>(null);
  const [showTable, setShowTable] = useState(false);
  const rows = data.slice(0, maxBars);
  const max = niceMax(Math.max(1, ...rows.map((d) => d.value ?? 0)));
  return (
    <div>
      <div className="flex justify-end">
        <button className="text-xs text-blue-700 hover:underline" onClick={() => setShowTable(!showTable)}>{showTable ? "Show chart" : "Show table"}</button>
      </div>
      {showTable ? (
        <TableView headers={["Item", valueLabel, "Detail"]} rows={rows.map((r) => [r.label, r.value, r.detail ?? ""])} />
      ) : (
        <div className="space-y-[2px]" role="list">
          {rows.map((d, i) => (
            <div key={d.label} role="listitem" aria-selected={onSelect ? selected === (d.key ?? d.label) : undefined}
              className={`group relative flex items-center gap-2 rounded py-0.5 text-xs ${onSelect ? "cursor-pointer" : ""} ${
                onSelect && selected === (d.key ?? d.label) ? "bg-blue-50 ring-1 ring-blue-200" : ""}`}
              onClick={onSelect ? () => onSelect(d.key ?? d.label) : undefined}
              onMouseEnter={() => setHover(i)} onMouseLeave={() => setHover(null)}>
              <div className="w-40 shrink-0 truncate text-gray-700" title={d.label}>{d.label}</div>
              <div className="relative h-4 flex-1">
                <div className="chart-mark h-4 rounded-r" style={{ width: `${((d.value ?? 0) / max) * 100}%`, background: "var(--series-1)",
                  opacity: hover === null || hover === i ? 1 : 0.55 }} />
              </div>
              <div className="w-20 shrink-0 text-right tabular text-gray-800">{d.value === null ? "<10" : format(d.value)}</div>
              {hover === i && d.detail && (
                <div className="pointer-events-none absolute left-44 -top-7 z-10 rounded border border-gray-200 bg-white px-2 py-1 shadow-sm">{d.detail}</div>
              )}
            </div>
          ))}
        </div>
      )}
    </div>
  );
}

// Sequential single-hue ramp (blue 100 -> 650) for magnitude.
const RAMP = ["#cce3fd", "#9dc8f7", "#6aabf1", "#338ced", "#2370cd", "#1757ac", "#0f4a96"];

export function Heatmap({ cells, rows, cols, rowLabel, colLabel }: {
  cells: { r: number; c: number; v: number }[]; rows: string[]; cols: string[]; rowLabel: string; colLabel: string;
}) {
  const [hover, setHover] = useState<{ r: number; c: number; v: number } | null>(null);
  const max = Math.max(1, ...cells.map((x) => x.v));
  const get = (r: number, c: number) => cells.find((x) => x.r === r && x.c === c);
  return (
    <div className="overflow-x-auto">
      <table className="text-[10px]" aria-label={`${rowLabel} by ${colLabel}`}>
        <thead><tr><th />{cols.map((c) => <th key={c} className="px-0.5 font-normal text-gray-500">{c}</th>)}</tr></thead>
        <tbody>
          {rows.map((rl, r) => (
            <tr key={rl}>
              <td className="pr-2 text-gray-600">{rl}</td>
              {cols.map((_, c) => {
                const cell = get(r, c);
                const step = cell ? Math.min(RAMP.length - 1, Math.floor((cell.v / max) * RAMP.length)) : -1;
                return (
                  <td key={c} className="p-[1px]" onMouseEnter={() => cell && setHover(cell)} onMouseLeave={() => setHover(null)}>
                    <div className="h-4 w-5 rounded-sm" style={{ background: step < 0 ? "#f3f4f6" : RAMP[step] }}
                      title={cell ? `${rl} ${cols[c]}: ${cell.v}` : "no data"} />
                  </td>
                );
              })}
            </tr>
          ))}
        </tbody>
      </table>
      <div className="mt-2 flex items-center gap-2 text-xs text-gray-500">
        <span>Low</span>{RAMP.map((c) => <span key={c} className="inline-block h-2 w-5" style={{ background: c }} />)}<span>High</span>
        {hover && <span className="ml-4 text-gray-800 tabular">{rows[hover.r]} {cols[hover.c]}: {hover.v.toLocaleString("en-GB")} avg/day</span>}
      </div>
    </div>
  );
}

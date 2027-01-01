"use client";
import { useState } from "react";

// SCHEMATIC dot maps of the DGIE service network: a lat/lon frame with graticule and place
// labels, and no boundaries drawn. Coordinates are approximate city / crossing locations from
// the reference data (ref.org_unit). Not an official map.

export type MapPoint = {
  code: string; name: string; lat: number; lon: number; value: number; group: string; sub?: string;
};

type Frame = { lat: [number, number]; lon: [number, number]; w: number; h: number; latTicks: number[]; lonTicks: number[];
  labels: { text: string; lat: number; lon: number }[] };

export const RWANDA_FRAME: Frame = {
  lat: [-2.9, -0.95], lon: [28.75, 31.0], w: 520, h: 420,
  latTicks: [-1, -1.5, -2, -2.5], lonTicks: [29, 29.5, 30, 30.5],
  labels: [{ text: "Uganda ↑", lat: -0.99, lon: 29.9 }, { text: "↓ Burundi", lat: -2.87, lon: 29.9 },
           { text: "DR Congo ←", lat: -2.2, lon: 28.83 }, { text: "Tanzania →", lat: -1.6, lon: 30.86 }],
};

export const WORLD_FRAME: Frame = {
  lat: [-42, 64], lon: [-125, 150], w: 760, h: 340,
  latTicks: [-30, 0, 30, 60], lonTicks: [-90, -45, 0, 45, 90, 135],
  labels: [{ text: "AMERICAS", lat: 52, lon: -105 }, { text: "EUROPE", lat: 61, lon: 5 },
           { text: "AFRICA", lat: -30, lon: 15 }, { text: "ASIA & GULF", lat: 55, lon: 95 },
           { text: "Kigali", lat: -6.5, lon: 30.1 }],
};

const GROUP_COLOR: Record<string, string> = {
  PASSPORT_OFFICE: "var(--series-1)", DISTRICT_OFFICE: "var(--series-2)", SERVICE_DESK: "var(--series-4)",
  HQ: "var(--series-5, #6b21a8)", BORDER_POST: "var(--series-3)",
  "CONT-AFR": "var(--series-1)", "CONT-EUR": "var(--series-2)", "CONT-AME": "var(--series-3)", "CONT-ASI": "var(--series-4)",
};

export function groupColor(g: string) {
  return GROUP_COLOR[g] ?? "var(--series-6, #64748b)";
}

export function NetworkMap({ points, frame, selected, onSelect, format, unit, hub }: {
  points: MapPoint[]; frame: Frame; selected?: string | null; onSelect?: (code: string) => void;
  format: (v: number) => string; unit: string; hub?: { lat: number; lon: number };
}) {
  const [hover, setHover] = useState<string | null>(null);
  const PAD = 26;
  const { w: W, h: H } = frame;
  const x = (lon: number) => PAD + ((lon - frame.lon[0]) / (frame.lon[1] - frame.lon[0])) * (W - 2 * PAD);
  const y = (lat: number) => PAD + ((frame.lat[1] - lat) / (frame.lat[1] - frame.lat[0])) * (H - 2 * PAD);
  const max = Math.max(1, ...points.map((p) => p.value));
  const r = (v: number) => 3 + 16 * Math.sqrt(Math.max(0, v) / max);
  const sorted = [...points].sort((a, b) => b.value - a.value);       // large first, small drawn on top
  const h = points.find((p) => p.code === hover) ?? points.find((p) => p.code === selected);
  return (
    <div className="relative">
      <svg viewBox={`0 0 ${W} ${H}`} className="w-full" role="img"
        aria-label={`Schematic map of ${points.length} service points sized by ${unit}. The table beside it lists exact values.`}>
        <rect x={PAD} y={PAD} width={W - 2 * PAD} height={H - 2 * PAD} fill="var(--surface-2, #f7f8fa)" stroke="#d9dde3" rx={6} />
        {frame.latTicks.map((lat) => (
          <g key={`la${lat}`}>
            <line x1={PAD} x2={W - PAD} y1={y(lat)} y2={y(lat)} stroke="#e6e9ee" />
            <text x={W - PAD - 4} y={y(lat) - 3} textAnchor="end" fontSize={10} fill="#8a93a0">
              {Math.abs(lat)}°{lat < 0 ? "S" : lat > 0 ? "N" : ""}</text>
          </g>
        ))}
        {frame.lonTicks.map((lon) => (
          <g key={`lo${lon}`}>
            <line y1={PAD} y2={H - PAD} x1={x(lon)} x2={x(lon)} stroke="#e6e9ee" />
            <text y={H - PAD - 4} x={x(lon) + 3} fontSize={10} fill="#8a93a0">{Math.abs(lon)}°{lon < 0 ? "W" : "E"}</text>
          </g>
        ))}
        {frame.labels.map((l) => (
          <text key={l.text} x={x(l.lon)} y={y(l.lat)} textAnchor="middle" fontSize={11} fill="#5b6472" letterSpacing={0.5}>{l.text}</text>
        ))}
        {hub && sorted.map((p) => (
          <line key={`arc-${p.code}`} x1={x(hub.lon)} y1={y(hub.lat)} x2={x(p.lon)} y2={y(p.lat)}
            stroke="#94a3b8" strokeOpacity={hover === p.code || selected === p.code ? 0.9 : 0.18} strokeWidth={1} />
        ))}
        {hub && <circle cx={x(hub.lon)} cy={y(hub.lat)} r={4} fill="#1f2937" />}
        {sorted.map((p) => {
          const isSel = selected === p.code;
          return (
            <g key={p.code} className={onSelect ? "cursor-pointer" : ""} onClick={() => onSelect?.(p.code)}
              onMouseEnter={() => setHover(p.code)} onMouseLeave={() => setHover(null)}
              role="button" tabIndex={0} aria-label={`${p.name}: ${format(p.value)} ${unit}`}
              onKeyDown={(e) => { if (e.key === "Enter" || e.key === " ") onSelect?.(p.code); }}>
              <circle cx={x(p.lon)} cy={y(p.lat)} r={r(p.value) + 5} fill="transparent" />
              <circle cx={x(p.lon)} cy={y(p.lat)} r={r(p.value)} fill={groupColor(p.group)}
                fillOpacity={hover && hover !== p.code ? 0.35 : 0.75} stroke={isSel ? "#111827" : "#fff"} strokeWidth={isSel ? 2.2 : 1.4} />
            </g>
          );
        })}
      </svg>
      {h && (
        <div className="pointer-events-none absolute left-3 top-3 max-w-[18rem] rounded border border-gray-200 bg-white/95 px-2.5 py-1.5 text-xs shadow-sm">
          <div className="font-medium text-gray-900">{h.name}</div>
          {h.sub && <div className="text-gray-500">{h.sub}</div>}
          <div className="tabular text-gray-800">{format(h.value)} {unit}</div>
        </div>
      )}
    </div>
  );
}

export function Legend({ items }: { items: { key: string; label: string }[] }) {
  return (
    <div className="mt-2 flex flex-wrap gap-x-4 gap-y-1 text-xs text-gray-600">
      {items.map((i) => (
        <span key={i.key} className="inline-flex items-center gap-1.5">
          <span className="inline-block h-2.5 w-2.5 rounded-full" style={{ background: groupColor(i.key) }} />{i.label}
        </span>
      ))}
      <span className="text-gray-400">Circle area ∝ value</span>
    </div>
  );
}

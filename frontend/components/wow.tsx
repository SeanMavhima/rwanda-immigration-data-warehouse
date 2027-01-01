"use client";
import { ReactNode, useEffect, useRef, useState } from "react";
import { api } from "@/lib/api";

// Showcase components for the Command Centre and Pitch mode: a dark "operations room" theme.
// Colours: the dataviz method's DARK steps, validated against the surface #0b1424
// (categorical slots 1-4 pass all checks; maps use at most 3 slots, which pass all-pairs).
export const DARK = {
  surface: "#0b1424", panel: "#111d33", line: "#1e2d48", text: "#e6edf7", muted: "#9fb0c8",
  s1: "#338ced", s2: "#e76624", s3: "#00a888", s4: "#d28e05",
  good: "#0aac23", warning: "#fbb315", serious: "#f18a59", critical: "#dc3c3d",
};

export type Insight = {
  id: string; kind: string; severity: "critical" | "warning" | "good" | "info"; title: string; detail: string;
  metric: string; org_code: string | null; org_name: string; level: string; value: number | null;
  baseline: number | null; change_pct: number | null; series: { x: string; y: number }[];
};
export type Overview = {
  as_of: string; window: string; scope: string[];
  headline: Record<string, number | null>; delta_pct: Record<string, number | null>;
  series: Record<string, number | string>[];
  by_network: { network_code: string; network_name: string; points: number; applications: number; office_visits: number;
                consular_requests: number; border_movements: number }[];
  network: { service_points: number; district_offices: number; entry_points: number; missions: number;
             countries_served: number; time_zones: number; currencies: number };
  platform: { sources: number | null; datasets: number | null; lineage_edges: number | null; glossary_terms: number | null;
              metrics: number | null; dq_rules: number | null; gold_rows: number | null;
              facts_by_type: { fact_type: string; n: number }[] | null;
              quality: { score: number; rules_passed: number; rules: number; entities_reconciled: number; entities: number } | null;
              last_run: { run_id: number; seconds: number; finished_at: string } | null };
};
export type DirRow = { org_code: string; org_name: string; org_type: string; network_code: string; region_code: string;
  region_name: string; city: string | null; country_name: string | null; latitude: number | null; longitude: number | null;
  is_overseas: boolean; is_active: boolean; countries_served: number };

/** Session guard for the stand-alone (full-screen) pages. */
export function useSession() {
  const [ok, setOk] = useState<boolean | null>(null);
  const [scope, setScope] = useState<string[]>([]);
  useEffect(() => {
    api<{ org_scope: string[] }>("/auth/me").then((m) => { setScope(m.org_scope); setOk(true); })
      .catch(() => { window.location.href = "/"; });
  }, []);
  return { ok, scope };
}

/** Counts up to ``value`` once (respecting reduced motion). */
export function CountUp({ value, format, duration = 1200 }: { value: number | null | undefined; format: (v: number) => string; duration?: number }) {
  const [v, setV] = useState(0);
  const from = useRef(0);
  useEffect(() => {
    if (value == null) return;
    const reduce = typeof window !== "undefined" && window.matchMedia?.("(prefers-reduced-motion: reduce)").matches;
    if (reduce) { setV(value); return; }
    const start = performance.now(), a = from.current;
    let raf = 0;
    const tick = (t: number) => {
      const p = Math.min(1, (t - start) / duration);
      const e = 1 - Math.pow(1 - p, 3);
      setV(a + (value - a) * e);
      if (p < 1) raf = requestAnimationFrame(tick); else from.current = value;
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [value, duration]);
  if (value == null) return <span>-</span>;
  return <span className="tabular">{format(v)}</span>;
}

/** Small line with a hover readout (month and value). */
export function Sparkline({ points, color = DARK.s1, height = 36, format = (v: number) => Math.round(v).toLocaleString("en-GB"), label }: {
  points: { x: string; y: number | null }[]; color?: string; height?: number; format?: (v: number) => string; label: string;
}) {
  const [hover, setHover] = useState<number | null>(null);
  const box = useRef<HTMLDivElement>(null);
  const [W, setW] = useState(240);
  useEffect(() => {
    if (!box.current) return;
    const ro = new ResizeObserver(([e]) => setW(Math.max(60, Math.round(e.contentRect.width))));
    ro.observe(box.current);
    return () => ro.disconnect();
  }, []);
  const H = height, P = 4;
  const ys = points.map((p) => p.y ?? 0);
  const max = Math.max(1, ...ys), min = Math.min(0, ...ys);
  const x = (i: number) => P + (i / Math.max(1, points.length - 1)) * (W - 2 * P);
  const y = (v: number) => H - P - ((v - min) / (max - min || 1)) * (H - 2 * P);
  const d = points.map((p, i) => `${i ? "L" : "M"}${x(i).toFixed(1)},${y(p.y ?? 0).toFixed(1)}`).join("");
  const h = hover !== null ? points[hover] : null;
  if (points.length < 2) return <div ref={box} style={{ height }} />;
  return (
    <div className="relative" ref={box}>
      <svg viewBox={`0 0 ${W} ${H}`} width={W} height={H} className="block" role="img"
        aria-label={`${label}: ${points.length} months, latest ${format(ys[ys.length - 1] ?? 0)}`}
        onMouseLeave={() => setHover(null)}
        onMouseMove={(e) => {
          const r = (e.currentTarget as SVGSVGElement).getBoundingClientRect();
          const i = Math.round(((e.clientX - r.left) / r.width * W - P) / (W - 2 * P) * (points.length - 1));
          setHover(Math.max(0, Math.min(points.length - 1, i)));
        }}>
        <path d={`${d}L${x(points.length - 1)},${H - P}L${x(0)},${H - P}Z`} fill={color} opacity={0.12} />
        <path d={d} fill="none" stroke={color} strokeWidth={2} strokeLinejoin="round" strokeLinecap="round" />
        {points.length > 0 && <circle cx={x(points.length - 1)} cy={y(ys[ys.length - 1])} r={2.5} fill={color} />}
        {hover !== null && (
          <g>
            <line x1={x(hover)} x2={x(hover)} y1={P} y2={H - P} stroke={DARK.muted} strokeWidth={1} strokeDasharray="2 2" />
            <circle cx={x(hover)} cy={y(ys[hover])} r={3.5} fill={color} stroke={DARK.surface} strokeWidth={2} />
          </g>
        )}
      </svg>
      {h && (
        <div className="pointer-events-none absolute -top-7 right-0 rounded px-1.5 py-0.5 text-[11px]"
          style={{ background: DARK.panel, color: DARK.text, border: `1px solid ${DARK.line}` }}>
          {new Date(h.x + "T00:00:00").toLocaleDateString("en-GB", { month: "short", year: "numeric" })}: <b>{format(h.y ?? 0)}</b>
        </div>
      )}
    </div>
  );
}

const SEV: Record<Insight["severity"], { color: string; icon: string; label: string }> = {
  critical: { color: DARK.critical, icon: "⛔", label: "Critical" },
  warning: { color: DARK.warning, icon: "▲", label: "Attention" },
  good: { color: DARK.good, icon: "✓", label: "Good practice" },
  info: { color: DARK.s1, icon: "ℹ", label: "Trend" },
};

export function InsightCard({ i, compact = false }: { i: Insight; compact?: boolean }) {
  const s = SEV[i.severity];
  return (
    <article className="rounded-lg p-3" style={{ background: DARK.panel, border: `1px solid ${DARK.line}`, borderLeft: `3px solid ${s.color}` }}>
      <div className="mb-1 flex items-center gap-1.5 text-[11px] font-semibold uppercase tracking-wider" style={{ color: s.color }}>
        <span aria-hidden>{s.icon}</span>{s.label}
        <span className="ml-auto font-normal normal-case tracking-normal" style={{ color: DARK.muted }}>{i.kind}</span>
      </div>
      <h3 className="text-sm font-semibold leading-snug" style={{ color: DARK.text }}>{i.title}</h3>
      {!compact && <p className="mt-1 text-xs leading-relaxed" style={{ color: DARK.muted }}>{i.detail}</p>}
      {i.series?.length > 2 && (
        <div className="mt-2"><Sparkline points={i.series} color={i.severity === "good" ? DARK.s3 : DARK.s1} label={i.title} height={30}
          format={(v) => (Math.abs(v) >= 100 ? Math.round(v).toLocaleString("en-GB") : v.toFixed(1))} /></div>
      )}
    </article>
  );
}

export type Dot = { code: string; name: string; lat: number; lon: number; value: number; color: string; flagged?: boolean; sub?: string };

/** Dark schematic dot map (graticule only, no boundaries), with optional hub arcs and pulses. */
export function DarkMap({ dots, frame, hub, unit, format, height }: {
  dots: Dot[]; frame: { lat: [number, number]; lon: [number, number]; w: number; h: number; labels?: { t: string; lat: number; lon: number }[] };
  hub?: { lat: number; lon: number; label: string }; unit: string; format: (v: number) => string; height?: number;
}) {
  const [hover, setHover] = useState<Dot | null>(null);
  const { w: W, h: H } = frame, P = 14;
  const x = (lon: number) => P + ((lon - frame.lon[0]) / (frame.lon[1] - frame.lon[0])) * (W - 2 * P);
  const y = (lat: number) => P + ((frame.lat[1] - lat) / (frame.lat[1] - frame.lat[0])) * (H - 2 * P);
  const max = Math.max(1, ...dots.map((d) => d.value));
  const r = (v: number) => 2.5 + 13 * Math.sqrt(Math.max(0, v) / max);
  const sorted = [...dots].sort((a, b) => b.value - a.value);
  const arc = (d: Dot) => {
    if (!hub) return "";
    const x1 = x(hub.lon), y1 = y(hub.lat), x2 = x(d.lon), y2 = y(d.lat);
    const mx = (x1 + x2) / 2, my = (y1 + y2) / 2 - Math.hypot(x2 - x1, y2 - y1) * 0.22;
    return `M${x1},${y1} Q${mx},${my} ${x2},${y2}`;
  };
  const lats = Array.from({ length: 7 }, (_, i) => frame.lat[0] + ((frame.lat[1] - frame.lat[0]) * i) / 6);
  const lons = Array.from({ length: 9 }, (_, i) => frame.lon[0] + ((frame.lon[1] - frame.lon[0]) * i) / 8);
  return (
    <div className="relative">
      <svg viewBox={`0 0 ${W} ${H}`} className="w-full" style={height ? { height } : undefined} role="img"
        aria-label={`Schematic map: ${dots.length} service points sized by ${unit}`}>
        <defs>
          <radialGradient id="glow"><stop offset="0%" stopColor={DARK.s1} stopOpacity="0.55" /><stop offset="100%" stopColor={DARK.s1} stopOpacity="0" /></radialGradient>
        </defs>
        {lats.map((l) => <line key={`a${l}`} x1={P} x2={W - P} y1={y(l)} y2={y(l)} stroke={DARK.line} strokeWidth={0.6} />)}
        {lons.map((l) => <line key={`o${l}`} y1={P} y2={H - P} x1={x(l)} x2={x(l)} stroke={DARK.line} strokeWidth={0.6} />)}
        {frame.labels?.map((l) => (
          <text key={l.t} x={x(l.lon)} y={y(l.lat)} textAnchor="middle" fontSize={10} letterSpacing={2} fill={DARK.muted} opacity={0.7}>{l.t}</text>
        ))}
        {hub && sorted.map((d) => (
          <path key={`arc-${d.code}`} d={arc(d)} fill="none" stroke={d.flagged ? DARK.warning : DARK.s1}
            strokeOpacity={hover?.code === d.code ? 0.95 : d.flagged ? 0.8 : 0.28} strokeWidth={d.flagged ? 1.4 : 0.9}
            className="ridwip-flow" />
        ))}
        {hub && <circle cx={x(hub.lon)} cy={y(hub.lat)} r={26} fill="url(#glow)" />}
        {sorted.map((d) => (
          <g key={d.code} onMouseEnter={() => setHover(d)} onMouseLeave={() => setHover(null)} tabIndex={0}
            role="button" aria-label={`${d.name}: ${format(d.value)} ${unit}${d.flagged ? ", flagged by an insight" : ""}`}
            onFocus={() => setHover(d)} onBlur={() => setHover(null)}>
            {d.flagged && <circle cx={x(d.lon)} cy={y(d.lat)} r={r(d.value) + 6} fill="none" stroke={DARK.warning} strokeWidth={1.5} className="ridwip-pulse" />}
            <circle cx={x(d.lon)} cy={y(d.lat)} r={r(d.value) + 6} fill="transparent" />
            <circle cx={x(d.lon)} cy={y(d.lat)} r={r(d.value)} fill={d.color} fillOpacity={hover && hover.code !== d.code ? 0.45 : 0.85}
              stroke={DARK.surface} strokeWidth={1.5} />
          </g>
        ))}
        {hub && (
          <g pointerEvents="none">
            <circle cx={x(hub.lon)} cy={y(hub.lat)} r={9} fill="none" stroke="#fff" strokeWidth={1.5} className="ridwip-pulse" />
            <circle cx={x(hub.lon)} cy={y(hub.lat)} r={5} fill="#fff" stroke={DARK.surface} strokeWidth={2} />
            <text x={x(hub.lon) - 10} y={y(hub.lat) + 4} textAnchor="end" fontSize={12} fill="#fff" fontWeight={700}
              stroke={DARK.surface} strokeWidth={4} paintOrder="stroke">{hub.label}</text>
          </g>
        )}
      </svg>
      {hover && (
        <div className="pointer-events-none absolute left-3 top-3 max-w-[16rem] rounded-md px-2.5 py-1.5 text-xs shadow-lg"
          style={{ background: DARK.panel, border: `1px solid ${DARK.line}`, color: DARK.text }}>
          <div className="font-semibold">{hover.name}</div>
          {hover.sub && <div style={{ color: DARK.muted }}>{hover.sub}</div>}
          <div className="tabular">{format(hover.value)} {unit}{hover.flagged ? " · flagged" : ""}</div>
        </div>
      )}
    </div>
  );
}

export const WORLD = { lat: [-42, 62] as [number, number], lon: [-125, 150] as [number, number], w: 900, h: 380,
  labels: [{ t: "AMERICAS", lat: 50, lon: -100 }, { t: "EUROPE", lat: 60, lon: 10 }, { t: "AFRICA", lat: -32, lon: 18 },
           { t: "ASIA · GULF", lat: 52, lon: 100 }] };
export const RWANDA = { lat: [-2.9, -0.98] as [number, number], lon: [28.8, 30.95] as [number, number], w: 420, h: 380,
  labels: [{ t: "UGANDA", lat: -1.02, lon: 30.0 }, { t: "BURUNDI", lat: -2.86, lon: 29.9 }, { t: "DRC", lat: -2.0, lon: 28.9 },
           { t: "TANZANIA", lat: -1.7, lon: 30.85 }] };

export function Panel({ title, children, className = "", right }: { title?: string; children: ReactNode; className?: string; right?: ReactNode }) {
  return (
    <section className={`rounded-xl p-4 ${className}`} style={{ background: DARK.panel, border: `1px solid ${DARK.line}` }}>
      {(title || right) && (
        <header className="mb-3 flex items-center justify-between">
          {title && <h2 className="text-[11px] font-semibold uppercase tracking-[0.18em]" style={{ color: DARK.muted }}>{title}</h2>}
          {right}
        </header>
      )}
      {children}
    </section>
  );
}

export const n0 = (v: number) => Math.round(v).toLocaleString("en-GB");
export const n1 = (v: number) => v.toLocaleString("en-GB", { minimumFractionDigits: 1, maximumFractionDigits: 1 });
export const usd = (v: number) => v.toLocaleString("en-GB", { style: "currency", currency: "USD", maximumFractionDigits: 0 });
export const compact = (v: number) => Intl.NumberFormat("en-GB", { notation: "compact", maximumFractionDigits: 1 }).format(v);

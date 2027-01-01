"use client";
import { geoEqualEarth, geoGraticule10, geoPath } from "d3-geo";
import type { Feature, FeatureCollection, Geometry } from "geojson";
import { useEffect, useMemo, useRef, useState } from "react";
import { feature } from "topojson-client";
import type { GeometryCollection, Topology } from "topojson-specification";
import { api } from "@/lib/api";

// Real world map of Rwanda's presence abroad, drawn from Natural Earth country geometry
// (world-atlas 50m, bundled in /public/geo: no tile server, nothing leaves the network).
// Encoding (dataviz method): ONE hue for consular jurisdiction (dark = host country of a
// resident mission, light = concurrent accreditation), slot 2 for Kigali, slot 3 for honorary
// consulates, which also differ by shape (triangle vs circle), so colour is never the only cue.

export type WorldPoint = {
  org_code: string; org_name: string; org_type: string; mission_type: string | null; region_code: string; region_name: string;
  city: string; country_iso3: string; country_name: string; country_iso_numeric: string | null;
  latitude: number; longitude: number; timezone: string; opened_on: string | null; closed_on: string | null;
  supervising_org_code: string | null; source_code: string | null; evidence: string | null; open_on_date: boolean;
  countries_served: number;
  activity_12m: { consular_requests: number | null; passports_dispatched: number | null; office_visits: number | null;
                  avg_transit_days: number | null } | null;
};
export type WorldCountry = {
  country_iso3: string; country_iso_numeric: string | null; country_name: string; country_region: string;
  mission_code: string; mission_name: string; is_resident: boolean; basis: string; source_code: string | null;
  valid_from: string; missions_serving: number;
};
export type WorldData = {
  as_of: string; activity_to: string | null; note: string;
  summary: { resident_missions: number; embassies: number; consulates_general: number; permanent_missions: number;
             honorary_consulates: number; countries_served: number; countries_resident: number; countries_concurrent: number;
             by_basis: Record<string, number>; host_countries: number };
  points: WorldPoint[]; countries: WorldCountry[];
  changes: { country_iso3: string; country_name: string; mission_code: string; mission_name: string; is_resident: boolean;
             basis: string; valid_from: string; valid_to: string; source_code: string | null }[];
  planned: { city: string; country_iso3: string; country_name: string; country_iso_numeric: string | null; status: string;
             source_code: string; note: string | null }[];
  sources: { source_code: string; title: string; publisher: string; url: string; evidence: string; retrieved_on: string }[];
};

export type MapTheme = {
  surface: string; land: string; border: string; text: string; muted: string; panel: string; line: string;
  s1: string; s2: string; s3: string; warning: string; ocean: string;
};
export const MAP_DARK: MapTheme = {
  surface: "#0b1424", ocean: "#0d182b", land: "#1c2a43", border: "#0b1424", text: "#e6edf7", muted: "#9fb0c8",
  panel: "#111d33", line: "#1e2d48", s1: "#338ced", s2: "#e76624", s3: "#00a888", warning: "#fbb315",
};
export const MAP_LIGHT: MapTheme = {
  surface: "#ffffff", ocean: "#f6f8fb", land: "#e3e8ef", border: "#ffffff", text: "#111827", muted: "#4b5563",
  panel: "#ffffff", line: "#e5e7eb", s1: "#257de0", s2: "#f47230", s3: "#00b894", warning: "#b7791f",
};

const KIGALI: [number, number] = [30.06, -1.95];
const W = 960, H = 470;

type Geo = FeatureCollection<Geometry, { name: string }>;
let geoCache: Promise<Geo> | null = null;
function loadGeo(): Promise<Geo> {
  geoCache ??= fetch("/geo/countries-50m.json").then((r) => r.json()).then((t: Topology) => {
    const fc = feature(t, t.objects.countries as GeometryCollection<{ name: string }>) as unknown as Geo;
    return { ...fc, features: fc.features.filter((f) => f.id !== "010") };   // drop Antarctica
  });
  return geoCache;
}

type Hover = { x: number; y: number; title: string; lines: string[] } | null;

/** Zoom views (lon/lat boxes). Europe is dense: 18 missions and 9 honorary consulates. */
export const VIEWS: Record<string, { label: string; box: [[number, number], [number, number]] | null }> = {
  world: { label: "World", box: null },
  europe: { label: "Europe", box: [[-12, 35], [40, 61]] },
  africa: { label: "Africa", box: [[-20, -36], [52, 38]] },
  asia: { label: "Asia & Gulf", box: [[30, -12], [146, 48]] },
  americas: { label: "Americas", box: [[-125, -35], [-35, 58]] },
};

export function WorldMap({ data, theme = MAP_DARK, flagged, height, arcs = true, onSelect, selected, initialView = "world" }: {
  data: WorldData | null; theme?: MapTheme; flagged?: Set<string>; height?: number; arcs?: boolean;
  onSelect?: (code: string | null) => void; selected?: string | null; initialView?: string;
}) {
  const [view, setView] = useState(initialView);
  const [geo, setGeo] = useState<Geo | null>(null);
  const [hover, setHover] = useState<Hover>(null);
  const [focus, setFocus] = useState<string | null>(null);      // mission whose jurisdiction is highlighted
  const wrap = useRef<HTMLDivElement>(null);
  useEffect(() => { loadGeo().then(setGeo).catch(() => setGeo(null)); }, []);

  const { path, proj } = useMemo(() => {
    const p = geoEqualEarth();
    const box = VIEWS[view]?.box;
    if (box) {
      const [[x0, y0], [x1, y1]] = box;
      p.fitExtent([[6, 6], [W - 6, H - 6]], { type: "MultiPoint", coordinates: [[x0, y0], [x1, y0], [x1, y1], [x0, y1], [(x0 + x1) / 2, y1], [(x0 + x1) / 2, y0]] });
    } else if (geo) p.fitExtent([[6, 6], [W - 6, H - 6]], geo); else p.scale(170).translate([W / 2, H / 2]);
    return { proj: p, path: geoPath(p) };
  }, [geo, view]);
  const zoom = view === "world" ? 1 : view === "europe" ? 1.6 : 1.3;      // marks grow a little when zoomed

  const byNum = useMemo(() => new Map((data?.countries ?? []).filter((c) => c.country_iso_numeric)
    .map((c) => [c.country_iso_numeric as string, c])), [data]);
  const planned = useMemo(() => new Map((data?.planned ?? []).map((p) => [p.country_iso_numeric ?? "", p])), [data]);
  const pts = useMemo(() => (data?.points ?? []).filter((p) => p.open_on_date), [data]);
  const missions = pts.filter((p) => p.org_type !== "HONORARY_CONSULATE");
  const honorary = pts.filter((p) => p.org_type === "HONORARY_CONSULATE");
  const maxReq = Math.max(1, ...missions.map((m) => m.activity_12m?.consular_requests ?? 0));
  const rad = (m: WorldPoint) => (3 + 5.5 * Math.sqrt((m.activity_12m?.consular_requests ?? 0) / maxReq)) * (view === "world" ? 1 : 1.25);
  const active = focus ?? selected ?? null;
  const byCode = new Map(pts.map((p) => [p.org_code, p]));

  const move = (e: React.MouseEvent, title: string, lines: string[]) => {
    const r = wrap.current?.getBoundingClientRect();
    if (!r) return;
    setHover({ x: e.clientX - r.left, y: e.clientY - r.top, title, lines });
  };
  const xy = (lon: number, lat: number) => proj([lon, lat]) ?? [0, 0];
  const [kx, ky] = xy(KIGALI[0], KIGALI[1]);

  const fill = (num: string | undefined) => {
    if (num === "646") return theme.s2;
    return num && byNum.has(num) ? theme.s1 : theme.land;   // resident vs concurrent differ by opacity
  };
  const fillOpacity = (num: string | undefined) => {
    if (num === "646") return 1;
    const c = num ? byNum.get(num) : undefined;
    if (!c) return 1;
    const base = c.is_resident ? 0.95 : 0.3;
    if (!active) return base;
    return c.mission_code === active ? Math.max(base, 0.75) : base * 0.35;
  };

  return (
    <div ref={wrap} className="relative" onMouseLeave={() => { setHover(null); setFocus(null); }}>
      <div className="absolute right-2 top-2 z-10 flex gap-1 text-[11px]" role="group" aria-label="Zoom to a region">
        {Object.entries(VIEWS).map(([k, v]) => (
          <button key={k} onClick={() => setView(k)} aria-pressed={view === k} className="rounded px-2 py-0.5"
            style={{ background: view === k ? theme.text : theme.panel, color: view === k ? theme.surface : theme.muted,
                     border: `1px solid ${theme.line}`, opacity: 0.95 }}>{v.label}</button>
        ))}
      </div>
      <svg viewBox={`0 0 ${W} ${H}`} className="w-full overflow-hidden" style={height ? { height } : undefined} role="img"
        aria-label={`World map: ${data?.summary.resident_missions ?? "-"} resident missions, ${data?.summary.honorary_consulates ?? "-"} honorary consulates, ${data?.summary.countries_served ?? "-"} countries served, as at ${data?.as_of ?? ""}`}>
        <path d={path({ type: "Sphere" }) ?? ""} fill={theme.ocean} />
        <path d={path(geoGraticule10()) ?? ""} fill="none" stroke={theme.line} strokeWidth={0.4} />
        {geo?.features.map((f: Feature<Geometry, { name: string }>) => {
          const num = f.id as string | undefined;
          const c = num ? byNum.get(num) : undefined;
          const pl = num ? planned.get(num) : undefined;
          return (
            <path key={String(f.id ?? f.properties.name)} d={path(f) ?? ""} fill={fill(num)} fillOpacity={fillOpacity(num)}
              stroke={pl ? theme.warning : theme.border} strokeWidth={pl ? 0.9 : 0.35} strokeDasharray={pl ? "2 1.5" : undefined}
              onMouseMove={(e) => move(e, f.properties.name, num === "646"
                ? ["Home: DGIE headquarters, Kigali", "Passports are printed here and sent by diplomatic bag"]
                : c ? [c.is_resident ? `Resident mission: ${c.mission_name}` : `Served from ${c.mission_name} (concurrent accreditation)`,
                       `Basis: ${c.basis.toLowerCase()}${c.source_code ? ` · source ${c.source_code}` : ""}`,
                       ...(c.missions_serving > 1 ? [`${c.missions_serving} missions serve this country`] : []),
                       ...(pl ? [`Planned: ${pl.city} (${pl.status.toLowerCase()})`] : [])]
                : pl ? [`Planned: ${pl.city} (${pl.status.toLowerCase()})`, pl.note ?? ""] : ["No accreditation on this date"])}
              onMouseLeave={() => setHover(null)} />
          );
        })}
        {arcs && missions.map((m) => {
          const d = path({ type: "LineString", coordinates: [KIGALI, [m.longitude, m.latitude]] }) ?? "";
          const hot = flagged?.has(m.org_code);
          const on = active === m.org_code;
          return <path key={`arc-${m.org_code}`} d={d} fill="none" stroke={hot ? theme.warning : theme.text}
            strokeOpacity={on ? 0.95 : hot ? 0.85 : active ? 0.08 : 0.22} strokeWidth={on || hot ? 1.3 : 0.7}
            className="ridwip-flow" pointerEvents="none" />;
        })}
        {honorary.map((h) => {
          const [x, y] = xy(h.longitude, h.latitude);
          const sup = byCode.get(h.supervising_org_code ?? "");
          return (
            <g key={h.org_code} tabIndex={0} role="button"
              aria-label={`${h.org_name}, supervised by ${sup?.org_name ?? h.supervising_org_code}`}
              onMouseEnter={() => setFocus(h.supervising_org_code)} onFocus={() => setFocus(h.supervising_org_code)}
              onMouseMove={(e) => move(e, h.org_name, [`${h.city}, ${h.country_name}`,
                `Supervised by ${sup?.org_name ?? h.supervising_org_code}`,
                h.opened_on ? `Opened ${h.opened_on}` : "Opening date not published",
                `Evidence: ${h.evidence?.toLowerCase() ?? "-"} (${h.source_code})`, "No DGIE system: reference data only"])}
              onBlur={() => setFocus(null)}>
              <circle cx={x} cy={y} r={7} fill="transparent" />
              <path d={`M${x},${y - 4.6 * zoom} L${x + 4.2 * zoom},${y + 3 * zoom} L${x - 4.2 * zoom},${y + 3 * zoom} Z`} fill={theme.s3} stroke={theme.surface} strokeWidth={1} />
            </g>
          );
        })}
        {[...missions].sort((a, b) => rad(b) - rad(a)).map((m) => {
          const [x, y] = xy(m.longitude, m.latitude);
          const hot = flagged?.has(m.org_code);
          const a = m.activity_12m;
          const perm = m.mission_type === "PERMANENT_MISSION";
          return (
            <g key={m.org_code} tabIndex={0} role="button" style={{ cursor: onSelect ? "pointer" : undefined }}
              aria-label={`${m.org_name}: ${m.countries_served} countries served${hot ? ", flagged by an insight" : ""}`}
              onMouseEnter={() => setFocus(m.org_code)} onFocus={() => setFocus(m.org_code)} onBlur={() => setFocus(null)}
              onClick={() => onSelect?.(selected === m.org_code ? null : m.org_code)}
              onMouseMove={(e) => move(e, m.org_name, [
                `${m.city}, ${m.country_name} · ${m.region_name}`,
                perm ? "Permanent mission (no consular desk)" : `${m.countries_served} countries in its jurisdiction`,
                ...(a ? [`Last 12 months: ${Math.round(a.consular_requests ?? 0).toLocaleString("en-GB")} consular requests, ` +
                         `${Math.round(a.passports_dispatched ?? 0).toLocaleString("en-GB")} passports by bag` +
                         (a.avg_transit_days ? `, ${a.avg_transit_days} days in transit` : "")] : ["No activity in your scope"]),
                ...(m.opened_on ? [`Opened ${m.opened_on}`] : []),
                `Evidence: ${m.evidence?.toLowerCase() ?? "-"} (${m.source_code})`,
              ])}>
              {hot && <circle cx={x} cy={y} r={rad(m) + 6} fill="none" stroke={theme.warning} strokeWidth={1.5} className="ridwip-pulse" />}
              <circle cx={x} cy={y} r={Math.max(8, rad(m) + 3)} fill="transparent" />
              {perm
                ? <rect x={x - 3.5} y={y - 3.5} width={7} height={7} transform={`rotate(45 ${x} ${y})`} fill={theme.surface} stroke={theme.text} strokeWidth={1.5} />
                : <circle cx={x} cy={y} r={rad(m)} fill={theme.text} fillOpacity={active && active !== m.org_code ? 0.5 : 0.95}
                    stroke={active === m.org_code ? theme.s2 : theme.surface} strokeWidth={active === m.org_code ? 2.5 : 1.5} />}
            </g>
          );
        })}
        {view !== "world" && (
          <g pointerEvents="none">
            {missions.map((m) => {
              const [x, y] = xy(m.longitude, m.latitude);
              return <text key={`l-${m.org_code}`} x={x + rad(m) + 3} y={y + 3.5} fontSize={10} fill={theme.text}
                stroke={theme.surface} strokeWidth={3} paintOrder="stroke">{m.city}</text>;
            })}
          </g>
        )}
        <g pointerEvents="none">
          <circle cx={kx} cy={ky} r={10} fill="none" stroke={theme.s2} strokeWidth={1.5} className="ridwip-pulse" />
          <circle cx={kx} cy={ky} r={4.5} fill={theme.s2} stroke={theme.surface} strokeWidth={2} />
          <text x={kx - 9} y={ky + 15} textAnchor="end" fontSize={12} fontWeight={700} fill={theme.text}
            stroke={theme.surface} strokeWidth={4} paintOrder="stroke">Kigali</text>
        </g>
      </svg>
      {hover && (
        <div className="pointer-events-none absolute z-10 max-w-[19rem] rounded-md px-2.5 py-1.5 text-xs shadow-lg"
          style={{ left: Math.min(hover.x + 14, (wrap.current?.clientWidth ?? 600) - 300), top: hover.y + 14,
                   background: theme.panel, border: `1px solid ${theme.line}`, color: theme.text }}>
          <div className="font-semibold">{hover.title}</div>
          {hover.lines.filter(Boolean).map((l, i) => <div key={i} style={{ color: i === 0 ? theme.text : theme.muted }}>{l}</div>)}
        </div>
      )}
      {!geo && <div className="absolute inset-0 grid place-items-center text-xs" style={{ color: theme.muted }}>Loading map…</div>}
    </div>
  );
}

export function WorldLegend({ theme = MAP_DARK, data }: { theme?: MapTheme; data: WorldData | null }) {
  const s = data?.summary;
  const item = (sw: React.ReactNode, label: string) => (
    <span className="inline-flex items-center gap-1.5"><svg width="16" height="12" aria-hidden>{sw}</svg>{label}</span>
  );
  return (
    <div className="flex flex-wrap items-center gap-x-4 gap-y-1 text-[11px]" style={{ color: theme.muted }}>
      {item(<rect x="1" y="1" width="14" height="10" rx="2" fill={theme.s1} fillOpacity={0.9} />, `Host country of a mission (${s?.countries_resident ?? "-"})`)}
      {item(<rect x="1" y="1" width="14" height="10" rx="2" fill={theme.s1} fillOpacity={0.38} />, `Served by concurrent accreditation (${s?.countries_concurrent ?? "-"})`)}
      {item(<circle cx="8" cy="6" r="4.5" fill={theme.text} />, `Embassy / high commission / consulate-general (${s ? s.embassies + s.consulates_general : "-"})`)}
      {item(<rect x="4.5" y="2.5" width="7" height="7" transform="rotate(45 8 6)" fill={theme.surface} stroke={theme.text} strokeWidth="1.5" />, `Permanent mission (${s?.permanent_missions ?? "-"})`)}
      {item(<path d="M8,1.5 L12.5,10 L3.5,10 Z" fill={theme.s3} />, `Honorary consulate (${s?.honorary_consulates ?? "-"})`)}
      {item(<rect x="1" y="1" width="14" height="10" rx="2" fill="none" stroke={theme.warning} strokeDasharray="2 1.5" />, "Planned mission")}
      {item(<circle cx="8" cy="6" r="4" fill={theme.s2} />, "Kigali (HQ)")}
    </div>
  );
}

/** Key dates in the overseas network's history (each one is an SCD2 version in the warehouse). */
export const MILESTONES = [
  { on: "2024-06-30", label: "Mid-2024" },
  { on: "2025-03-17", label: "Brussels closes" },
  { on: "2025-03-20", label: "Luxembourg opens" },
  { on: "2026-04-01", label: "Kobe honorary consulate" },
  { on: "2026-10-02", label: "Madrid opens" },
];

export function useWorldMap(on: string | null, enabled = true) {
  const [data, setData] = useState<WorldData | null>(null);
  const [error, setError] = useState<string | null>(null);
  useEffect(() => {
    if (!enabled) return;
    let live = true;
    api<WorldData>(`/network/world-map${on ? `?on=${on}` : ""}`).then((d) => { if (live) { setData(d); setError(null); } })
      .catch((e) => live && setError(String(e.message ?? e)));
    return () => { live = false; };
  }, [on, enabled]);
  return { data, error };
}

/** "As at" control: replay the network's history (time travel over effective-dated reference data). */
export function AsAt({ on, setOn, theme = MAP_DARK }: { on: string | null; setOn: (v: string | null) => void; theme?: MapTheme }) {
  const btn = (active: boolean) => ({
    background: active ? theme.s1 : "transparent", color: active ? "#fff" : theme.muted, border: `1px solid ${active ? theme.s1 : theme.line}`,
  });
  return (
    <div className="flex flex-wrap items-center gap-1.5 text-[11px]" role="group" aria-label="Show the network as at a date">
      <span style={{ color: theme.muted }}>As at</span>
      {MILESTONES.map((m) => (
        <button key={m.on} onClick={() => setOn(m.on)} className="rounded px-2 py-0.5" style={btn(on === m.on)}
          title={m.on} aria-pressed={on === m.on}>{m.label}</button>
      ))}
      <button onClick={() => setOn(null)} className="rounded px-2 py-0.5" style={btn(on === null)} aria-pressed={on === null}>Today</button>
    </div>
  );
}

/** Table view of the same data (accessibility: the map is never the only way in). */
export function WorldTable({ data, theme = MAP_DARK }: { data: WorldData | null; theme?: MapTheme }) {
  if (!data) return null;
  const pts = data.points.filter((p) => p.open_on_date);
  const src = new Map(data.sources.map((s) => [s.source_code, s]));
  return (
    <details className="mt-2 text-xs" style={{ color: theme.muted }}>
      <summary className="cursor-pointer select-none">Table view and sources ({pts.length} offices abroad, {data.sources.length} sources)</summary>
      <div className="mt-2 max-h-72 overflow-auto">
        <table className="w-full text-left">
          <thead><tr style={{ color: theme.text }}>
            <th className="py-1 pr-2">Office</th><th className="pr-2">Type</th><th className="pr-2">Country</th>
            <th className="pr-2 text-right">Countries served</th><th className="pr-2">Opened</th><th>Source</th></tr></thead>
          <tbody>
            {pts.map((p) => (
              <tr key={p.org_code} style={{ borderTop: `1px solid ${theme.line}` }}>
                <td className="py-1 pr-2" style={{ color: theme.text }}>{p.org_name}</td>
                <td className="pr-2">{(p.mission_type ?? p.org_type).replaceAll("_", " ").toLowerCase()}</td>
                <td className="pr-2">{p.country_name}</td>
                <td className="pr-2 text-right tabular">{p.org_type === "HONORARY_CONSULATE" ? "-" : p.countries_served}</td>
                <td className="pr-2 tabular">{p.opened_on ?? "-"}</td>
                <td>{p.source_code ? <a className="underline" href={src.get(p.source_code)?.url} target="_blank" rel="noreferrer">{p.source_code}</a> : "-"}
                  {p.evidence ? ` (${p.evidence.toLowerCase()})` : ""}</td>
              </tr>
            ))}
          </tbody>
        </table>
        <ul className="mt-3 space-y-0.5">
          {data.sources.map((s) => (
            <li key={s.source_code}><span style={{ color: theme.text }}>{s.source_code}</span> · {s.publisher}, “{s.title}” ·{" "}
              <a className="underline" href={s.url} target="_blank" rel="noreferrer">link</a> · {s.evidence.toLowerCase()}, retrieved {s.retrieved_on}</li>
          ))}
        </ul>
        <p className="mt-2">{data.note}</p>
      </div>
    </details>
  );
}

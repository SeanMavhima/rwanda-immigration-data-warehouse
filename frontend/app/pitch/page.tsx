"use client";
import Link from "next/link";
import { ReactNode, useCallback, useEffect, useState } from "react";
import { useApi } from "@/components/ui";
import {
  compact, CountUp, DARK, Insight, InsightCard, n0, n1, Overview, useSession,
} from "@/components/wow";
import { AsAt, useWorldMap, WorldLegend, WorldMap } from "@/components/world-map";

type CubeRow = Record<string, number | string | null> & { node_code: string; node_name: string };
type Cube = { level: string; next_level: string | null; rows: CubeRow[]; label: string };

function Slide({ kicker, title, children, sub }: { kicker: string; title: ReactNode; sub?: ReactNode; children?: ReactNode }) {
  return (
    <section className="ridwip-rise mx-auto flex h-full w-full max-w-7xl flex-col justify-center px-10">
      <div className="text-xs font-semibold uppercase tracking-[0.3em]" style={{ color: DARK.s1 }}>{kicker}</div>
      <h1 className="mt-3 text-4xl font-semibold leading-tight md:text-5xl" style={{ color: DARK.text }}>{title}</h1>
      {sub && <p className="mt-4 max-w-3xl text-lg leading-relaxed" style={{ color: DARK.muted }}>{sub}</p>}
      {children && <div className="mt-8">{children}</div>}
    </section>
  );
}

function Big({ value, label, format = n0, color = DARK.text }: { value: number | null | undefined; label: string; format?: (v: number) => string; color?: string }) {
  return (
    <div>
      <div className="text-5xl font-semibold" style={{ color }}><CountUp value={value ?? null} format={format} duration={1600} /></div>
      <div className="mt-1 text-xs uppercase tracking-[0.18em]" style={{ color: DARK.muted }}>{label}</div>
    </div>
  );
}

const LAYERS = [
  { name: "Bronze", note: "raw, append-only, replayable" },
  { name: "Silver", note: "cleaned, integrated, tokenised" },
  { name: "Gold", note: "conformed star schemas" },
  { name: "Marts + cube", note: "aggregated, suppressed" },
  { name: "Semantic", note: "one definition per metric" },
];
const SOURCES = ["Visa", "e-Passport", "Permits", "Citizenship", "Border crossings", "Mission consular cases", "Diplomatic bag",
  "Office queues", "Payments & flight data"];

function DrillDemo() {
  const [path, setPath] = useState<{ level: string; parent: string | null; label: string }[]>([{ level: "NETWORK", parent: null, label: "Rwanda" }]);
  const here = path[path.length - 1];
  const q = new URLSearchParams({ level: here.level, measure: "tickets", ...(here.parent ? { parent: here.parent } : {}) });
  const cube = useApi<Cube>(`/network/cube?${q}`);
  // The unresolved-code bucket ("Unknown") is left out of the live demo; it is counted on the Trust slide.
  const rows = (cube.data?.rows ?? []).filter((r) => r.node_code !== "UNK" && (Number(r.tickets ?? 0) > 0 || Number(r.received ?? 0) > 0)).slice(0, 8);
  const max = Math.max(1, ...rows.map((r) => Number(r.tickets ?? 0)));
  return (
    <div className="rounded-xl p-5" style={{ background: DARK.panel, border: `1px solid ${DARK.line}` }}>
      <div className="mb-3 flex flex-wrap items-center gap-1 text-sm" style={{ color: DARK.muted }}>
        {path.map((p, i) => (
          <span key={i}>{i > 0 && " › "}
            {i < path.length - 1 ? <button className="underline" style={{ color: DARK.s1 }} onClick={() => setPath(path.slice(0, i + 1))}>{p.label}</button>
              : <b style={{ color: DARK.text }}>{p.label}</b>}</span>
        ))}
        <span className="ml-auto text-xs">Office visits, last 12 months · {cube.data?.next_level ? "click a bar to drill down" : "office level"}</span>
      </div>
      <div className="space-y-1.5">
        {rows.map((r) => (
          <button key={r.node_code} className="group flex w-full items-center gap-3 text-left text-sm" disabled={!cube.data?.next_level}
            onClick={() => cube.data?.next_level && setPath([...path, { level: cube.data.next_level, parent: r.node_code, label: r.node_name }])}>
            <span className="w-64 shrink-0 truncate" style={{ color: DARK.text }}>{r.node_name}</span>
            <span className="relative h-5 flex-1 rounded-r">
              <span className="absolute inset-y-0 left-0 rounded-r transition-all duration-700 group-hover:opacity-90"
                style={{ width: `${(Number(r.tickets ?? 0) / max) * 100}%`, background: DARK.s1 }} />
            </span>
            <span className="w-20 shrink-0 text-right tabular" style={{ color: DARK.text }}>{n0(Number(r.tickets ?? 0))}</span>
            <span className="w-28 shrink-0 text-right text-xs tabular" style={{ color: DARK.muted }}>
              {r.avg_wait_minutes != null ? `${n1(Number(r.avg_wait_minutes))} min wait` : ""}</span>
          </button>
        ))}
        {!rows.length && <p className="text-sm" style={{ color: DARK.muted }}>{cube.loading ? "Loading..." : "No data at this level in your scope."}</p>}
      </div>
    </div>
  );
}

export default function Pitch() {
  const { ok, scope } = useSession();
  const ov = useApi<Overview>(ok ? "/insights/overview" : null);
  const ins = useApi<{ insights: Insight[] }>(ok ? "/insights?limit=6" : null);
  const [asAt, setAsAt] = useState<string | null>(null);
  const wm = useWorldMap(asAt, !!ok);
  const ovs = useApi<{ rows: { org_code: string; consular_requests: number | null }[] }>(ok ? "/network/offices?network=NET-OVS" : null);
  const [i, setI] = useState(0);
  const o = ov.data;
  const insights = ins.data?.insights ?? [];
  const flagged = new Set(insights.filter((x) => x.severity === "warning" || x.severity === "critical").map((x) => x.org_code).filter(Boolean) as string[]);

  const slides: ReactNode[] = [
    <Slide key="t" kicker="RIDWIP · Rwanda Immigration Data Warehouse & Intelligence Platform"
      title={<>One warehouse for every border, office<br />and embassy of Rwanda.</>}
      sub="From the Gatuna border post to the High Commission in London: a single, trusted, privacy-preserving view of how immigration services perform, built as an enterprise data warehouse.">
      <div className="grid grid-cols-2 gap-8 md:grid-cols-4">
        <Big value={o?.network.service_points} label="Service points" />
        <Big value={o?.network.missions} label="Missions abroad" />
        <Big value={o?.network.countries_served} label="Countries served" />
        <Big value={o?.headline.border_movements} label="Border movements / year" format={compact} />
      </div>
    </Slide>,
    <Slide key="p" kicker="The problem" title={<>{o?.platform.sources ?? 9} systems. {o?.network.currencies ?? 43} currencies. {o?.network.time_zones ?? 50} time zones.<br />No single view.</>}
      sub="Visa, passport, permit, citizenship and border systems, consular case files at missions, the diplomatic bag and office queues are separate systems. Each speaks its own codes, clock and currency, so a director cannot see the whole network at once.">
      <div className="grid items-center gap-6 md:grid-cols-[1fr_auto_1.4fr]">
        <div className="grid grid-cols-2 gap-2">
          {SOURCES.map((s) => <div key={s} className="rounded-md px-3 py-2 text-sm" style={{ background: DARK.panel, border: `1px solid ${DARK.line}`, color: DARK.text }}>{s}</div>)}
        </div>
        <svg width="90" height="160" aria-hidden><path d="M0,80 C40,80 50,80 90,80" stroke={DARK.s1} strokeWidth="3" fill="none" className="ridwip-flow" />
          <path d="M0,20 C50,20 40,80 90,80 M0,140 C50,140 40,80 90,80" stroke={DARK.s1} strokeWidth="2" fill="none" opacity="0.6" className="ridwip-flow" /></svg>
        <div className="space-y-2">
          {LAYERS.map((l, k) => (
            <div key={l.name} className="ridwip-rise flex items-center gap-3 rounded-md px-4 py-2.5" style={{ background: DARK.panel, border: `1px solid ${DARK.line}`, animationDelay: `${k * 150}ms` }}>
              <span className="w-32 font-semibold" style={{ color: DARK.text }}>{l.name}</span><span className="text-sm" style={{ color: DARK.muted }}>{l.note}</span>
            </div>))}
        </div>
      </div>
    </Slide>,
    <Slide key="n" kicker="Rwanda in the world, from public sources" title={<>{wm.data?.summary.resident_missions ?? 50} missions, {wm.data?.summary.honorary_consulates ?? 11} honorary consulates, {wm.data?.summary.countries_served ?? 146} countries.</>}
      sub="Every embassy, high commission and honorary consulate is in the warehouse, each citing its public source. Which mission serves which country is versioned over time: press a date to replay the closure of Brussels and the opening of Luxembourg and Madrid.">
      <div className="mb-2 flex flex-wrap items-center justify-between gap-2"><AsAt on={asAt} setOn={setAsAt} /><WorldLegend data={wm.data} /></div>
      <WorldMap data={wm.data} flagged={flagged} height={430} />
    </Slide>,
    <Slide key="d" kicker="Live: drill down" title="From the whole country to one counter, in two clicks."
      sub="An OLAP cube puts applications, office visits, consular services, the diplomatic bag and border movements side by side. Try it: click a network, then a province.">
      <DrillDemo />
    </Slide>,
    <Slide key="i" kicker="Live: automatic insights" title="The warehouse tells you where to look."
      sub="Explainable statistics run on the aggregates: anomalies against a 12-month baseline, year-on-year trends, queue, backlog and diplomatic-bag outliers. Every insight shows its evidence. No AI service, no personal data.">
      <div className="grid gap-3 md:grid-cols-3">{insights.slice(0, 6).map((x) => <InsightCard key={x.id} i={x} />)}</div>
    </Slide>,
    <Slide key="q" kicker="Trust" title="Numbers a minister can sign."
      sub="Every load is reconciled from the source system, through Bronze, Silver and quarantine, to Gold. Data-quality rules gate the dashboards: a failing error-level rule stops publication. Every figure has lineage back to its source.">
      <div className="grid grid-cols-2 gap-8 md:grid-cols-4">
        <Big value={o?.platform.quality?.score ?? null} label="Data quality score" format={(v) => `${v.toFixed(1)}%`} color={DARK.good} />
        <Big value={o?.platform.quality?.entities_reconciled ?? null} label={`of ${o?.platform.quality?.entities ?? "-"} sources reconciled`} color={DARK.good} />
        <Big value={o?.platform.dq_rules ?? null} label="Automated quality rules" />
        <Big value={o?.platform.lineage_edges ?? null} label="Lineage links" />
      </div>
    </Slide>,
    <Slide key="s" kicker="Privacy & security by design" title="Designed around Rwanda's data-protection law from day one."
      sub="Law N° 058/2021 on personal data shaped the design. Names and document numbers never leave the raw layer: they are tokenised. Dashboards show aggregates, and cells below 10 are suppressed. Access follows the organisation chart: an analyst for Europe sees only European missions, and never the national totals.">
      <div className="grid gap-3 md:grid-cols-4">
        {[["Tokenised identities", "HMAC tokens replace names and IDs after Bronze"], ["Hierarchy-aware row security", "Scope any node: a post, a province, a continent"],
          ["MFA + 8 roles + audit chain", "Tamper-evident, hash-chained audit trail"], ["In-country, no AI cloud", "No external services; data residency by design"]].map(([t, d]) => (
          <div key={t} className="rounded-lg p-4" style={{ background: DARK.panel, border: `1px solid ${DARK.line}` }}>
            <div className="font-semibold" style={{ color: DARK.text }}>✓ {t}</div><div className="mt-1 text-sm" style={{ color: DARK.muted }}>{d}</div></div>))}
      </div>
      <p className="mt-4 text-sm" style={{ color: DARK.muted }}>You are presenting with scope <b style={{ color: DARK.text }}>{scope.join(", ")}</b>. Every number on these slides was computed under it.</p>
    </Slide>,
    <Slide key="e" kicker="What it enables" title="Better service for every traveller and every Rwandan abroad."
      sub="Staff counters before the queue forms. Spot a slow diplomatic bag before the diaspora complains. Clear backlogs against the service charter. Plan Bugesera's opening from real demand.">
      <div className="grid gap-3 md:grid-cols-3">
        {[["Today (prototype)", "Medallion warehouse, 10 fact tables and 3 bridges, OLAP cube, 23 quality rules, insight engine, 145 automated tests. Synthetic data only."],
          ["Next (pilot)", "Connect real sources under data-sharing agreements: change data capture at border posts, consular systems at three pilot missions."],
          ["Then (national)", "Every office and mission, demand forecasting per post, and open statistics for NISR."]].map(([t, d], k) => (
          <div key={t} className="rounded-lg p-4" style={{ background: DARK.panel, border: `1px solid ${k === 0 ? DARK.s1 : DARK.line}` }}>
            <div className="font-semibold" style={{ color: DARK.text }}>{t}</div><div className="mt-1 text-sm" style={{ color: DARK.muted }}>{d}</div></div>))}
      </div>
      <div className="mt-6 flex gap-3">
        <Link href="/command" className="rounded-md px-4 py-2 font-semibold text-white" style={{ background: DARK.s1 }}>Open the Command Centre</Link>
        <Link href="/cube" className="rounded-md px-4 py-2" style={{ border: `1px solid ${DARK.line}`, color: DARK.text }}>Explore the cube</Link>
      </div>
    </Slide>,
  ];

  const go = useCallback((d: number) => setI((x) => Math.max(0, Math.min(slides.length - 1, x + d))), [slides.length]);
  useEffect(() => {
    const k = (e: KeyboardEvent) => {
      if (["ArrowRight", "PageDown", " "].includes(e.key)) { e.preventDefault(); go(1); }
      if (["ArrowLeft", "PageUp"].includes(e.key)) { e.preventDefault(); go(-1); }
      if (e.key === "f") document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen?.();
    };
    window.addEventListener("keydown", k);
    return () => window.removeEventListener("keydown", k);
  }, [go]);

  return (
    <div className="flex h-screen flex-col overflow-hidden" style={{ background: `radial-gradient(1100px 600px at 70% -10%, #16305a 0%, ${DARK.surface} 55%)` }}>
      <div className="h-1" style={{ background: DARK.line }}>
        <div className="h-1 transition-all duration-500" style={{ width: `${((i + 1) / slides.length) * 100}%`, background: DARK.s1 }} />
      </div>
      <div className="min-h-0 flex-1 overflow-auto py-8" key={i}>{slides[i]}</div>
      <footer className="flex items-center gap-3 border-t px-6 py-2 text-xs" style={{ borderColor: DARK.line, color: DARK.muted }}>
        <span>Prototype · synthetic data · not an official DGIE system</span>
        <span className="ml-auto tabular">{i + 1} / {slides.length}</span>
        <button onClick={() => go(-1)} className="rounded px-2 py-1" style={{ border: `1px solid ${DARK.line}`, color: DARK.text }} aria-label="Previous slide">←</button>
        <button onClick={() => go(1)} className="rounded px-2 py-1" style={{ border: `1px solid ${DARK.line}`, color: DARK.text }} aria-label="Next slide">→</button>
        <button onClick={() => (document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen?.())}
          className="rounded px-2 py-1" style={{ border: `1px solid ${DARK.line}`, color: DARK.text }}>⛶ Full screen (F)</button>
        <Link href="/command" className="rounded px-2 py-1" style={{ border: `1px solid ${DARK.line}`, color: DARK.text }}>Exit</Link>
      </footer>
    </div>
  );
}

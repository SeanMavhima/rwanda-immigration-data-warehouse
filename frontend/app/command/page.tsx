"use client";
import Link from "next/link";
import { useEffect, useMemo, useState } from "react";
import { useApi } from "@/components/ui";
import {
  compact, CountUp, DARK, DarkMap, DirRow, Dot, Insight, InsightCard, n0, n1, Overview, Panel, RWANDA, Sparkline, usd,
  useSession,
} from "@/components/wow";
import { AsAt, useWorldMap, WorldLegend, WorldMap, WorldTable } from "@/components/world-map";

type OfficeRow = { org_code: string; tickets: number | null; entries: number | null; consular_requests: number | null };

function KigaliClock() {
  const [now, setNow] = useState<Date | null>(null);
  useEffect(() => { setNow(new Date()); const t = setInterval(() => setNow(new Date()), 1000); return () => clearInterval(t); }, []);
  if (!now) return null;
  return <span className="tabular">{now.toLocaleTimeString("en-GB", { timeZone: "Africa/Kigali" })} Kigali</span>;
}

const TILES: { key: string; label: string; series: string; format: (v: number) => string; color: string; goodWhenUp: boolean }[] = [
  { key: "applications", label: "Applications", series: "applications", format: n0, color: DARK.s1, goodWhenUp: true },
  { key: "office_visits", label: "Office visits", series: "office_visits", format: n0, color: DARK.s1, goodWhenUp: true },
  { key: "consular_requests", label: "Diaspora services abroad", series: "consular_requests", format: n0, color: DARK.s1, goodWhenUp: true },
  { key: "border_movements", label: "Border movements", series: "border_movements", format: compact, color: DARK.s1, goodWhenUp: true },
  { key: "avg_wait_minutes", label: "Average wait (min)", series: "", format: n1, color: DARK.s1, goodWhenUp: false },
  { key: "fees_usd", label: "Fees collected", series: "", format: usd, color: DARK.s1, goodWhenUp: true },
];

export default function CommandCentre() {
  const { ok, scope } = useSession();
  const ov = useApi<Overview>(ok ? "/insights/overview" : null);
  const ins = useApi<{ as_of: string; insights: Insight[] }>(ok ? "/insights?limit=12" : null);
  const dir = useApi<DirRow[]>(ok ? "/network/directory" : null);
  const [asAt, setAsAt] = useState<string | null>(null);
  const wm = useWorldMap(asAt, !!ok);
  const dom = useApi<{ rows: OfficeRow[] }>(ok ? "/network/offices?network=NET-DOM" : null);
  const brd = useApi<{ rows: OfficeRow[] }>(ok ? "/network/offices?network=NET-BRD" : null);

  const insights = ins.data?.insights ?? [];
  // Only findings that need attention ring a service point on the maps.
  const flagged = useMemo(() => new Set(insights.filter((i) => i.severity === "warning" || i.severity === "critical")
    .map((i) => i.org_code).filter(Boolean) as string[]), [insights]);
  const isFlagged = (d: DirRow) => flagged.has(d.org_code) || flagged.has(d.region_code);
  const val = (rows: OfficeRow[] | undefined, code: string, k: keyof OfficeRow) => Number(rows?.find((r) => r.org_code === code)?.[k] ?? 0);

  const home: Dot[] = (dir.data ?? []).filter((d) => !d.is_overseas && d.latitude != null && ["NET-DOM", "NET-BRD", "HQ"].includes(d.network_code))
    .map((d) => {
      const post = d.org_type === "BORDER_POST";
      return { code: d.org_code, name: d.org_name, lat: d.latitude!, lon: d.longitude!, flagged: isFlagged(d),
        color: post ? DARK.s2 : d.org_type === "HQ" ? DARK.s3 : DARK.s1,
        value: post ? val(brd.data?.rows, d.org_code, "entries") / 12 : val(dom.data?.rows, d.org_code, "tickets"),
        sub: post ? "Entry point · entries ÷ 12 for scale" : d.region_name };
    });

  const o = ov.data;
  const series = (k: string) => (o?.series ?? []).slice(-13).map((r) => ({ x: String(r.month), y: Number(r[k] ?? 0) }));
  const asOf = o?.as_of ? new Date(o.as_of + "T00:00:00").toLocaleDateString("en-GB", { month: "long", year: "numeric" }) : "";

  return (
    <div className="min-h-screen" style={{ background: `radial-gradient(1200px 600px at 60% -10%, #16305a 0%, ${DARK.surface} 55%)`, color: DARK.text }}>
      <header className="flex flex-wrap items-center gap-x-6 gap-y-2 border-b px-6 py-3" style={{ borderColor: DARK.line }}>
        <div>
          <div className="text-[10px] font-semibold uppercase tracking-[0.3em]" style={{ color: DARK.s1 }}>RIDWIP</div>
          <div className="text-lg font-semibold">National Immigration Command Centre</div>
        </div>
        <div className="flex items-center gap-2 text-xs" style={{ color: DARK.muted }}>
          <span className="relative flex h-2 w-2"><span className="ridwip-pulse absolute inline-flex h-full w-full rounded-full" style={{ background: DARK.good }} />
            <span className="relative inline-flex h-2 w-2 rounded-full" style={{ background: DARK.good }} /></span>
          Warehouse live · data to {asOf} · <KigaliClock />
        </div>
        <div className="ml-auto flex items-center gap-2 text-xs">
          <span className="rounded px-2 py-1" style={{ background: "#3a2a07", color: DARK.warning }}>Prototype · synthetic data</span>
          <span className="rounded px-2 py-1" style={{ background: DARK.panel, color: DARK.muted }}>Scope: {scope.join(", ") || "-"}</span>
          <Link href="/pitch" className="rounded-md px-3 py-1.5 font-semibold text-white" style={{ background: DARK.s1 }}>▶ Present</Link>
          <Link href="/dashboard" className="rounded-md px-3 py-1.5" style={{ border: `1px solid ${DARK.line}`, color: DARK.text }}>Console</Link>
        </div>
      </header>

      <main className="space-y-4 p-6">
        <div className="grid grid-cols-2 gap-3 md:grid-cols-3 xl:grid-cols-6">
          {TILES.map((t, idx) => {
            const v = o?.headline?.[t.key] ?? null, dl = o?.delta_pct?.[t.key] ?? null;
            const good = dl == null ? null : (dl >= 0) === t.goodWhenUp;
            return (
              <div key={t.key} className="ridwip-rise rounded-xl p-4" style={{ background: DARK.panel, border: `1px solid ${DARK.line}`, animationDelay: `${idx * 70}ms` }}>
                <div className="text-[11px] uppercase tracking-wider" style={{ color: DARK.muted }}>{t.label}</div>
                <div className="mt-1 text-3xl font-semibold"><CountUp value={v} format={t.format} /></div>
                <div className="mt-0.5 text-xs" style={{ color: good == null ? DARK.muted : good ? DARK.good : DARK.serious }}>
                  {dl == null ? "last 12 months" : <>{dl >= 0 ? "▲" : "▼"} {dl > 0 ? "+" : ""}{dl.toFixed(1)}% vs prior year{good ? "" : " (worse)"}</>}
                </div>
                {t.series && <div className="mt-2"><Sparkline points={series(t.series)} label={t.label} format={t.format} /></div>}
              </div>
            );
          })}
        </div>

        <div className="grid gap-4 xl:grid-cols-12">
          <Panel title={`Rwanda in the world · ${wm.data?.summary.resident_missions ?? "-"} missions, ${wm.data?.summary.honorary_consulates ?? "-"} honorary consulates, ${wm.data?.summary.countries_served ?? "-"} countries served`}
            className="xl:col-span-8" right={<AsAt on={asAt} setOn={setAsAt} />}>
            <WorldMap data={wm.data} flagged={flagged} />
            <div className="mt-2 flex flex-wrap items-center justify-between gap-2">
              <WorldLegend data={wm.data} />
              <span className="text-[11px]" style={{ color: DARK.muted }}>Great-circle routes: passports printed in Kigali travel by diplomatic bag · dot size = consular requests (12 months) · <span style={{ color: DARK.warning }}>◯</span> flagged by an insight</span>
            </div>
            <WorldTable data={wm.data} />
          </Panel>
          <div className="space-y-4 xl:col-span-4">
            <Panel title="The network">
              <div className="grid grid-cols-2 gap-3">
                {([["Service points", o?.network.service_points], ["District offices", o?.network.district_offices],
                   ["Entry points", o?.network.entry_points], ["Missions abroad", o?.network.missions],
                   ["Countries served", o?.network.countries_served], ["Time zones", o?.network.time_zones]] as [string, number | undefined][]).map(([l, v]) => (
                  <div key={l}><div className="text-2xl font-semibold"><CountUp value={v ?? null} format={n0} /></div>
                    <div className="text-[11px] uppercase tracking-wider" style={{ color: DARK.muted }}>{l}</div></div>
                ))}
              </div>
            </Panel>
            <Panel title="Trust in the numbers">
              {o?.platform.quality ? (
                <div className="grid grid-cols-2 gap-3">
                  <div><div className="text-2xl font-semibold" style={{ color: DARK.good }}><CountUp value={o.platform.quality.score} format={(v) => `${v.toFixed(1)}%`} /></div>
                    <div className="text-[11px] uppercase tracking-wider" style={{ color: DARK.muted }}>Data quality ({o.platform.quality.rules_passed}/{o.platform.quality.rules} rules)</div></div>
                  <div><div className="text-2xl font-semibold" style={{ color: DARK.good }}>✓ {o.platform.quality.entities_reconciled}/{o.platform.quality.entities}</div>
                    <div className="text-[11px] uppercase tracking-wider" style={{ color: DARK.muted }}>Sources reconciled</div></div>
                  <div><div className="text-2xl font-semibold"><CountUp value={o.platform.gold_rows} format={compact} /></div>
                    <div className="text-[11px] uppercase tracking-wider" style={{ color: DARK.muted }}>Fact rows in Gold</div></div>
                  <div><div className="text-2xl font-semibold">{o.platform.last_run ? `${o.platform.last_run.seconds}s` : "-"}</div>
                    <div className="text-[11px] uppercase tracking-wider" style={{ color: DARK.muted }}>Last full pipeline run</div></div>
                </div>
              ) : <p className="text-xs" style={{ color: DARK.muted }}>Quality metadata is not visible to your role.</p>}
            </Panel>
          </div>
        </div>

        <div className="grid gap-4 xl:grid-cols-12">
          <Panel title={`What the warehouse noticed · ${insights.length} insights`} className="xl:col-span-8"
            right={<span className="text-[11px]" style={{ color: DARK.muted }}>Explainable statistics on aggregates · no AI service · no personal data</span>}>
            <div className="grid gap-3 md:grid-cols-2 xl:grid-cols-3">
              {insights.slice(0, 6).map((i, k) => <div key={i.id} className="ridwip-rise" style={{ animationDelay: `${k * 90}ms` }}><InsightCard i={i} /></div>)}
            </div>
            {!insights.length && <p className="text-sm" style={{ color: DARK.muted }}>{ins.loading ? "Analysing..." : "No unusual signals in your scope."}</p>}
          </Panel>
          <Panel title="Rwanda · offices and entry points" className="xl:col-span-4">
            <DarkMap dots={home} frame={RWANDA} unit="visits / entries" format={n0} />
            <div className="mt-2 flex flex-wrap gap-x-4 gap-y-1 text-[11px]" style={{ color: DARK.muted }}>
              {[["Offices (visits)", DARK.s1], ["Entry points (entries)", DARK.s2], ["HQ", DARK.s3]].map(([l, c]) => (
                <span key={l} className="inline-flex items-center gap-1.5"><span className="h-2.5 w-2.5 rounded-full" style={{ background: c }} />{l}</span>))}
            </div>
          </Panel>
        </div>
      </main>

      {insights.length > 0 && (
        <footer className="overflow-hidden whitespace-nowrap border-t py-2 text-xs" style={{ borderColor: DARK.line, color: DARK.muted }} aria-hidden>
          <div className="ridwip-ticker">
            {[...insights, ...insights].map((i, k) => <span key={k} className="mx-6"><b style={{ color: DARK.text }}>●</b> {i.title}</span>)}
          </div>
        </footer>
      )}
    </div>
  );
}

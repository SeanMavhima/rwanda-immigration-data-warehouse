"use client";
import { useMemo, useState } from "react";
import { Heatmap, LineChart, Series } from "@/components/charts";
import { Legend, MapPoint, NetworkMap, RWANDA_FRAME } from "@/components/network-map";
import { AsAt, MAP_LIGHT, useWorldMap, WorldLegend, WorldMap, WorldTable } from "@/components/world-map";
import { Card, DataTable, input, Kpi, Loading, PageHeader, useApi } from "@/components/ui";
import { fmt } from "@/lib/api";

type Dir = {
  org_code: string; org_name: string; org_type: string; network_code: string; network_name: string; region_code: string;
  region_name: string; country_name: string | null; city: string | null; latitude: number | null; longitude: number | null;
  timezone: string | null; currency: string | null; mission_type: string | null; closed_on: string | null; is_active: boolean;
  is_overseas: boolean; services: string[] | null; countries_served: number; post_type: string | null;
  operational_status: string | null; is_one_stop: boolean | null;
};
type Row = Record<string, number | string | null> & { org_code: string; org_name: string; org_type: string; network_code: string; region_code: string };
type Detail = {
  office: Dir; trend: (Row & { month_start: string })[]; services: (Row & { service_code: string })[];
  hourly_load: { day_of_week: number; hour_of_day: number; value: number }[];
  dispatch: { month_start: string; dispatched: number; received: number; collected: number; avg_transit_days: number | null;
              avg_dwell_days: number | null; awaiting_collection: number }[];
  accreditation: { country_iso3: string; country_name: string; is_resident: boolean; basis: string }[];
};

const TABS = [
  { code: "NET-DOM", label: "Domestic offices", measure: "tickets" },
  { code: "NET-BRD", label: "Border network", measure: "entries" },
  { code: "NET-OVS", label: "Missions abroad", measure: "consular_requests" },
] as const;
const MEASURE_OPTIONS: Record<string, { key: string; label: string; unit: string; f: (v: unknown) => string }[]> = {
  "NET-DOM": [
    { key: "tickets", label: "Office visits", unit: "visits", f: fmt.int },
    { key: "received", label: "Applications received", unit: "applications", f: fmt.int },
    { key: "avg_wait_minutes", label: "Average wait", unit: "min", f: (v) => fmt.num(v, 1) },
    { key: "no_show_rate", label: "No-show rate", unit: "%", f: fmt.pct },
  ],
  "NET-BRD": [
    { key: "entries", label: "Entries", unit: "entries", f: fmt.int },
    { key: "exits", label: "Exits", unit: "exits", f: fmt.int },
    { key: "tickets", label: "Desk visits (visa on arrival, passes)", unit: "visits", f: fmt.int },
  ],
  "NET-OVS": [
    { key: "consular_requests", label: "Consular requests", unit: "requests", f: fmt.int },
    { key: "received", label: "Passport applications enrolled", unit: "applications", f: fmt.int },
    { key: "passports_collected", label: "Passports collected", unit: "passports", f: fmt.int },
    { key: "avg_transit_days", label: "Average pouch transit", unit: "days", f: (v) => fmt.num(v, 1) },
    { key: "consular_fees_usd", label: "Consular fees (USD)", unit: "USD", f: fmt.usd },
  ],
};
const TYPE_LABEL: Record<string, string> = {
  HQ: "Headquarters", PASSPORT_OFFICE: "Regional office", DISTRICT_OFFICE: "District office", SERVICE_DESK: "Service desk",
  BORDER_POST: "Border post", MISSION: "Embassy / high commission", CONSULATE: "Consulate-general",
};
const DAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];

export default function Network() {
  const [tab, setTab] = useState<(typeof TABS)[number]["code"]>("NET-DOM");
  const [measure, setMeasure] = useState<string>("tickets");
  const [picked, setPicked] = useState<string | null>(null);
  const dir = useApi<Dir[]>("/network/directory");
  const league = useApi<{ date_from: string; date_to: string; rows: Row[] }>(`/network/offices?network=${tab}`);
  const detail = useApi<Detail>(picked ? `/network/offices/${picked}` : null);
  const [asAt, setAsAt] = useState<string | null>(null);
  const wm = useWorldMap(asAt, tab === "NET-OVS");
  const m = MEASURE_OPTIONS[tab].find((o) => o.key === measure) ?? MEASURE_OPTIONS[tab][0];

  const byCode = useMemo(() => new Map((dir.data ?? []).map((d) => [d.org_code, d])), [dir.data]);
  const rows: Row[] = useMemo(() => (league.data?.rows ?? []).map((r) => {
    const d = byCode.get(r.org_code);
    return { ...r, latitude: d?.latitude ?? null, longitude: d?.longitude ?? null, city: d?.city ?? null,
             country_name: d?.country_name ?? null };
  }), [league.data, byCode]);
  // The network total comes from the cube (ratios are recomputed from sums, not averaged).
  const total = useApi<{ rows: Row[] }>(`/network/cube?level=NETWORK&measure=${measure}`);
  const points: MapPoint[] = rows.filter((r) => r.latitude != null && r.longitude != null).map((r) => ({
    code: r.org_code, name: String(r.org_name), lat: Number(r.latitude), lon: Number(r.longitude), value: Number(r[m.key] ?? 0),
    group: tab === "NET-OVS" ? String(r.region_code) : String(r.org_type),
    sub: tab === "NET-OVS" ? `${r.city ?? ""}, ${r.country_name ?? ""} · ${byCode.get(r.org_code)?.countries_served ?? 0} countries served`
                           : TYPE_LABEL[String(r.org_type)] ?? String(r.org_type),
  }));
  const all = dir.data ?? [];
  const overseas = all.filter((d) => d.is_overseas && d.is_active && d.org_type !== "HONORARY_CONSULATE");
  const honorary = all.filter((d) => d.org_type === "HONORARY_CONSULATE" && d.is_active).length;
  const countries = overseas.reduce((s, d) => s + (d.countries_served ?? 0), 0);
  const sum = (k: string) => rows.reduce((s, r) => s + Number(r[k] ?? 0), 0);

  const selectTab = (t: (typeof TABS)[number]) => { setTab(t.code); setMeasure(t.measure); setPicked(null); };
  const legend = tab === "NET-OVS"
    ? [{ key: "CONT-AFR", label: "Africa" }, { key: "CONT-EUR", label: "Europe" }, { key: "CONT-AME", label: "Americas" }, { key: "CONT-ASI", label: "Asia, Gulf & Oceania" }]
    : tab === "NET-DOM"
      ? [{ key: "HQ", label: "HQ" }, { key: "PASSPORT_OFFICE", label: "Regional office" }, { key: "DISTRICT_OFFICE", label: "District office" }, { key: "SERVICE_DESK", label: "RDB desk" }]
      : [{ key: "BORDER_POST", label: "Border post / airport / port" }];

  return (
    <>
      <PageHeader title="Service network"
        description="Every DGIE service point: headquarters, regional and district offices, the RDB desk, airports, lake ports and land posts, and the missions abroad that serve the diaspora. Synthetic data; the district offices are an illustrative assumption."
        actions={
          <div className="flex gap-1 rounded-md border border-gray-200 bg-white p-0.5 text-sm" role="tablist">
            {TABS.map((t) => (
              <button key={t.code} role="tab" aria-selected={tab === t.code} onClick={() => selectTab(t)}
                className={`rounded px-3 py-1 ${tab === t.code ? "bg-blue-700 text-white" : "text-gray-700 hover:bg-gray-50"}`}>{t.label}</button>
            ))}
          </div>
        } />
      <div className="mb-4 grid grid-cols-2 gap-3 lg:grid-cols-5">
        <Kpi label="Domestic service points" value={fmt.int(all.filter((d) => d.network_code === "NET-DOM").length)}
          sub={`${all.filter((d) => d.org_type === "DISTRICT_OFFICE").length} district offices`} />
        <Kpi label="Entry points" value={fmt.int(all.filter((d) => d.org_type === "BORDER_POST" && d.operational_status === "OPERATIONAL").length)}
          sub={`${all.filter((d) => d.operational_status === "PLANNED").length} planned`} />
        <Kpi label="Missions abroad" value={fmt.int(overseas.length)} sub={`${countries} jurisdictions · ${honorary} honorary consulates`} />
        <Kpi label={`${m.label} (${TABS.find((t) => t.code === tab)?.label.toLowerCase()})`}
          value={m.f((total.data?.rows ?? []).find((r) => r.node_code === tab)?.[m.key] ??
                     (["%", "days", "min"].includes(m.unit) ? null : sum(m.key)))}
          sub={league.data ? `${fmt.month(league.data.date_from)} to ${fmt.month(league.data.date_to)}` : undefined} />
        <Kpi label="Service points in your scope" value={fmt.int(rows.length)} sub="row-level security applies" />
      </div>
      <div className="grid gap-4 xl:grid-cols-5">
        <Card className="xl:col-span-3" title={tab === "NET-OVS" ? "Rwanda in the world (Natural Earth geometry, public sources)" : "Rwanda (schematic)"}
          subtitle={tab === "NET-OVS" ? "Countries shaded by consular jurisdiction; great-circle routes from Kigali, where passports are printed. Hover a mission to see the countries it serves; click for its scorecard." : "Service points sized by the selected measure"}
          actions={
            <select className={input} value={m.key} onChange={(e) => setMeasure(e.target.value)} aria-label="Measure">
              {MEASURE_OPTIONS[tab].map((o) => <option key={o.key} value={o.key}>{o.label}</option>)}
            </select>
          }>
          <Loading error={league.error ?? dir.error} loading={(league.loading || dir.loading) && !league.data} />
          {tab === "NET-OVS" ? (
            <>
              <div className="mb-2"><AsAt on={asAt} setOn={setAsAt} theme={MAP_LIGHT} /></div>
              <WorldMap data={wm.data} theme={MAP_LIGHT} selected={picked} onSelect={setPicked} />
              <div className="mt-2"><WorldLegend data={wm.data} theme={MAP_LIGHT} /></div>
              <WorldTable data={wm.data} theme={MAP_LIGHT} />
            </>
          ) : (
            <>
              <NetworkMap points={points} frame={RWANDA_FRAME} selected={picked} onSelect={setPicked}
                format={(v) => m.f(v)} unit={m.unit} />
              <Legend items={legend} />
            </>
          )}
        </Card>
        <Card className="xl:col-span-2" title="League table" subtitle="Click a row for the service point's scorecard">
          <DataTable maxHeight={470} rows={[...rows].sort((a, b) => Number(b[m.key] ?? -1) - Number(a[m.key] ?? -1))}
            onRowClick={(r) => setPicked(r.org_code)} columns={[
              { key: "org_name", label: "Service point", render: (r) => (
                <span className={picked === r.org_code ? "font-semibold" : ""}>{String(r.org_name)}
                  <span className="block text-[11px] text-gray-500">{TYPE_LABEL[String(r.org_type)] ?? r.org_type} · {String(r.region_name ?? "")}</span></span>) },
              { key: m.key, label: m.label, align: "right", render: (r) => m.f(r[m.key]) },
              ...(tab === "NET-OVS"
                ? [{ key: "consular_completion", label: "Completed", align: "right" as const, render: (r: Row) => fmt.pct(r.consular_completion) }]
                : [{ key: "avg_wait_minutes", label: "Avg wait (min)", align: "right" as const, render: (r: Row) => fmt.num(r.avg_wait_minutes, 1) }]),
            ]} />
        </Card>
      </div>
      {picked && <Scorecard detail={detail.data} loading={detail.loading} error={detail.error} onClose={() => setPicked(null)} />}
    </>
  );
}

function Scorecard({ detail, loading, error, onClose }: { detail: Detail | null; loading: boolean; error: string | null; onClose: () => void }) {
  if (!detail) return <Card className="mt-4"><Loading error={error} loading={loading} /></Card>;
  const o = detail.office;
  const t = detail.trend;
  const line = (keys: [string, string][]): Series[] => keys.map(([k, name]) => ({
    name, points: t.map((r) => ({ x: r.month_start, y: r[k] == null ? null : Number(r[k]) })) }));
  const overseas = o.is_overseas;
  return (
    <div className="mt-4 grid gap-4 xl:grid-cols-2">
      <Card className="xl:col-span-2" title={o.org_name}
        subtitle={[TYPE_LABEL[o.org_type] ?? o.org_type, o.region_name, o.city, o.country_name, o.timezone,
                   o.currency && `fees in ${o.currency}`, o.closed_on && `closed ${o.closed_on}`].filter(Boolean).join(" · ")}
        actions={<button className="text-xs text-blue-700 hover:underline" onClick={onClose}>Close</button>}>
        <div className="flex flex-wrap gap-1.5 text-xs">
          {(o.services ?? []).map((s) => <span key={s} className="rounded bg-gray-100 px-2 py-0.5 text-gray-700">{s}</span>)}
          {o.is_one_stop && <span className="rounded bg-emerald-50 px-2 py-0.5 text-emerald-800">One-stop border post</span>}
        </div>
      </Card>
      <Card title={overseas ? "Consular activity" : "Visits and applications"} subtitle="Monthly, office local time">
        <LineChart xFormat={fmt.month} series={overseas
          ? line([["consular_requests", "Consular requests"], ["received", "Passport applications enrolled"], ["passports_collected", "Passports collected"]])
          : line([["tickets", "Office visits"], ["received", "Applications received"], ...(o.org_type === "BORDER_POST" ? [["entries", "Entries"] as [string, string]] : [])])} />
      </Card>
      {overseas ? (
        <Card title="Diplomatic bag: Kigali to mission" subtitle="Passports printed in Kigali, sent weekly; transit and wait for collection (days)">
          <LineChart xFormat={fmt.month} series={[
            { name: "Average transit", points: detail.dispatch.map((d) => ({ x: d.month_start, y: d.avg_transit_days == null ? null : Number(d.avg_transit_days) })) },
            { name: "Average wait for collection", dashed: true, points: detail.dispatch.map((d) => ({ x: d.month_start, y: d.avg_dwell_days == null ? null : Number(d.avg_dwell_days) })) },
          ]} />
        </Card>
      ) : (
        <Card title="Waiting time" subtitle="Average minutes from ticket to counter, monthly">
          <LineChart xFormat={fmt.month} series={line([["avg_wait_minutes", "Average wait (min)"]])} />
        </Card>
      )}
      <Card title="Queue load" subtitle="Average tickets per day by weekday and hour (local time)">
        <Heatmap rows={DAYS} cols={Array.from({ length: 11 }, (_, i) => String(i + 7))} rowLabel="Weekday" colLabel="Hour"
          cells={detail.hourly_load.filter((c) => c.hour_of_day >= 7 && c.hour_of_day <= 17)
            .map((c) => ({ r: c.day_of_week - 1, c: c.hour_of_day - 7, v: Number(c.value) }))} />
      </Card>
      {overseas ? (
        <Card title={`Countries under accreditation (${detail.accreditation.length})`} subtitle="Resident = the mission is in that country">
          <DataTable maxHeight={280} rows={detail.accreditation} columns={[
            { key: "country_name", label: "Country" },
            { key: "is_resident", label: "Resident", render: (r) => (r.is_resident ? "Yes" : "Non-resident") },
            { key: "basis", label: "Basis" },
          ]} />
        </Card>
      ) : (
        <Card title="By service" subtitle="Selected window">
          <DataTable maxHeight={280} rows={detail.services} columns={[
            { key: "service_code", label: "Service" },
            { key: "tickets", label: "Visits", align: "right", render: (r) => fmt.int(r.tickets) },
            { key: "received", label: "Applications", align: "right", render: (r) => fmt.int(r.received) },
            { key: "avg_processing_days", label: "Avg days", align: "right", render: (r) => fmt.num(r.avg_processing_days, 1) },
          ]} />
        </Card>
      )}
    </div>
  );
}

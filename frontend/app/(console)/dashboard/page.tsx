"use client";
import { BarChart, LineChart } from "@/components/charts";
import { can, useMe } from "@/components/shell";
import { btnGhost, Card, DataTable, Kpi, Loading, PageHeader, useApi } from "@/components/ui";
import { download, fmt } from "@/lib/api";
import { MetricResponse, SERVICE_LABEL, SERVICE_ORDER, toSeries } from "@/lib/series";

type Kpis = {
  as_of_month: string | null;
  headline: Record<string, number | null>;
  national_trends: { indicator_code: string; last_12m: number; prior_12m: number; change_pct: number | null }[];
};

export default function Dashboard() {
  const me = useMe();
  const k = useApi<Kpis>("/analytics/kpis");
  const apps = useApi<MetricResponse>("/analytics/metric/applications_received?by=service_code&grain=month");
  const mov = useApi<MetricResponse>("/analytics/metric/movements?by=direction&grain=month");
  const rev = useApi<MetricResponse>("/analytics/metric/revenue_usd?grain=month");
  const svc = useApi<{ service_code: string; service_name: string; received: number; approval_rate: number; avg_processing_days: number; pending: number }[]>("/analytics/applications/by-service");

  const h = k.data?.headline ?? {};
  const trend = (code: string) => k.data?.national_trends.find((t) => t.indicator_code === code)?.change_pct ?? null;
  const appsTrend = (() => {
    const t = k.data?.national_trends.filter((x) => x.indicator_code.startsWith("APPLICATIONS_")) ?? [];
    const a = t.reduce((s, x) => s + Number(x.last_12m ?? 0), 0), b = t.reduce((s, x) => s + Number(x.prior_12m ?? 0), 0);
    return b ? (100 * (a - b)) / b : null;
  })();

  return (
    <>
      <PageHeader title="Executive dashboard"
        description={`Aggregated indicators for the last 12 months${k.data?.as_of_month ? ` to ${fmt.month(k.data.as_of_month)}` : ""}. No individual case data is shown. Figures are synthetic.`}
        actions={can(me, "export:csv") && (
          <button className={btnGhost} onClick={() => download("/analytics/export?metric=applications_received&by=service_code", "applications_by_service.csv")}>
            Export CSV
          </button>
        )} />
      <Loading error={k.error} loading={k.loading && !k.data} />
      <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Kpi label="Applications received" value={fmt.int(h.received)} delta={appsTrend} />
        <Kpi label="Approval rate" value={fmt.pct(h.approval_rate)} sub={`${fmt.int(h.approved)} approved · ${fmt.int(h.rejected)} rejected`} />
        <Kpi label="Average processing time" value={`${fmt.num(h.avg_processing_days)} days`} sub={`${fmt.pct(h.pct_within_target)} within target`} />
        <Kpi label="Applications pending" value={fmt.int(h.pending)} sub="as of latest load" />
        <Kpi label="Entries" value={fmt.int(h.entries)} delta={trend("MOVEMENTS_IN")} />
        <Kpi label="Exits" value={fmt.int(h.exits)} delta={trend("MOVEMENTS_OUT")} />
        <Kpi label="Revenue (USD, illustrative FX)" value={fmt.usd(h.revenue_usd)} delta={trend("REVENUE_USD")} />
        <Kpi label="Organisational scope" value={me?.org_scope.includes("ALL") ? "National" : me?.org_scope.join(", ") ?? ""} sub="row-level security" />
      </div>

      <div className="mt-4 grid gap-4 xl:grid-cols-2">
        <Card title="Applications received by service" subtitle="Monthly, by submission date">
          <Loading error={apps.error} loading={apps.loading && !apps.data} />
          <LineChart series={toSeries(apps.data, SERVICE_ORDER, (d) => SERVICE_LABEL[d] ?? d)} xFormat={fmt.month} yLabel="applications" />
        </Card>
        <Card title="Border movements" subtitle="Monthly entries and exits (de-duplicated)">
          <Loading error={mov.error} loading={mov.loading && !mov.data} />
          <LineChart series={toSeries(mov.data, ["IN", "OUT"], (d) => (d === "IN" ? "Entries" : "Exits"))} xFormat={fmt.month} yLabel="movements" />
        </Card>
        <Card title="Service performance" subtitle="All periods in scope">
          <DataTable rows={svc.data ?? []} columns={[
            { key: "service_name", label: "Service" },
            { key: "received", label: "Received", align: "right", render: (r) => fmt.int(r.received) },
            { key: "pending", label: "Pending", align: "right", render: (r) => fmt.int(r.pending) },
            { key: "approval_rate", label: "Approval rate", align: "right", render: (r) => fmt.pct(r.approval_rate) },
            { key: "avg_processing_days", label: "Avg days", align: "right", render: (r) => fmt.num(r.avg_processing_days) },
          ]} />
        </Card>
        <Card title="Revenue" subtitle="Monthly net collections, USD (illustrative exchange rates)">
          <LineChart series={toSeries(rev.data)} xFormat={fmt.month} yLabel="USD" />
        </Card>
        <Card title="Applications by service" subtitle="Share of total received">
          <BarChart data={(svc.data ?? []).map((s) => ({ label: s.service_name, value: s.received, detail: `${fmt.pct(s.approval_rate)} approved` }))} valueLabel="Received" />
        </Card>
        <Card title="National 12-month trends" subtitle="Strategic mart, national aggregates">
          <DataTable rows={k.data?.national_trends ?? []} columns={[
            { key: "indicator_code", label: "Indicator" },
            { key: "last_12m", label: "Last 12m", align: "right", render: (r) => fmt.int(r.last_12m) },
            { key: "prior_12m", label: "Prior 12m", align: "right", render: (r) => fmt.int(r.prior_12m) },
            { key: "change_pct", label: "Change", align: "right", render: (r) => (r.change_pct === null ? "-" : `${r.change_pct > 0 ? "+" : ""}${r.change_pct}%`) },
          ]} />
        </Card>
      </div>
    </>
  );
}

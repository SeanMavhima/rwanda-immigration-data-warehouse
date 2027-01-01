"use client";
import { useState } from "react";
import { LineChart, Series } from "@/components/charts";
import { Card, DataTable, input, PageHeader, useApi } from "@/components/ui";
import { fmt } from "@/lib/api";
import { MetricResponse, SERVICE_LABEL, SERVICE_ORDER, toSeries } from "@/lib/series";

type PT = { month_start: string; service_code: string; service_name: string; charter_target_days: number; decided: number;
  avg_days: number; p50_days: number; p90_days: number; pct_within_target: number };

export default function Operations() {
  const [service, setService] = useState("VISA");
  const pt = useApi<PT[]>("/analytics/processing-times");
  const rate = useApi<MetricResponse>(`/analytics/metric/approval_rate?grain=month&service_code=${service}`);
  const pending = useApi<MetricResponse>("/analytics/metric/applications_pending?by=service_code&grain=month");
  const rows = (pt.data ?? []).filter((r) => r.service_code === service);
  const target = rows[0]?.charter_target_days;
  const ptSeries: Series[] = [
    { name: "Median (P50)", points: rows.map((r) => ({ x: r.month_start, y: Number(r.p50_days) })) },
    { name: "P90", points: rows.map((r) => ({ x: r.month_start, y: Number(r.p90_days) })) },
    ...(target ? [{ name: `Charter target (${target} d, illustrative)`, dashed: true, points: rows.map((r) => ({ x: r.month_start, y: target })) }] : []),
  ];

  return (
    <>
      <PageHeader title="Immigration operations" description="Processing time, approval rates and backlog by service (Operations data mart)."
        actions={
          <select className={input} value={service} onChange={(e) => setService(e.target.value)}>
            {SERVICE_ORDER.map((s) => <option key={s} value={s}>{SERVICE_LABEL[s]}</option>)}
          </select>
        } />
      <div className="grid gap-4 xl:grid-cols-2">
        <Card title={`Processing time: ${SERVICE_LABEL[service]}`} subtitle="Days from submission to decision, by decision month">
          <LineChart series={ptSeries} xFormat={fmt.month} yLabel="days" />
        </Card>
        <Card title={`Approval rate: ${SERVICE_LABEL[service]}`} subtitle="Approved ÷ decided, by submission month (%)">
          <LineChart series={toSeries(rate.data)} xFormat={fmt.month} yLabel="percent" />
        </Card>
        <Card title="Pending applications by submission month" subtitle="Applications without a decision at the latest load" className="xl:col-span-2">
          <LineChart series={toSeries(pending.data, SERVICE_ORDER, (d) => SERVICE_LABEL[d] ?? d)} xFormat={fmt.month} />
        </Card>
        <Card title="Monthly processing statistics" className="xl:col-span-2">
          <DataTable rows={[...rows].reverse()} columns={[
            { key: "month_start", label: "Month", render: (r) => fmt.month(r.month_start) },
            { key: "decided", label: "Decided", align: "right" },
            { key: "avg_days", label: "Mean days", align: "right", render: (r) => fmt.num(r.avg_days, 2) },
            { key: "p50_days", label: "P50", align: "right", render: (r) => fmt.num(r.p50_days, 2) },
            { key: "p90_days", label: "P90", align: "right", render: (r) => fmt.num(r.p90_days, 2) },
            { key: "pct_within_target", label: "Within target", align: "right", render: (r) => fmt.pct(r.pct_within_target) },
          ]} />
        </Card>
      </div>
    </>
  );
}

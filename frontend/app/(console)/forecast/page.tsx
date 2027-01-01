"use client";
import { useState } from "react";
import { LineChart } from "@/components/charts";
import { Card, input, Kpi, Loading, PageHeader, useApi } from "@/components/ui";
import { fmt } from "@/lib/api";

type Fc = { indicator: string; available_indicators: string[]; method: string; history: [string, number][];
  forecast: { period: string; value: number; lower: number; upper: number }[]; holdout_mape: number | null; holdout_mae: number | null; notes: string;
  reliability: "indicative" | "low" | "unvalidated"; reliability_warning: string | null; mape_threshold: number };

// The 20 % MAPE rule is applied by the API (analytics/forecasting.py); the page only presents it.
const RELIABILITY = {
  indicative: { label: "Indicative", series: "Forecast" },
  low: { label: "Low reliability", series: "Forecast (low reliability)" },
  unvalidated: { label: "Not validated", series: "Forecast (not validated)" },
} as const;

export default function Forecast() {
  const [ind, setInd] = useState("APPLICATIONS_VISA");
  const [h, setH] = useState(6);
  const f = useApi<Fc>(`/analytics/forecast?indicator=${ind}&horizon=${h}`);
  const d = f.data;
  const rel = d ? RELIABILITY[d.reliability] : null;
  return (
    <>
      <PageHeader title="Demand forecast (planning aid)"
        description="Aggregate time-series forecast for workforce and capacity planning. It is never used for decisions about individual applicants or travellers."
        actions={
          <div className="flex gap-2">
            <select className={input} value={ind} onChange={(e) => setInd(e.target.value)}>
              {(d?.available_indicators ?? [ind]).map((c) => <option key={c}>{c}</option>)}
            </select>
            <select className={input} value={h} onChange={(e) => setH(Number(e.target.value))}>
              {[3, 6, 12].map((x) => <option key={x} value={x}>{x} months</option>)}
            </select>
          </div>
        } />
      <Loading error={f.error} loading={f.loading && !d} />
      {d && (
        <>
          <div className="mb-4 grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Kpi label="Reliability" value={rel!.label} sub={`Method: ${d.method.replaceAll("_", " ")}`} />
            <Kpi label="Holdout MAPE (last 6 months)" value={d.holdout_mape === null ? "n/a" : `${d.holdout_mape}%`}
              sub={d.holdout_mape === null ? "too little history to test"
                : d.holdout_mape <= d.mape_threshold ? `within the ${d.mape_threshold}% threshold` : `above the ${d.mape_threshold}% threshold`} />
            <Kpi label="Holdout MAE" value={d.holdout_mae === null ? "n/a" : fmt.num(d.holdout_mae)} />
            <Kpi label={`Next month forecast`} value={fmt.int(d.forecast[0]?.value)} sub={`80% interval ${fmt.int(d.forecast[0]?.lower)}–${fmt.int(d.forecast[0]?.upper)}`} />
          </div>
          {d.reliability_warning && (
            <div role="alert" className="mb-4 flex gap-3 rounded-lg border border-amber-300 bg-amber-50 px-4 py-3 text-sm text-amber-950">
              <span aria-hidden className="mt-0.5 flex h-5 w-5 shrink-0 items-center justify-center rounded-full bg-amber-500 text-xs font-bold text-white">!</span>
              <div>{d.reliability_warning}</div>
            </div>
          )}
          <Card title={d.indicator} subtitle={d.notes}>
            <LineChart xFormat={fmt.month}
              series={[
                { name: "Actual", points: d.history.map(([x, y]) => ({ x, y })) },
                { name: rel!.series, dashed: true, points: d.forecast.map((p) => ({ x: p.period, y: p.value })) },
              ]}
              band={{ label: "80% interval", points: d.forecast.map((p) => ({ x: p.period, lo: p.lower, hi: p.upper })) }} />
          </Card>
        </>
      )}
    </>
  );
}

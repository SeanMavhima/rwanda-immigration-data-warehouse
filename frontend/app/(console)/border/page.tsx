"use client";
import { useState } from "react";
import { BarChart, Heatmap, LineChart, Series } from "@/components/charts";
import { BorderMap } from "@/components/border-map";
import { Card, DataTable, input, Loading, PageHeader, useApi } from "@/components/ui";
import { fmt } from "@/lib/api";
import { GROUP_ORDER } from "@/lib/series";

type Post = { post_code: string; post_name: string; post_type: string; entries: number; exits: number; total: number; late_records: number };
type Nat = { nationality_iso3: string; nationality_name: string; nationality_group: string; movements: number | null; suppressed_cells: number; display: string | null };
const DAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];

export default function Border() {
  const [from, setFrom] = useState("2026-01-01");
  const [to, setTo] = useState("2026-11-30");
  const q = `date_from=${from}&date_to=${to}`;
  const posts = useApi<Post[]>(`/analytics/border/posts?${q}`);
  const groups = useApi<{ month_start: string; nationality_group: string; movements: number }[]>(`/analytics/border/nationality-groups?${q}`);
  const nats = useApi<Nat[]>(`/analytics/border/top-nationalities?${q}`);
  const [picked, setPicked] = useState<string | null>(null);
  // A scoped user may not see KGL, so default to the busiest post they can see.
  const post = picked ?? posts.data?.[0]?.post_code ?? "KGL";
  const postName = posts.data?.find((p) => p.post_code === post)?.post_name ?? post;
  const hourly = useApi<{ day_of_week: number; hour_of_day: number; avg_movements_per_day: number }[]>(`/analytics/border/hourly?post_code=${post}`);
  const flights = useApi<{ month_start: string; direction: string; passengers: number }[]>("/analytics/border/flights");

  const groupSeries: Series[] = GROUP_ORDER.filter((g) => groups.data?.some((r) => r.nationality_group === g)).slice(0, 5).map((g) => ({
    name: g, points: (groups.data ?? []).filter((r) => r.nationality_group === g).map((r) => ({ x: r.month_start, y: Number(r.movements) })),
  }));
  const flightSeries: Series[] = ["IN", "OUT"].map((d) => ({
    name: d === "IN" ? "Arriving passengers" : "Departing passengers",
    points: (flights.data ?? []).filter((r) => r.direction === d).map((r) => ({ x: r.month_start, y: Number(r.passengers) })),
  }));

  return (
    <>
      <PageHeader title="Border movement analytics"
        description="Entries and exits by border post, nationality group and time of day. Cells below 10 are suppressed to reduce re-identification risk."
        actions={
          <div className="flex items-end gap-2 text-xs">
            <label>From<br /><input type="date" className={input} value={from} onChange={(e) => setFrom(e.target.value)} /></label>
            <label>To<br /><input type="date" className={input} value={to} onChange={(e) => setTo(e.target.value)} /></label>
          </div>
        } />
      <div className="grid gap-4 xl:grid-cols-2">
        <Card title="Movements by border post" subtitle="Entries + exits in the selected period. Click a post to drill down">
          <Loading error={posts.error} loading={posts.loading && !posts.data} />
          <BarChart data={(posts.data ?? []).map((p) => ({ key: p.post_code, label: `${p.post_name} (${p.post_code})`, value: Number(p.total),
            detail: `${fmt.int(p.entries)} entries · ${fmt.int(p.exits)} exits · ${fmt.int(p.late_records)} late records` }))}
            valueLabel="Movements" selected={post} onSelect={setPicked} />
        </Card>
        <Card title="Border posts (schematic map)" subtitle="Movements in the selected period by location">
          <BorderMap posts={(posts.data ?? []).map((p) => ({ ...p, total: Number(p.total), entries: Number(p.entries), exits: Number(p.exits) }))}
            selected={post} onSelect={setPicked} format={fmt.int} />
        </Card>
        <Card title="Movements by nationality group" subtitle="Monthly">
          <LineChart series={groupSeries} xFormat={fmt.month} />
        </Card>
        <Card title="Top nationalities" subtitle="Totals exclude suppressed cells (count shown)">
          <DataTable rows={nats.data ?? []} columns={[
            { key: "nationality_name", label: "Nationality" },
            { key: "nationality_group", label: "Group" },
            { key: "movements", label: "Movements", align: "right", render: (r) => r.display ?? fmt.int(r.movements) },
            { key: "suppressed_cells", label: "Suppressed cells", align: "right" },
          ]} />
        </Card>
        <Card title={`Hourly profile: ${postName}`} subtitle="Average movements per day by weekday and hour (local time)"
          actions={
            <select className={input} value={post} onChange={(e) => setPicked(e.target.value)} aria-label="Border post">
              {(posts.data ?? []).map((p) => <option key={p.post_code} value={p.post_code}>{p.post_name}</option>)}
            </select>
          }>
          <Heatmap rows={DAYS} cols={Array.from({ length: 24 }, (_, i) => String(i))} rowLabel="Weekday" colLabel="Hour"
            cells={(hourly.data ?? []).map((c) => ({ r: c.day_of_week - 1, c: c.hour_of_day, v: Number(c.avg_movements_per_day) }))} />
        </Card>
        <Card title="Air passengers (NPIU flight aggregates)" subtitle="Flight-level counts only, no passenger records" className="xl:col-span-2">
          <LineChart series={flightSeries} xFormat={fmt.month} />
        </Card>
      </div>
    </>
  );
}

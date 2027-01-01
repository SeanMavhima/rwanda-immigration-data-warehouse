"use client";
import Link from "next/link";
import { usePathname, useRouter } from "next/navigation";
import { createContext, ReactNode, useContext, useEffect, useState } from "react";
import { api, Me, setToken } from "@/lib/api";

const MeContext = createContext<Me | null>(null);
export const useMe = () => useContext(MeContext);
export const can = (me: Me | null, p: string) => !!me?.permissions.includes(p);

const NAV: { group: string; items: { href: string; label: string; perm: string }[] }[] = [
  { group: "Intelligence", items: [
    { href: "/command", label: "★ Command Centre", perm: "dashboard:view" },
    { href: "/pitch", label: "▶ Pitch mode", perm: "dashboard:view" },
    { href: "/dashboard", label: "Executive dashboard", perm: "dashboard:view" },
    { href: "/network", label: "Service network", perm: "dashboard:view" },
    { href: "/cube", label: "Cube explorer", perm: "dashboard:view" },
    { href: "/border", label: "Border movements", perm: "dashboard:view" },
    { href: "/operations", label: "Service operations", perm: "dashboard:view" },
    { href: "/forecast", label: "Demand forecast", perm: "dashboard:view" },
  ]},
  { group: "Data platform", items: [
    { href: "/warehouse", label: "Warehouse overview", perm: "catalog:view" },
    { href: "/sources", label: "Data sources", perm: "sources:view" },
    { href: "/pipelines", label: "Pipelines", perm: "pipelines:view" },
    { href: "/quality", label: "Data quality", perm: "dq:view" },
    { href: "/query", label: "Query explorer", perm: "query:execute" },
  ]},
  { group: "Governance", items: [
    { href: "/catalog", label: "Schema & table explorer", perm: "catalog:view" },
    { href: "/lineage", label: "Data lineage", perm: "catalog:view" },
    { href: "/glossary", label: "Business glossary", perm: "catalog:view" },
  ]},
  { group: "Administration", items: [
    { href: "/admin", label: "Users & roles", perm: "users:manage" },
    { href: "/audit", label: "Audit trail", perm: "audit:view" },
    { href: "/system", label: "System health", perm: "system:health" },
  ]},
];

export function ConsoleShell({ children }: { children: ReactNode }) {
  const [me, setMe] = useState<Me | null>(null);
  const router = useRouter();
  const path = usePathname();
  useEffect(() => {
    api<Me>("/auth/me").then(setMe).catch(() => router.replace("/"));
  }, [router]);

  if (!me) return <div className="p-8 text-sm text-gray-500">Checking session...</div>;
  const nav = NAV.map((g) => ({ ...g, items: g.items.filter((i) => can(me, i.perm)) })).filter((g) => g.items.length);

  return (
    <MeContext.Provider value={me}>
      <div className="flex min-h-screen">
        <aside className="w-60 shrink-0 border-r border-gray-200 bg-[#0f2440] text-gray-100">
          <div className="border-b border-white/10 px-4 py-4">
            <div className="text-sm font-semibold tracking-wide">RIDWIP</div>
            <div className="text-[11px] leading-tight text-blue-100/80">Immigration Data Warehouse &amp; Intelligence Platform</div>
          </div>
          <nav className="space-y-4 px-2 py-4 text-sm">
            {nav.map((g) => (
              <div key={g.group}>
                <div className="px-2 pb-1 text-[10px] font-semibold uppercase tracking-wider text-blue-100/60">{g.group}</div>
                {g.items.map((i) => (
                  <Link key={i.href} href={i.href}
                    className={`block rounded px-2 py-1.5 ${path === i.href ? "bg-white/15 font-medium text-white" : "text-blue-50/90 hover:bg-white/10"}`}>
                    {i.label}
                  </Link>
                ))}
              </div>
            ))}
          </nav>
        </aside>
        <div className="flex min-w-0 flex-1 flex-col">
          <div className="border-b border-amber-300 bg-amber-50 px-6 py-1.5 text-xs text-amber-950">
            Development prototype · <strong>synthetic data only</strong> · not an official or approved DGIE system
          </div>
          <header className="flex items-center justify-between border-b border-gray-200 bg-white px-6 py-2.5">
            <div className="text-xs text-gray-500">
              Scope: <span className="font-medium text-gray-800">{me.org_scope.join(", ") || "none"}</span>
              <span className="mx-2">·</span>DB role: <code className="text-gray-800">{me.db_role}</code>
            </div>
            <div className="flex items-center gap-3 text-sm">
              <span className="text-gray-800">{me.display_name}</span>
              <span className="rounded bg-gray-100 px-1.5 py-0.5 text-xs text-gray-700">{me.roles.join(", ")}</span>
              <button className="text-xs text-blue-700 hover:underline" onClick={() => { setToken(null); router.replace("/"); }}>Sign out</button>
            </div>
          </header>
          <main className="flex-1 p-6">{children}</main>
        </div>
      </div>
    </MeContext.Provider>
  );
}

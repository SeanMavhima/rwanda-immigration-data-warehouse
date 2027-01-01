"use client";
import { useState } from "react";
import { btn, btnGhost, Card, DataTable, input, Loading, PageHeader, Status, useApi } from "@/components/ui";
import { api, fmt } from "@/lib/api";

type Role = { role_code: string; role_name: string; description: string; db_role: string; permissions: string[] };
type User = { user_id: number; username: string; display_name: string; mfa_enabled: boolean; org_scope: string[]; is_active: boolean;
  failed_attempts: number; locked_until: string | null; last_login_at: string | null; access_review_due: string | null; roles: string[] };

export default function Admin() {
  const roles = useApi<Role[]>("/admin/roles");
  const users = useApi<User[]>("/admin/users");
  const [form, setForm] = useState({ username: "", display_name: "", password: "", roles: [] as string[], org_scope: "ALL" });
  const [msg, setMsg] = useState<string | null>(null);

  async function create() {
    setMsg(null);
    try {
      const r = await api<{ totp_provisioning_uri: string }>("/admin/users", { method: "POST", body: JSON.stringify({
        ...form, org_scope: form.org_scope.split(",").map((s) => s.trim()).filter(Boolean) }) });
      setMsg(`User created. Enrol this TOTP URI in an authenticator now (shown once): ${r.totp_provisioning_uri}`);
      setForm({ username: "", display_name: "", password: "", roles: [], org_scope: "ALL" });
      users.reload();
    } catch (e) { setMsg((e as Error).message); }
  }
  async function toggle(u: User) {
    try { await api(`/admin/users/${u.user_id}`, { method: "PATCH", body: JSON.stringify({ is_active: !u.is_active }) }); users.reload(); }
    catch (e) { setMsg((e as Error).message); }
  }

  return (
    <>
      <PageHeader title="Users & roles" description="Role-based access control with organisational scope (row-level security). Every change is written to the audit trail. Demo accounts only." />
      <Loading error={users.error} loading={users.loading && !users.data} />
      {msg && <div className="mb-3 break-all rounded border border-blue-200 bg-blue-50 p-2 text-sm">{msg}</div>}
      <Card title="Users">
        <DataTable rows={users.data ?? []} columns={[
          { key: "username", label: "User", render: (u) => <span><b>{u.username}</b> <span className="text-xs text-gray-500">{u.display_name}</span></span> },
          { key: "roles", label: "Roles", render: (u) => u.roles.join(", ") },
          { key: "org_scope", label: "Scope", render: (u) => u.org_scope.join(", ") },
          { key: "mfa_enabled", label: "MFA", render: (u) => <Status value={u.mfa_enabled ? "ok" : "warn"} /> },
          { key: "last_login_at", label: "Last login", render: (u) => fmt.dateTime(u.last_login_at) },
          { key: "access_review_due", label: "Review due", render: (u) => u.access_review_due ?? "-" },
          { key: "is_active", label: "State", render: (u) => (
            <button className="text-xs text-blue-700 hover:underline" onClick={() => toggle(u)}>{u.is_active ? "Active · deactivate" : "Inactive · activate"}</button>) },
        ]} />
      </Card>
      <div className="mt-4 grid gap-4 xl:grid-cols-2">
        <Card title="Create user">
          <div className="grid grid-cols-2 gap-2 text-sm">
            <input className={input} placeholder="username" value={form.username} onChange={(e) => setForm({ ...form, username: e.target.value })} />
            <input className={input} placeholder="Display name" value={form.display_name} onChange={(e) => setForm({ ...form, display_name: e.target.value })} />
            <input className={input} type="password" placeholder="Initial password (12+ chars)" value={form.password} onChange={(e) => setForm({ ...form, password: e.target.value })} />
            <input className={input} placeholder="Scope: ALL or post codes, e.g. RBG,RBP" value={form.org_scope} onChange={(e) => setForm({ ...form, org_scope: e.target.value })} />
          </div>
          <div className="mt-2 flex flex-wrap gap-3 text-xs">
            {(roles.data ?? []).map((r) => (
              <label key={r.role_code} className="flex items-center gap-1">
                <input type="checkbox" checked={form.roles.includes(r.role_code)}
                  onChange={(e) => setForm({ ...form, roles: e.target.checked ? [...form.roles, r.role_code] : form.roles.filter((x) => x !== r.role_code) })} />
                {r.role_name}
              </label>
            ))}
          </div>
          <div className="mt-3 flex gap-2">
            <button className={btn} onClick={create} disabled={!form.username || !form.password || !form.roles.length}>Create</button>
            <button className={btnGhost} onClick={() => setForm({ username: "", display_name: "", password: "", roles: [], org_scope: "ALL" })}>Clear</button>
          </div>
        </Card>
        <Card title="Roles and permissions">
          <DataTable rows={roles.data ?? []} columns={[
            { key: "role_name", label: "Role", render: (r) => <span><b>{r.role_name}</b><br /><span className="text-xs text-gray-500">{r.description}</span></span> },
            { key: "db_role", label: "DB role", render: (r) => <span className="font-mono text-xs">{r.db_role}</span> },
            { key: "permissions", label: "Permissions", render: (r) => <span className="text-xs">{r.permissions.filter(Boolean).join(", ")}</span> },
          ]} />
        </Card>
      </div>
    </>
  );
}

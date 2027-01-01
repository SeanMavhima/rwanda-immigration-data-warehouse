"use client";
import { useRouter } from "next/navigation";
import { FormEvent, useState } from "react";
import { api, setToken } from "@/lib/api";
import { btn, input } from "@/components/ui";

export default function LoginPage() {
  const router = useRouter();
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [otp, setOtp] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  async function submit(e: FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError(null);
    try {
      const r = await api<{ access_token: string }>("/auth/login", { method: "POST", body: JSON.stringify({ username, password, otp }) });
      setToken(r.access_token);
      const me = await api<{ permissions: string[] }>("/auth/me");
      router.replace(me.permissions.includes("dashboard:view") ? "/dashboard" : me.permissions.includes("audit:view") ? "/audit" : "/system");
    } catch (err) {
      setError((err as Error).message);
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="flex min-h-screen items-center justify-center bg-[#0f2440] p-6">
      <div className="w-full max-w-md rounded-xl bg-white p-8 shadow-xl">
        <h1 className="text-lg font-semibold text-gray-900">RIDWIP</h1>
        <p className="text-sm text-gray-600">Rwanda Immigration Data Warehouse &amp; Intelligence Platform</p>
        <div className="mt-4 rounded border border-amber-300 bg-amber-50 p-3 text-xs text-amber-950">
          Development prototype for research and demonstration. All data is <strong>synthetic and fictional</strong>.
          This is not an official or approved system of the Directorate General of Immigration and Emigration.
        </div>
        <form onSubmit={submit} className="mt-6 space-y-3">
          <label className="block text-sm">
            <span className="text-gray-700">Username</span>
            <input className={`${input} mt-1 w-full`} value={username} onChange={(e) => setUsername(e.target.value)} autoComplete="username" required />
          </label>
          <label className="block text-sm">
            <span className="text-gray-700">Password</span>
            <input className={`${input} mt-1 w-full`} type="password" value={password} onChange={(e) => setPassword(e.target.value)} autoComplete="current-password" required />
          </label>
          <label className="block text-sm">
            <span className="text-gray-700">Authenticator code (MFA)</span>
            <input className={`${input} mt-1 w-full tracking-widest`} inputMode="numeric" pattern="[0-9]{6}" maxLength={6}
              value={otp} onChange={(e) => setOtp(e.target.value)} autoComplete="one-time-code" required />
          </label>
          {error && <p className="rounded bg-red-50 p-2 text-sm text-red-900">{error}</p>}
          <button className={`${btn} w-full`} disabled={busy}>{busy ? "Signing in..." : "Sign in"}</button>
        </form>
        <p className="mt-4 text-xs text-gray-500">
          Demo accounts: see <code>docs/deployment/README.md</code>. Get a demo code with{" "}
          <code>python backend/app/seed_users.py --otp &lt;username&gt;</code>.
        </p>
      </div>
    </div>
  );
}

# Secrets Policy (RIDWIP)

| Secret | Purpose | Prototype handling | Production requirement | Rotation |
|---|---|---|---|---|
| `RIDWIP_PEPPER` | HMAC key for identity tokens | `.env` / environment; a dev default labelled *change-me* | Generated inside an HSM/KMS. Never exported in clear. Split knowledge for recovery | Only by a planned re-tokenisation (full refresh from Bronze); every token changes |
| `RIDWIP_JWT_SECRET` | Signs API tokens | `.env` | Vault; move to asymmetric keys (RS256/ES256) with a key ID | 90 days, or immediately after an incident (this invalidates all sessions) |
| `RIDWIP_ETL_PASSWORD`, `RIDWIP_API_PASSWORD` | DB service accounts | `.env`; set by `migrate.py` | Vault dynamic credentials or 90-day rotation | 90 days |
| `RIDWIP_PG_SUPERPASS` | DBA | `.env` | Break-glass only, held in a sealed vault entry, use audited | After each use |
| Source replica credentials | Read-only extraction | n/a (mock source) | Per-source accounts in the vault, read-only, from the integration zone | 90 days |
| SFTP keys | Payment drops | n/a | Ed25519 keys; partner key fingerprints recorded in the DSA | Yearly |
| TLS private keys | nginx, PostgreSQL | none (no TLS locally) | Government PKI; file mode 0600; never in the repository | Per certificate lifetime |
| Backup encryption key | Backup confidentiality | n/a | Held outside the DB host; recovery tested in DR drills | Yearly |

## Rules
1. No secret in source code, container images, logs, or CI output. `.env` is excluded by `.gitignore`. `.env.example` holds placeholders only.
2. With `RIDWIP_ENV=production`, the API refuses to start if any secret still has its development default (`Settings.assert_production_safe`).
3. The demo users (shared password, deterministic TOTP seeds) exist only in demonstration databases. `backend/app/seed_users.py` must never run against a pilot or production database.
4. Access to the vault is itself audited and reviewed quarterly.

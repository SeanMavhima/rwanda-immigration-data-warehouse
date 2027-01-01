# Logical backup of the RIDWIP warehouse on Windows (PowerShell 5.1+).
# Requires pg_dump on PATH. NOT EXECUTED in the prototype build environment (no client tools).
# Usage: .\deployment\backup\backup.ps1 [-Database ridwip_dw] [-BackupDir backups]
param(
    [string]$Database = $(if ($env:RIDWIP_DW_DB) { $env:RIDWIP_DW_DB } else { "ridwip_dw" }),
    [string]$BackupDir = "backups"
)
$ErrorActionPreference = "Stop"
$pgHost = if ($env:RIDWIP_PG_HOST) { $env:RIDWIP_PG_HOST } else { "localhost" }
$port = if ($env:RIDWIP_PG_PORT) { $env:RIDWIP_PG_PORT } else { "5432" }
$user = if ($env:RIDWIP_PG_SUPERUSER) { $env:RIDWIP_PG_SUPERUSER } else { "postgres" }
$stamp = (Get-Date).ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
New-Item -ItemType Directory -Force $BackupDir | Out-Null
$out = Join-Path $BackupDir "$($Database)_$stamp.dump"

& pg_dump --host $pgHost --port $port --username $user --format=custom --compress=6 `
          --no-owner --serializable-deferrable --file $out $Database
if ($LASTEXITCODE -ne 0) { throw "pg_dump failed with exit code $LASTEXITCODE" }
(Get-FileHash $out -Algorithm SHA256).Hash.ToLower() + "  " + (Split-Path $out -Leaf) |
    Out-File -Encoding ascii "$out.sha256"
Write-Output "backup written: $out ($([math]::Round((Get-Item $out).Length / 1MB, 1)) MB)"

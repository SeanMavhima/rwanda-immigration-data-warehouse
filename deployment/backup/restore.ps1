# Restore a backup into a NEW database and verify it (Windows).
# NOT EXECUTED in the prototype build environment (no client tools).
# Usage: .\deployment\backup\restore.ps1 -Dump backups\ridwip_dw_x.dump -Target ridwip_dw_restore
param([Parameter(Mandatory)] [string]$Dump, [Parameter(Mandatory)] [string]$Target)
$ErrorActionPreference = "Stop"
$pgHost = if ($env:RIDWIP_PG_HOST) { $env:RIDWIP_PG_HOST } else { "localhost" }
$port = if ($env:RIDWIP_PG_PORT) { $env:RIDWIP_PG_PORT } else { "5432" }
$user = if ($env:RIDWIP_PG_SUPERUSER) { $env:RIDWIP_PG_SUPERUSER } else { "postgres" }

if (Test-Path "$Dump.sha256") {
    $expected = (Get-Content "$Dump.sha256").Split(" ")[0]
    $actual = (Get-FileHash $Dump -Algorithm SHA256).Hash.ToLower()
    if ($expected -ne $actual) { throw "checksum mismatch: backup file is corrupt or altered" }
}
$sw = [Diagnostics.Stopwatch]::StartNew()
& createdb --host $pgHost --port $port --username $user $Target
if ($LASTEXITCODE -ne 0) { throw "createdb failed" }
& pg_restore --host $pgHost --port $port --username $user --dbname $Target --jobs 4 --exit-on-error $Dump
if ($LASTEXITCODE -ne 0) { throw "pg_restore failed" }
Write-Output "restored into $Target in $([math]::Round($sw.Elapsed.TotalSeconds)) s"
$source = if ($env:RIDWIP_DW_DB) { $env:RIDWIP_DW_DB } else { "ridwip_dw" }
& python (Join-Path $PSScriptRoot "verify_restore.py") $source $Target

# Windows browser verification for W01

Use the exact native draft commit from private coordination issue 2. This Windows gate uses the backend contract at `8f3f38284acab579bc6638ed89b4954490e5517b`. Linux and macOS retain the README Docker gate. Only synthetic data is permitted.

## Preflight in PowerShell

Run as a normal user in a clean checkout. Use Node 24 (Linux reference 24.24.0), pnpm 10.33.2 and the full EnvKit PostgreSQL 19 server distribution. Set the bin path explicitly. The doctor checks for matching PostgreSQL tools (major 17–19), prints the exact versions and checks the four loopback ports. Record the Windows build including any beta suffix. Windows compatibility still requires a successful run.

```powershell
$sha = '9b7de7c25de9fadbdd6203f1a3b73a1808a41071'
git fetch origin feat/tk-001-native-windows
if ($LASTEXITCODE -ne 0) { throw 'Fetch failed' }
git worktree add --detach ..\taukei-win-001 $sha
if ($LASTEXITCODE -ne 0) { throw 'Use a fresh worktree path or check handoff SHA' }
Set-Location ..\taukei-win-001
if ((git rev-parse HEAD) -ne $sha) { throw 'Check handoff SHA' }
$specPath = (Resolve-Path -LiteralPath 'openapi\taukei-v1.json' -ErrorAction Stop).Path
$bytes = [System.IO.File]::ReadAllBytes($specPath)
$normalized = [System.Collections.Generic.List[byte]]::new()
for ($i = 0; $i -lt $bytes.Length; $i++) {
  if ($bytes[$i] -eq 13 -and $i + 1 -lt $bytes.Length -and $bytes[$i + 1] -eq 10) { continue }
  $normalized.Add($bytes[$i])
}
$sha256 = [System.Security.Cryptography.SHA256]::Create()
try {
  $actual = ([System.BitConverter]::ToString($sha256.ComputeHash($normalized.ToArray())) -replace '-', '').ToLowerInvariant()
} finally {
  $sha256.Dispose()
}
if ($actual -ne 'b60b7995871bc5b77ca58d0da1854155075debbec795c79b9ff8e89b64bd9cb6') { throw 'OpenAPI SHA-256 mismatch' }
$actual
$env:TAUKEI_PG_BIN = '<absolute EnvKit PostgreSQL bin directory>'
node --version
pnpm --version
pnpm install --frozen-lockfile
if ($LASTEXITCODE -ne 0) { throw 'Install failed' }
pnpm build
if ($LASTEXITCODE -ne 0) { throw 'Build failed' }
node scripts/native.mjs doctor
if ($LASTEXITCODE -ne 0) { throw 'Preflight failed' }
node scripts/native.mjs smoke
if ($LASTEXITCODE -ne 0) { throw 'Smoke failed' }
```

Expected normalized OpenAPI SHA-256 is `b60b7995871bc5b77ca58d0da1854155075debbec795c79b9ff8e89b64bd9cb6`: the script hashes the original bytes after removing only the CR byte from each CRLF pair, so it matches both LF and `core.autocrlf=true` checkouts while still rejecting BOM, missing-final-newline or other content changes. Stop on a mismatch. If a port is occupied or server binaries are missing, report the conflict. Leave existing EnvKit services alone.

## What to verify

Each invocation creates fresh random directories under the user's temporary folder. Site A uses PostgreSQL 55431 and API 3101. Site B uses PostgreSQL 55432 and API 3102. Both listen only on 127.0.0.1. Each cluster has its own `taukei` database, owner, SCRAM credentials, signing key, worker, heartbeat and outbox. The launcher supplies `DATABASE_URL`, `AUTH_JWT_SECRET`, `API_HOST`, `PORT`, `INSTALLATION_ID`, `BRAND_NAME`, `WORKER_ID` and `WORKER_HEARTBEAT`. No connection string or existing data directory is required.

- Before seeding, the owner verifies the exact server data directory. A real app login must print `taukei|taukei_app|55431|f|f|f|f` and its 55432 equivalent. The flags cover superuser, database creation, role creation and direct payment writes.
- Both sites use matching cashier, shift and checkout IDs. Local requests succeed. Foreign reads and writes must return 401 in both directions. Concurrent first submissions agree. Null modifiers return 400 and rollback leaves eight table counts unchanged.
- A loopback proxy receives the committed RM15 result and drops the downstream socket. Checkout lookup and retries must return the original receipt with RM5 change. SQL verifies one payment, one receipt and one matching RM15 reconciliation row. A reporting endpoint remains outside this proof.
- Each published order's job ID must appear in its own worker output only. The opposite outbox must lack that order. Require `Native A/B passed`, two `Removed` lines and exit code zero.

## Browser work and teardown

After a passing Windows smoke run, use `node scripts/native.mjs up` in a dedicated terminal. It repeats the checks and keeps both sites running. Point the frontend development proxy at `http://127.0.0.1:3101/api/v1` or port 3102. Each temporary directory has its own one-hour `cashier.token` for local Bearer authentication. Keep tokens out of logs, source control and reports. Restart for fresh fixtures and tokens.

Press Ctrl+C once and wait for both `Removed` lines. The launcher stops only its own Node children and the two clusters it created. If interrupted forcibly, inspect the printed directories individually. Verify the exact directory and matching process using `& "$env:TAUKEI_PG_BIN\pg_ctl.exe" status -D '<printed directory>\data'` before using `stop -m fast -w` with the same `-D` path. Remove only the confirmed, stopped run directories. Never use wildcard deletion or stop all PostgreSQL processes.

Report SHA, checksum, tool versions, pre-seed checks, smoke output, cleanup and any gaps in private issue 2. Redact personal paths and secrets. Keep browser retry evidence separate from this server test.

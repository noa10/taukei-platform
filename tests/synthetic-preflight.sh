# Shared dependency preflight for synthetic PostgreSQL and HTTPS suites.
# Source this file with `set -euo pipefail` active, then call the needed check.
# When TAUKEI_PG_BIN is set it must contain the complete PostgreSQL 18+ toolset;
# it is validated and prepended to PATH so env -i re-exec preserves it.

synthetic_fail() {
  printf 'Synthetic suite dependency error: %s\n' "$*" >&2
  return 1
}

require_synthetic_node() {
  local output major
  if ! command -v node >/dev/null 2>&1; then
    synthetic_fail "missing required synthetic dependency 'node' (Node 24+) on PATH"
    return 1
  fi
  if ! output=$(node --version 2>&1); then
    synthetic_fail "cannot run node --version: $output"
    return 1
  fi
  major=$(printf '%s\n' "$output" | sed -n 's/^v\([0-9][0-9]*\)\..*/\1/p')
  if [[ -z $major ]]; then
    synthetic_fail "cannot parse Node version from: $output (Node 24+ required)"
    return 1
  fi
  if (( major < 24 )); then
    synthetic_fail "node reports $output; synthetic suites require Node 24 or newer"
    return 1
  fi
}

synthetic_pg_version() {
  local tool=$1 output version
  if ! output=$("$tool" --version 2>&1); then
    synthetic_fail "cannot run $tool --version: $output"
    return 1
  fi
  version=$(printf '%s\n' "$output" | sed -n 's/.*(PostgreSQL) \([0-9][0-9]*\).*/\1/p' | head -n 1)
  if [[ -z $version ]]; then
    synthetic_fail "cannot parse $tool version from: $output"
    return 1
  fi
  printf '%s\n' "$version"
}

require_synthetic_pg_tools() {
  local tool version pg_dir=
  if [[ -n ${TAUKEI_PG_BIN:-} ]]; then
    if [[ ! -d $TAUKEI_PG_BIN ]]; then
      synthetic_fail "TAUKEI_PG_BIN is not a directory: $TAUKEI_PG_BIN"
      return 1
    fi
    if ! pg_dir=$(cd "$TAUKEI_PG_BIN" && pwd -P); then
      synthetic_fail "cannot resolve TAUKEI_PG_BIN: $TAUKEI_PG_BIN"
      return 1
    fi
    for tool in initdb pg_ctl postgres psql pg_isready; do
      if [[ ! -x $pg_dir/$tool ]]; then
        synthetic_fail "TAUKEI_PG_BIN ($pg_dir) is missing executable '$tool'; expected a PostgreSQL 18+ bin directory containing initdb, pg_ctl, postgres, psql and pg_isready"
        return 1
      fi
    done
    PATH="$pg_dir:$PATH"
    export PATH
  fi
  for tool in initdb pg_ctl postgres psql pg_isready; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      if [[ -n $pg_dir ]]; then
        synthetic_fail "TAUKEI_PG_BIN ($pg_dir) does not provide '$tool' on PATH after validation"
      else
        synthetic_fail "missing PostgreSQL 18+ tool '$tool' on PATH; install PostgreSQL 18+ or set TAUKEI_PG_BIN to its bin directory"
      fi
      return 1
    fi
  done
  for tool in initdb pg_ctl postgres psql pg_isready; do
    if ! version=$(synthetic_pg_version "$tool"); then
      return 1
    fi
    if (( version < 18 )); then
      synthetic_fail "$tool reports PostgreSQL $version; synthetic suites require PostgreSQL 18 or newer. Set TAUKEI_PG_BIN to a PostgreSQL 18+ bin directory or put it first on PATH"
      return 1
    fi
  done
  for tool in rg perl openssl; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      synthetic_fail "missing required synthetic dependency '$tool' on PATH"
      return 1
    fi
  done
  require_synthetic_node || return 1
}

require_synthetic_browser_tools() {
  local web_dir candidate
  require_synthetic_node || return 1
  if ! web_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/../apps/web" && pwd -P); then
    synthetic_fail "synthetic manager browser suite requires apps/web workspace dependencies (run pnpm install --frozen-lockfile)"
    return 1
  fi
  if ! (cd "$web_dir" && node -e "require.resolve('playwright-core');require.resolve('vite')") >/dev/null 2>&1; then
    synthetic_fail "synthetic manager browser suite requires 'playwright-core' and 'vite' under apps/web (run pnpm install --frozen-lockfile)"
    return 1
  fi
  case $(uname -s) in
    Darwin) candidate="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" ;;
    Linux) candidate="/opt/google/chrome/chrome" ;;
    *)
      synthetic_fail "synthetic manager browser suite is unsupported on $(uname -s); Playwright channel 'chrome' requires macOS or Linux"
      return 1
      ;;
  esac
  if [[ ! -x $candidate ]]; then
    synthetic_fail "synthetic manager browser suite requires Google Chrome stable for Playwright channel 'chrome' at $candidate"
    return 1
  fi
}

require_synthetic_docker_tools() {
  local tool
  for tool in docker; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      synthetic_fail "missing required Docker synthetic dependency '$tool' on PATH"
      return 1
    fi
  done
  require_synthetic_node || return 1
  if ! docker image inspect postgres:18 >/dev/null 2>&1; then
    synthetic_fail "Docker is unavailable or the local postgres:18 image is missing; these suites use --pull=never and never pull images. Start Docker and make postgres:18 available locally"
    return 1
  fi
}

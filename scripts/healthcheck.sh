#!/usr/bin/env bash
# =============================================================================
# healthcheck.sh - Bhoomi Web server health check
# -----------------------------------------------------------------------------
# Checks: disk usage (/), memory usage, CPU load, and whether the app answers
# on /health. Every result is logged with an ISO-8601 timestamp. Threshold
# breaches are logged as WARN/CRIT and make the script exit non-zero so cron
# or systemd timers can alert.
#
# Exit codes: 0 = OK, 1 = WARN, 2 = CRIT
#
# Usage:
#   /opt/bhoomi-web/scripts/healthcheck.sh
#   /opt/bhoomi-web/scripts/healthcheck.sh --quiet      # only write to log
#   /opt/bhoomi-web/scripts/healthcheck.sh --no-color
#
# Tunables (environment or /etc/bhoomi-web/healthcheck.env):
#   HEALTH_URL           default https://127.0.0.1/health  (http://127.0.0.1:3000/health)
#   DISK_WARN/CRIT       % used on /                (default 80 / 90)
#   MEM_WARN/CRIT        % used RAM                 (default 80 / 90)
#   CPU_WARN/CRIT        1-min load per CPU core    (default 1.0 / 2.0)
#   HEALTH_TIMEOUT       curl timeout seconds       (default 5)
#   LOG_FILE             default /var/log/bhoomi-web/healthcheck.log
# =============================================================================
set -uo pipefail

SCRIPT_NAME="$(basename "$0")"
readonly SCRIPT_NAME

# --- Defaults ---------------------------------------------------------------
: "${HEALTH_URL:=http://127.0.0.1:3000/health}"
: "${DISK_PATH:=/}"
: "${DISK_WARN:=80}"
: "${DISK_CRIT:=90}"
: "${MEM_WARN:=80}"
: "${MEM_CRIT:=90}"
: "${CPU_WARN:=1.0}"
: "${CPU_CRIT:=2.0}"
: "${HEALTH_TIMEOUT:=5}"
: "${LOG_FILE:=/var/log/bhoomi-web/healthcheck.log}"

# Optional config file (does not exist in the repo, created on the server).
if [[ -r /etc/bhoomi-web/healthcheck.env ]]; then
  # shellcheck disable=SC1091
  source /etc/bhoomi-web/healthcheck.env
fi

QUIET=0
for arg in "$@"; do
  case "$arg" in
    --quiet|-q)      QUIET=1 ;;
    --no-color)      NO_COLOR=1 ;;
    -h|--help)       sed -n '2,28p' "$0"; exit 0 ;;
    *) echo "$SCRIPT_NAME: unknown option '$arg' (try --help)" >&2; exit 64 ;;
  esac
done

# --- Logging ----------------------------------------------------------------
if [[ -n "${NO_COLOR:-}" || ! -t 1 ]]; then
  C_OK=''; C_WARN=''; C_CRIT=''; C_RESET=''
else
  C_OK=$'\e[32m'; C_WARN=$'\e[33m'; C_CRIT=$'\e[31m'; C_RESET=$'\e[0m'
fi

ensure_log_dir() {
  local dir
  dir="$(dirname "$LOG_FILE")"
  if [[ ! -d "$dir" ]]; then
    mkdir -p "$dir" 2>/dev/null || { LOG_FILE="/tmp/bhoomi-healthcheck.log"; return; }
  fi
  [[ -w "$LOG_FILE" || -w "$dir" ]] || LOG_FILE="/tmp/bhoomi-healthcheck.log"
}

emit() { # emit <LEVEL> <message>
  local level="$1"; shift
  local ts color
  ts="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
  case "$level" in
    OK)   color="$C_OK" ;;
    WARN) color="$C_WARN" ;;
    CRIT) color="$C_CRIT" ;;
    *)    color="" ;;
  esac
  printf '%s [%-4s] %s\n' "$ts" "$level" "$*" >>"$LOG_FILE" 2>/dev/null || true
  if [[ "$QUIET" -eq 0 ]]; then
    printf '%s %s[%-4s]%s %s\n' "$ts" "$color" "$level" "$C_RESET" "$*"
  fi
}

# Global status: 0 OK, 1 WARN, 2 CRIT
STATUS=0
bump() { # bump <0|1|2>
  local lvl="$1"
  (( lvl > STATUS )) && STATUS="$lvl"
  return 0
}

# --- Helper: numeric compare without bc --------------------------------------
# Usage: fcmp <a> <b>  -> exit 0 when a >= b
fcmp() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a + 0 >= b + 0) }'; }

# --- Checks -----------------------------------------------------------------
check_disk() {
  local pct
  pct="$(df -P "$DISK_PATH" 2>/dev/null | awk 'NR==2 { gsub(/%/,"",$5); print $5 }')" || pct=""
  if [[ -z "$pct" || ! "$pct" =~ ^[0-9]+$ ]]; then
    emit WARN "disk: could not read usage for $DISK_PATH"
    bump 1; return
  fi
  if fcmp "$pct" "$DISK_CRIT"; then
    emit CRIT "disk: ${pct}% used on $DISK_PATH (crit >= ${DISK_CRIT}%)"
    bump 2
  elif fcmp "$pct" "$DISK_WARN"; then
    emit WARN "disk: ${pct}% used on $DISK_PATH (warn >= ${DISK_WARN}%)"
    bump 1
  else
    emit OK "disk: ${pct}% used on $DISK_PATH"
  fi
}

check_memory() {
  local total avail used_pct
  read -r total avail < <(awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} END{print t, a}' /proc/meminfo)
  if [[ -z "${total:-}" || -z "${avail:-}" || "$total" -eq 0 ]]; then
    emit WARN "memory: could not read /proc/meminfo"
    bump 1; return
  fi
  used_pct="$(awk -v t="$total" -v a="$avail" 'BEGIN { printf "%d", ((t - a) / t) * 100 }')"
  local used_gb total_gb
  used_gb="$(awk -v t="$total" -v a="$avail" 'BEGIN { printf "%.1f", (t - a) / 1048576 }')"
  total_gb="$(awk -v t="$total" 'BEGIN { printf "%.1f", t / 1048576 }')"
  if fcmp "$used_pct" "$MEM_CRIT"; then
    emit CRIT "memory: ${used_pct}% used (${used_gb}/${total_gb} GiB, crit >= ${MEM_CRIT}%)"
    bump 2
  elif fcmp "$used_pct" "$MEM_WARN"; then
    emit WARN "memory: ${used_pct}% used (${used_gb}/${total_gb} GiB, warn >= ${MEM_WARN}%)"
    bump 1
  else
    emit OK "memory: ${used_pct}% used (${used_gb}/${total_gb} GiB)"
  fi
}

check_cpu() {
  local cores load1 per_core
  cores="$(nproc 2>/dev/null || echo 1)"
  load1="$(awk '{print $1}' /proc/loadavg)"
  per_core="$(awk -v l="$load1" -v c="$cores" 'BEGIN { printf "%.2f", l / c }')"
  if fcmp "$per_core" "$CPU_CRIT"; then
    emit CRIT "cpu: load1=${load1} on ${cores} cores (${per_core}/core, crit >= ${CPU_CRIT})"
    bump 2
  elif fcmp "$per_core" "$CPU_WARN"; then
    emit WARN "cpu: load1=${load1} on ${cores} cores (${per_core}/core, warn >= ${CPU_WARN})"
    bump 1
  else
    emit OK "cpu: load1=${load1} on ${cores} cores (${per_core}/core)"
  fi
}

check_app() {
  local body code rc
  # -k: the TLS cert is self-signed on this box. Never fails on 5xx, we inspect it.
  body="$(curl -sk --max-time "$HEALTH_TIMEOUT" -o - -w '\n%{http_code}' "$HEALTH_URL" 2>/dev/null)"
  rc=$?
  if [[ $rc -ne 0 ]]; then
    local reason
    case "$rc" in
      7)  reason="connection refused" ;;
      6)  reason="could not resolve host" ;;
      28) reason="timeout after ${HEALTH_TIMEOUT}s" ;;
      35) reason="TLS handshake failed" ;;
      *)  reason="curl exit code $rc" ;;
    esac
    emit CRIT "app: $HEALTH_URL unreachable ($reason)"
    bump 2; return
  fi
  code="$(printf '%s' "$body" | tail -n1)"
  if [[ "$code" != 200 ]]; then
    emit CRIT "app: $HEALTH_URL returned HTTP $code (expected 200)"
    bump 2; return
  fi
  if ! printf '%s' "$body" | head -n -1 | grep -q '"status"[[:space:]]*:[[:space:]]*"ok"'; then
    emit CRIT "app: $HEALTH_URL returned 200 but body is not status=ok"
    bump 2; return
  fi
  emit OK "app: $HEALTH_URL -> HTTP 200 status=ok"
}

check_units() {
  # systemd is optional (the script also works in containers / on other hosts).
  command -v systemctl >/dev/null 2>&1 || return 0
  [[ -d /run/systemd/system ]] || return 0
  local unit state
  for unit in nginx bhoomi-web; do
    state="$(systemctl is-active "$unit" 2>/dev/null || true)"
    if [[ "$state" == "active" ]]; then
      emit OK "service: $unit is active"
    else
      emit CRIT "service: $unit is ${state:-unknown}"
      bump 2
    fi
  done
}

# --- Main -------------------------------------------------------------------
ensure_log_dir
emit INFO "--- healthcheck start (host=$(hostname), url=$HEALTH_URL) ---"
check_disk
check_memory
check_cpu
check_app
check_units

case "$STATUS" in
  0) emit OK   "result: OK";              exit 0 ;;
  1) emit WARN "result: WARN (exit 1)";   exit 1 ;;
  *) emit CRIT "result: CRIT (exit 2)";   exit 2 ;;
esac

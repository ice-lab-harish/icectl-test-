#!/usr/bin/env bash
# Host health check for icectl (from Task 8's healthcheck.sh).
# Settings: ICECTL_WARN_THRESHOLD, ICECTL_CRIT_THRESHOLD, ICECTL_HEALTH_SERVICES,
#   ICECTL_HEALTH_PORTS, ICECTL_HEALTH_CHECK_URL, ICECTL_REPORT_FILE
# Test overrides: ICECTL_MEMINFO, ICECTL_LOADAVG, ICECTL_CPU_COUNT

health_help() {
  cat <<'HELP'
icectl health - Check host health

USAGE:
  icectl health [OPTIONS]

OPTIONS:
  -w, --warn N       Warning threshold in percent, 1-100 (default: 80)
  -c, --crit N       Critical threshold in percent, 1-100 (default: 90)
  --json             Print the result as JSON instead of a table
  --report [FILE]    Also write an HTML report (default: ICECTL_REPORT_FILE)
  --skip-updates     Skip the (slow) security-updates check
  -h, --help         Show this help

CHECKS:
  disk (per mount), memory, load, services, TCP ports, local URL, updates.
  Services, ports and URL come from ICECTL_HEALTH_SERVICES, _PORTS, _CHECK_URL.
  --dry-run prints results but does not write the HTML report.

EXIT CODES:
  0 all OK   1 warnings   2 critical   64 usage error

EXAMPLES:
  icectl health --skip-updates
  icectl health --json | jq .summary
  icectl health -w 70 -c 85 --report /tmp/health.html
HELP
}

HEALTH_RESULTS=()
HEALTH_OK=0
HEALTH_WARN=0
HEALTH_CRIT=0

# health_record STATUS NAME DETAIL
health_record() {
  HEALTH_RESULTS+=("$1"$'\t'"$2"$'\t'"$3")
  case "$1" in
    OK) ((HEALTH_OK += 1)) ;;
    WARN) ((HEALTH_WARN += 1)) ;;
    CRIT) ((HEALTH_CRIT += 1)) ;;
  esac
}

# health_status_for PCT WARN CRIT -> OK | WARN | CRIT (>= is inclusive)
health_status_for() {
  local pct="$1" warn="$2" crit="$3"
  if ((pct >= crit)); then
    echo CRIT
  elif ((pct >= warn)); then
    echo WARN
  else
    echo OK
  fi
}

# health_valid_thresholds WARN CRIT: integers 1-100, WARN < CRIT
health_valid_thresholds() {
  [[ "$1" =~ ^[0-9]+$ && "$2" =~ ^[0-9]+$ ]] || return 1
  (($1 >= 1 && $1 <= 100 && $2 >= 1 && $2 <= 100 && $1 < $2))
}

# health_exit_code -> 2 if any CRIT, 1 if any WARN, else 0
health_exit_code() {
  if ((HEALTH_CRIT > 0)); then
    echo 2
  elif ((HEALTH_WARN > 0)); then
    echo 1
  else
    echo 0
  fi
}

health_check_disk() {
  local usage mount pct
  while read -r usage mount; do
    [[ "$usage" =~ ^[0-9]+%$ ]] || continue
    pct="${usage%\%}"
    health_record "$(health_status_for "$pct" "$1" "$2")" "Disk $mount" "${pct}% used"
  done < <(df --output=pcent,target -x tmpfs -x devtmpfs -x squashfs -x efivarfs 2>/dev/null | tail -n +2)
}

health_check_memory() {
  local f="${ICECTL_MEMINFO:-/proc/meminfo}" total="" avail="" used
  if [[ -r "$f" ]]; then
    read -r total avail < <(awk '/MemTotal:/{t=$2} /MemAvailable:/{a=$2} END{print t, a}' "$f")
  fi
  if [[ ! "$total" =~ ^[0-9]+$ || ! "$avail" =~ ^[0-9]+$ ]] || ((total == 0)); then
    health_record CRIT "Memory" "Unable to read memory information"
    return
  fi
  used=$((100 - avail * 100 / total))
  health_record "$(health_status_for "$used" "$1" "$2")" "Memory" \
    "${used}% used; $((100 - used))% available"
}

health_check_load() {
  local f="${ICECTL_LOADAVG:-/proc/loadavg}" load5="" cpus pct
  [[ -r "$f" ]] && read -r _ load5 _ <"$f"
  cpus="${ICECTL_CPU_COUNT:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)}"
  if [[ ! "$load5" =~ ^[0-9]+([.][0-9]+)?$ || ! "$cpus" =~ ^[0-9]+$ ]] || ((cpus < 1)); then
    health_record CRIT "Load" "Unable to read load average or CPU count"
    return
  fi
  pct="$(awk -v a="$load5" -v c="$cpus" 'BEGIN { printf "%d", a / c * 100 }')"
  health_record "$(health_status_for "$pct" "$1" "$2")" "Load" \
    "5-min load $load5; CPUs $cpus; load/CPU ${pct}%"
}

health_check_services() {
  local svc state
  for svc in ${ICECTL_HEALTH_SERVICES:-nginx acme-app ssh cron}; do
    if ! command_exists systemctl; then
      health_record WARN "Service $svc" "systemctl is unavailable"
      continue
    fi
    state="$(systemctl is-active "$svc" 2>/dev/null || true)"
    if [[ "$state" == active ]]; then
      health_record OK "Service $svc" "state: active"
    else
      health_record CRIT "Service $svc" "state: ${state:-unknown}"
    fi
  done
}

health_check_ports() {
  local port listening
  if ! command_exists ss; then
    health_record WARN "Ports" "ss is unavailable; cannot check listening ports"
    return
  fi
  listening="$(ss -ltnH 2>/dev/null | awk '{print $4}')"
  for port in ${ICECTL_HEALTH_PORTS:-80 22}; do
    if [[ ! "$port" =~ ^[0-9]+$ ]]; then
      health_record WARN "Port $port" "Invalid port in configuration"
    elif grep -Eq "[:.]${port}\$" <<<"$listening"; then
      health_record OK "Port $port" "TCP port is listening"
    else
      health_record CRIT "Port $port" "TCP port is not listening"
    fi
  done
}

health_check_url() {
  local url="${ICECTL_HEALTH_CHECK_URL:-http://127.0.0.1/}" code
  if ! command_exists curl; then
    health_record WARN "URL $url" "curl is unavailable; cannot check URL"
    return
  fi
  code="$(curl -s -o /dev/null --max-time 5 -w '%{http_code}' "$url" 2>/dev/null || true)"
  if [[ "$code" == 200 ]]; then
    health_record OK "URL $url" "HTTP status 200"
  elif [[ "$code" =~ ^[0-9]{3}$ && "$code" != 000 ]]; then
    health_record WARN "URL $url" "HTTP status $code (expected 200)"
  else
    health_record CRIT "URL $url" "No valid HTTP response (status ${code:-unknown})"
  fi
}

health_check_updates() {
  local n
  if ! command_exists apt; then
    health_record WARN "Security updates" "APT is unavailable; check skipped"
    return
  fi
  n="$(apt list --upgradable 2>/dev/null | grep -ci security || true)"
  if ((n > 0)); then
    health_record WARN "Security updates" "$n security-related upgrade(s) listed"
  else
    health_record OK "Security updates" "None listed (APT metadata may be stale)"
  fi
}

health_print_table() {
  local item status name detail
  printf '%-6s | %-26s | %s\n' STATUS CHECK DETAIL
  printf '%s\n' '------------------------------------------------------------------'
  for item in "${HEALTH_RESULTS[@]}"; do
    IFS=$'\t' read -r status name detail <<<"$item"
    printf '%-6s | %-26s | %s\n' "$status" "$name" "$detail"
  done
  printf '\nSummary: OK=%d WARN=%d CRIT=%d\n' "$HEALTH_OK" "$HEALTH_WARN" "$HEALTH_CRIT"
}

health_print_json() {
  printf '%s\n' "${HEALTH_RESULTS[@]}" |
    jq -Rn --arg host "$(hostname)" \
      --argjson ok "$HEALTH_OK" --argjson warn "$HEALTH_WARN" --argjson crit "$HEALTH_CRIT" \
      '{host: $host, summary: {ok: $ok, warn: $warn, crit: $crit},
        checks: [inputs | split("\t") | {status: .[0], name: .[1], detail: .[2]}]}'
}

health_write_report() {
  local file="$1" item status name detail
  {
    printf '<!doctype html>\n<html lang="en"><head><meta charset="utf-8">\n'
    printf '<title>Server Health Check</title>\n<style>\n'
    printf 'body{font-family:Arial,sans-serif;margin:2rem}table{border-collapse:collapse;width:100%%}\n'
    printf 'th,td{border:1px solid #ccc;padding:.5rem;text-align:left}th{background:#eee}\n'
    printf '.OK{color:#176b2c}.WARN{color:#8a5b00}.CRIT{color:#a40000}\n</style></head><body>\n'
    printf '<h1>Server Health Check</h1>\n<p>Host: %s</p>\n' "$(_html_escape "$(hostname)")"
    printf '<table><thead><tr><th>Status</th><th>Check</th><th>Details</th></tr></thead><tbody>\n'
    for item in "${HEALTH_RESULTS[@]}"; do
      IFS=$'\t' read -r status name detail <<<"$item"
      printf '<tr><td class="%s">%s</td><td>%s</td><td>%s</td></tr>\n' \
        "$status" "$status" "$(_html_escape "$name")" "$(_html_escape "$detail")"
    done
    printf '</tbody></table>\n<p>Summary: OK=%d WARN=%d CRIT=%d</p>\n</body></html>\n' \
      "$HEALTH_OK" "$HEALTH_WARN" "$HEALTH_CRIT"
  } >"$file" 2>/dev/null || {
    log_warn "Could not write HTML report to $file"
    return 1
  }
  log_info "HTML report written to $file"
}

cmd_health() {
  local warn="${ICECTL_WARN_THRESHOLD:-80}" crit="${ICECTL_CRIT_THRESHOLD:-90}"
  local json=0 report=0 report_file="" skip_updates=0

  while (($# > 0)); do
    case "$1" in
      -h | --help)
        health_help
        return 0
        ;;
      -w | --warn | -c | --crit)
        if (($# < 2)); then
          log_error "Option $1 requires a value."
          return 64
        fi
        case "$1" in -w | --warn) warn="$2" ;; *) crit="$2" ;; esac
        shift
        ;;
      --json) json=1 ;;
      --skip-updates) skip_updates=1 ;;
      --report)
        report=1
        if [[ -n "${2:-}" && "$2" != -* ]]; then
          report_file="$2"
          shift
        fi
        ;;
      *)
        log_error "Unknown argument: $1"
        return 64
        ;;
    esac
    shift
  done

  if ! health_valid_thresholds "$warn" "$crit"; then
    log_error "Thresholds must be integers 1-100, with warn lower than crit."
    return 64
  fi

  HEALTH_RESULTS=()
  HEALTH_OK=0 HEALTH_WARN=0 HEALTH_CRIT=0
  log_debug "Thresholds: warn=$warn crit=$crit"

  health_check_disk "$warn" "$crit"
  health_check_memory "$warn" "$crit"
  health_check_load "$warn" "$crit"
  health_check_services
  health_check_ports
  health_check_url
  ((skip_updates == 1)) || health_check_updates

  if ((json == 1)); then health_print_json; else health_print_table; fi

  if ((report == 1)); then
    report_file="${report_file:-${ICECTL_REPORT_FILE:-/var/www/html/health.html}}"
    if [[ "${ICECTL_DRY_RUN:-0}" == 1 ]]; then
      log_info "DRY-RUN: Would write HTML report to $report_file"
    else
      health_write_report "$report_file" || true
    fi
  fi
  return "$(health_exit_code)"
}

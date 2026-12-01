#!/usr/bin/env bash
# Log analysis commands for icectl.
# Settings: ICECTL_ERROR_THRESHOLD, WEBHOOK_URL, ICECTL_ALERT_LOG, ICECTL_RETRY_SLEEP

logs_help() {
  cat <<'HELP'
icectl logs - Log analysis commands

USAGE:
  icectl logs analyze -f FILE [OPTIONS]

OPTIONS:
  -f, --file FILE          Access log to analyze (required)
  -d, --date YYYY-MM-DD    Day to analyze (default: yesterday)
  -o, --output FORMAT      text (default), json or html; report goes to stdout
  -t, --threshold N        5xx alert threshold in percent, 0-100 (default: 5)
  -h, --help               Show this help

ALERTS:
  If the 5xx rate is strictly above the threshold, a message is POSTed to
  WEBHOOK_URL (3 attempts). With --dry-run no alert is sent.
  Failed deliveries are recorded in ICECTL_ALERT_LOG
  (default: ~/.local/state/icectl/alerts.log).

EXIT CODES:
  0 ok   1 runtime error   2 usage error   3 alert delivery failed

EXAMPLES:
  icectl logs analyze -f access.log -d 2026-10-20
  icectl logs analyze -f access.log -d 2026-10-20 -o json | jq .
HELP
}

alert_log_path() {
  echo "${ICECTL_ALERT_LOG:-${HOME:-/tmp}/.local/state/icectl/alerts.log}"
}

alert_log_write() {
  local f
  f="$(alert_log_path)"
  ensure_dir "$(dirname -- "$f")" || return 0
  printf '[%(%Y-%m-%d %H:%M:%S)T] ERROR: %s\n' -1 "$*" >>"$f"
}

send_alert() {
  local message="$1" attempt=1 max=3 payload
  if [[ -z "${WEBHOOK_URL:-}" ]]; then
    alert_log_write "WEBHOOK_URL is not configured. $message"
    log_error "WEBHOOK_URL is not configured."
    return 1
  fi
  payload="$(jq -n --arg message "$message" '{message: $message}')"
  while ((attempt <= max)); do
    if curl --fail --silent --show-error --max-time 10 \
      -H "Content-Type: application/json" -d "$payload" "$WEBHOOK_URL" >/dev/null; then
      log_info "Alert sent successfully."
      return 0
    fi
    alert_log_write "Alert delivery failed (attempt $attempt/$max): $message"
    if ((attempt < max)); then sleep "$((attempt * ${ICECTL_RETRY_SLEEP:-1}))"; fi
    ((attempt += 1))
  done
  log_error "Alert delivery failed after $max attempts."
  return 1
}

# valid_date YYYY-MM-DD: real calendar date?
valid_date() {
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] &&
    [[ "$(date -d "$1" +%F 2>/dev/null)" == "$1" ]]
}

# valid_threshold N: number in 0..100
valid_threshold() {
  [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]] &&
    awk -v t="$1" 'BEGIN { exit !(t >= 0 && t <= 100) }'
}

# calc_rate PART TOTAL -> percentage with 2 decimals (0.00 when TOTAL is 0)
calc_rate() {
  awk -v p="$1" -v t="$2" 'BEGIN { if (t > 0) printf "%.2f", p / t * 100; else printf "0.00" }'
}

# exceeds_threshold RATE THRESHOLD: true only when RATE > THRESHOLD
exceeds_threshold() {
  awk -v r="$1" -v t="$2" 'BEGIN { exit !(r > t) }'
}

_html_escape() {
  local v="$1"
  v="${v//&/&amp;}"
  v="${v//</&lt;}"
  v="${v//>/&gt;}"
  v="${v//\"/&quot;}"
  printf '%s' "$v"
}

# _sorted_top10 ARRAYNAME -> "count<TAB>key" lines, highest first
_sorted_top10() {
  local -n _arr="$1"
  local k
  for k in "${!_arr[@]}"; do printf '%s\t%s\n' "${_arr[$k]}" "$k"; done |
    sort -t$'\t' -k1,1nr -k2,2 | head -10
}

print_top10() {
  local count name
  _sorted_top10 "$1" | while IFS=$'\t' read -r count name; do
    printf '%-10s %s\n' "$count" "$name"
  done
}

html_rows() {
  local count name
  _sorted_top10 "$1" | while IFS=$'\t' read -r count name; do
    printf '        <tr><td>%s</td><td>%s</td></tr>\n' "$(_html_escape "$name")" "$count"
  done
}

# map_json ARRAYNAME -> JSON object {key: count}; {} when empty
map_json() {
  local -n _m="$1"
  local k
  for k in "${!_m[@]}"; do printf '%s\t%s\n' "$k" "${_m[$k]}"; done |
    jq -Rn '[inputs | split("\t") | {key: .[0], value: (.[1] | tonumber)}] | from_entries'
}

logs_analyze() {
  local log_file="" day="" format="text"
  local threshold="${ICECTL_ERROR_THRESHOLD:-5}"

  while (($# > 0)); do
    case "$1" in
      -h | --help)
        logs_help
        return 0
        ;;
      -f | --file | -d | --date | -o | --output | -t | --threshold)
        if (($# < 2)); then
          log_error "Option $1 requires a value."
          return 2
        fi
        case "$1" in
          -f | --file) log_file="$2" ;;
          -d | --date) day="$2" ;;
          -o | --output) format="$2" ;;
          *) threshold="$2" ;;
        esac
        shift 2
        ;;
      --file=*) log_file="${1#*=}" && shift ;;
      --date=*) day="${1#*=}" && shift ;;
      --output=*) format="${1#*=}" && shift ;;
      --threshold=*) threshold="${1#*=}" && shift ;;
      *)
        log_error "Unknown argument: $1"
        return 2
        ;;
    esac
  done

  if ! require_arg "$log_file" "log file (-f)"; then
    logs_help >&2
    return 2
  fi
  if [[ ! -f "$log_file" || ! -r "$log_file" ]]; then
    log_error "Log file not found or not readable: $log_file"
    return 2
  fi
  if [[ ! -s "$log_file" ]]; then
    log_error "Log file is empty: $log_file"
    return 2
  fi
  if [[ -n "$day" ]] && ! valid_date "$day"; then
    log_error "Invalid date. Use YYYY-MM-DD."
    return 2
  fi
  if [[ ! "$format" =~ ^(text|json|html)$ ]]; then
    log_error "Invalid output format: $format (use text, json or html)"
    return 2
  fi
  if ! valid_threshold "$threshold"; then
    log_error "Threshold must be a number between 0 and 100."
    return 2
  fi
  require_command jq || return 1

  [[ -n "$day" ]] || day="$(date -d yesterday +%F)"
  local log_date
  log_date="$(date -d "$day" +%d/%b/%Y)"
  log_info "Analyzing $log_file for $day (format=$format, threshold=$threshold%)"

  local -A status_count=() ip_count=() path_count=() hour_count=()
  local total=0 errors=0 server_errors=0
  local ip ts path status hour

  while read -r ip _ _ ts _ _ path _ status _; do
    ts="${ts#\[}"
    [[ "$ts" == "$log_date"* ]] || continue
    if [[ ! "$status" =~ ^[0-9]{3}$ ]]; then
      log_debug "Skipping line with bad status: $ip $path"
      continue
    fi
    ((total += 1))
    status_count[$status]=$((${status_count[$status]:-0} + 1))
    ip_count[$ip]=$((${ip_count[$ip]:-0} + 1))
    path_count[$path]=$((${path_count[$path]:-0} + 1))
    ((status >= 400)) && ((errors += 1))
    ((status >= 500)) && ((server_errors += 1))
    hour="${ts#*:}"
    hour="${hour%%:*}"
    hour_count[$hour]=$((${hour_count[$hour]:-0} + 1))
  done <"$log_file"

  local error_rate server_rate
  error_rate="$(calc_rate "$errors" "$total")"
  server_rate="$(calc_rate "$server_errors" "$total")"

  local rc=0
  if exceeds_threshold "$server_rate" "$threshold"; then
    local msg="ALERT: 5xx error rate is ${server_rate}% on ${day}. Threshold: ${threshold}%."
    if [[ "${ICECTL_DRY_RUN:-0}" == "1" ]]; then
      log_info "DRY-RUN: Would send alert: $msg"
    else
      send_alert "$msg" || rc=3
    fi
  else
    log_info "5xx error rate is within the configured threshold."
  fi

  local busiest_hour="N/A" busiest_count=0 line
  if ((total > 0)); then
    line="$(_sorted_top10 hour_count | head -1)"
    busiest_count="${line%%$'\t'*}"
    busiest_hour="${line#*$'\t'}"
  fi

  case "$format" in
    text)
      echo "===== TRAFFIC SUMMARY ====="
      echo "Analysis date: $day"
      echo "Total requests: $total"
      echo "Error requests: $errors"
      echo "Error rate: $error_rate%"
      echo "5xx errors: $server_errors"
      echo "5xx error rate: $server_rate%"
      echo "Busiest hour: $busiest_hour"
      echo "Requests during busiest hour: $busiest_count"
      echo
      echo "===== TOP 10 STATUS CODES ====="
      print_top10 status_count
      echo
      echo "===== TOP 10 IP ADDRESSES ====="
      print_top10 ip_count
      echo
      echo "===== TOP 10 REQUEST PATHS ====="
      print_top10 path_count
      ;;
    json)
      jq -n \
        --arg date "$day" \
        --argjson total "$total" \
        --argjson errors "$errors" \
        --arg error_rate "$error_rate" \
        --argjson server_errors "$server_errors" \
        --arg server_rate "$server_rate" \
        --arg busiest_hour "$busiest_hour" \
        --argjson busiest_count "$busiest_count" \
        --argjson status "$(map_json status_count)" \
        --argjson ips "$(map_json ip_count)" \
        --argjson paths "$(map_json path_count)" \
        '{analysis_date: $date, total_requests: $total, error_requests: $errors,
          error_rate: $error_rate, server_errors: $server_errors,
          server_error_rate: $server_rate, busiest_hour: $busiest_hour,
          busiest_hour_requests: $busiest_count, status_codes: $status,
          ip_addresses: $ips, request_paths: $paths}'
      ;;
    html)
      cat <<HTML
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <title>Traffic Analysis Report</title>
    <style>
        body { font-family: Arial, sans-serif; margin: 30px; }
        table { border-collapse: collapse; margin-bottom: 25px; }
        th, td { border: 1px solid #ccc; padding: 8px 12px; text-align: left; }
        th { background: #eee; }
    </style>
</head>
<body>
    <h1>Traffic Analysis Report</h1>
    <h2>Summary</h2>
    <table>
        <tr><th>Metric</th><th>Value</th></tr>
        <tr><td>Date</td><td>$day</td></tr>
        <tr><td>Total requests</td><td>$total</td></tr>
        <tr><td>Error requests</td><td>$errors</td></tr>
        <tr><td>Error rate</td><td>$error_rate%</td></tr>
        <tr><td>5xx errors</td><td>$server_errors</td></tr>
        <tr><td>5xx error rate</td><td>$server_rate%</td></tr>
        <tr><td>Busiest hour</td><td>$busiest_hour</td></tr>
        <tr><td>Busiest hour requests</td><td>$busiest_count</td></tr>
    </table>
    <h2>Top 10 Status Codes</h2>
    <table>
        <tr><th>Status</th><th>Count</th></tr>
$(html_rows status_count)
    </table>
    <h2>Top 10 IP Addresses</h2>
    <table>
        <tr><th>IP</th><th>Count</th></tr>
$(html_rows ip_count)
    </table>
    <h2>Top 10 Request Paths</h2>
    <table>
        <tr><th>Path</th><th>Count</th></tr>
$(html_rows path_count)
    </table>
</body>
</html>
HTML
      ;;
  esac
  return "$rc"
}

cmd_logs() {
  local sub="${1:-}"
  case "$sub" in
    "" | -h | --help) logs_help ;;
    analyze)
      shift
      logs_analyze "$@"
      ;;
    *)
      log_error "Unknown logs subcommand: $sub"
      logs_help >&2
      return 2
      ;;
  esac
}

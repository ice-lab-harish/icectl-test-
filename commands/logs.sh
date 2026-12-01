#!/usr/bin/env bash

# Log analysis commands for icectl

logs_help() {
  cat <<'EOF'
icectl logs - Log analysis commands

USAGE:
    icectl logs analyze [OPTIONS]

COMMANDS:
    analyze          Analyze an access log

OPTIONS:
    -f, --file FILE          Input access log file (required)
    -d, --date YYYY-MM-DD    Date to analyze
    -o, --output FORMAT      Output format: text, json, html
    -t, --threshold NUMBER   5xx alert threshold (0-100)
    -h, --help               Display help

EXAMPLES:
    icectl logs analyze -f access.log
    icectl logs analyze -f access.log -d 2026-10-20
    icectl logs analyze -f access.log -o json
EOF
}

logs_analyze_help() {
  logs_help
}

# Send alert to configured webhook
send_alert() {
  local message="$1"
  local attempt=1
  local max_attempts=3
  local alert_log="alerts.log"
  local payload

  if [[ -z "${WEBHOOK_URL:-}" ]]; then
    printf '[%s] ERROR: WEBHOOK_URL is not configured. %s\n' \
      "$(date '+%Y-%m-%d %H:%M:%S')" "$message" >>"$alert_log"
    log_error "WEBHOOK_URL is not configured."
    return 1
  fi

  payload=$(jq -n --arg message "$message" '{message: $message}')

  while ((attempt <= max_attempts)); do
    if curl --fail --silent --show-error \
      --max-time 10 \
      -H "Content-Type: application/json" \
      -d "$payload" \
      "$WEBHOOK_URL"; then

      log_info "Alert sent successfully."
      return 0
    fi

    printf '[%s] ERROR: Alert delivery failed (attempt %s/%s): %s\n' \
      "$(date '+%Y-%m-%d %H:%M:%S')" \
      "$attempt" "$max_attempts" "$message" >>"$alert_log"

    ((attempt++))

    if ((attempt <= max_attempts)); then
      sleep "$((attempt - 1))"
    fi
  done

  log_error "Alert delivery failed after 3 attempts."
  return 1
}

logs_analyze() {
  local LOG_FILE=""
  local ANALYSIS_DATE=""
  local OUTPUT_FORMAT="text"
  local ERROR_THRESHOLD="5"

  local -a args=()
  local opt

  # Display help
  if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    logs_analyze_help
    return 0
  fi

  # Convert long options into short options
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --file)
        args+=("-f")
        shift
        ;;
      --date)
        args+=("-d")
        shift
        ;;
      --output)
        args+=("-o")
        shift
        ;;
      --threshold)
        args+=("-t")
        shift
        ;;
      --file=*)
        args+=("-f" "${1#*=}")
        shift
        ;;
      --date=*)
        args+=("-d" "${1#*=}")
        shift
        ;;
      --output=*)
        args+=("-o" "${1#*=}")
        shift
        ;;
      --threshold=*)
        args+=("-t" "${1#*=}")
        shift
        ;;
      *)
        args+=("$1")
        shift
        ;;
    esac
  done

  set -- "${args[@]}"

  # Parse short options
  OPTIND=1
  while getopts ":f:d:o:t:h" opt; do
    case "$opt" in
      f) LOG_FILE="$OPTARG" ;;
      d) ANALYSIS_DATE="$OPTARG" ;;
      o) OUTPUT_FORMAT="$OPTARG" ;;
      t) ERROR_THRESHOLD="$OPTARG" ;;
      h)
        logs_analyze_help
        return 0
        ;;
      :)
        log_error "Option -$OPTARG requires an argument."
        return 2
        ;;
      \?)
        log_error "Invalid option: -$OPTARG"
        return 2
        ;;
    esac
  done

  shift $((OPTIND - 1))

  if [[ $# -gt 0 ]]; then
    log_error "Unexpected argument: $1"
    return 2
  fi

  # Validate required input file
  if ! require_arg "$LOG_FILE" "log file"; then
    logs_analyze_help
    return 2
  fi

  if [[ ! -f "$LOG_FILE" || ! -r "$LOG_FILE" ]]; then
    log_error "Log file not found or not readable: $LOG_FILE"
    return 2
  fi

  if [[ ! -s "$LOG_FILE" ]]; then
    log_error "Log file is empty: $LOG_FILE"
    return 2
  fi

  # Validate date
  if [[ -n "$ANALYSIS_DATE" ]]; then
    if ! [[ "$ANALYSIS_DATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] ||
      ! date -d "$ANALYSIS_DATE" >/dev/null 2>&1 ||
      [[ "$(date -d "$ANALYSIS_DATE" +%F)" != "$ANALYSIS_DATE" ]]; then
      log_error "Invalid date. Use YYYY-MM-DD."
      return 2
    fi
  fi

  # Validate output format
  if [[ ! "$OUTPUT_FORMAT" =~ ^(text|json|html)$ ]]; then
    log_error "Invalid output format: $OUTPUT_FORMAT"
    return 2
  fi

  # Validate threshold
  if ! [[ "$ERROR_THRESHOLD" =~ ^[0-9]+([.][0-9]+)?$ ]] ||
    ! awk -v t="$ERROR_THRESHOLD" 'BEGIN { exit !(t >= 0 && t <= 100) }'; then
    log_error "Threshold must be a number between 0 and 100."
    return 2
  fi

  log_info "Log file: $LOG_FILE"
  log_info "Output format: $OUTPUT_FORMAT"
  log_info "Threshold: $ERROR_THRESHOLD"
  log_info "Input validation passed."

  # Check required analysis commands
  for cmd in awk sort head date; do
    if ! require_command "$cmd"; then
      return 1
    fi
  done

  # Initialize analysis arrays and counters
  local -A status_count=()
  local -A ip_count=()
  local -A path_count=()
  local -A hour_count=()

  local total_requests=0
  local error_requests=0
  local server_errors=0

  local line ip timestamp path status hour
  local LOG_DATE

  # Default analysis date: yesterday
  if [[ -z "$ANALYSIS_DATE" ]]; then
    ANALYSIS_DATE=$(date -d yesterday +%F)
  fi

  LOG_DATE=$(date -d "$ANALYSIS_DATE" +%d/%b/%Y)

  # Process matching access-log entries
  while IFS= read -r line; do

    if [[ ! "$line" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+[[:space:]]+-[[:space:]]+-[[:space:]]\[ ]]; then
      continue
    fi

    ip=$(awk '{print $1}' <<<"$line")
    timestamp=$(awk '{gsub(/^\[/,"",$4); print $4}' <<<"$line")
    path=$(awk '{print $7}' <<<"$line")
    status=$(awk '{print $9}' <<<"$line")

    if [[ "$timestamp" != "$LOG_DATE"* ]]; then
      continue
    fi

    ((total_requests += 1))
    status_count["$status"]=$((${status_count["$status"]:-0} + 1))
    ip_count["$ip"]=$((${ip_count["$ip"]:-0} + 1))
    path_count["$path"]=$((${path_count["$path"]:-0} + 1))

    if ((status >= 400)); then
      ((error_requests += 1))
    fi

    if ((status >= 500)); then
      ((server_errors += 1))
    fi

    hour="${timestamp#*:}"
    hour="${hour%%:*}"
    hour_count["$hour"]=$((${hour_count["$hour"]:-0} + 1))

  done <"$LOG_FILE"

  # Calculate error rates
  local error_rate="0.00"
  local server_error_rate="0.00"

  if ((total_requests > 0)); then
    error_rate=$(awk -v e="$error_requests" -v t="$total_requests" \
      'BEGIN { printf "%.2f", (e/t)*100 }')

    server_error_rate=$(awk -v e="$server_errors" -v t="$total_requests" \
      'BEGIN { printf "%.2f", (e/t)*100 }')
  fi

  # Check whether 5xx error rate exceeds threshold
  if awk -v rate="$server_error_rate" -v threshold="$ERROR_THRESHOLD" \
    'BEGIN { exit !(rate > threshold) }'; then

    local alert_message
    alert_message="ALERT: 5xx error rate is ${server_error_rate}% on ${ANALYSIS_DATE}. Threshold: ${ERROR_THRESHOLD}%."

    if ! send_alert "$alert_message"; then
      return 3
    fi
  else
    log_info "5xx error rate is within the configured threshold."
  fi

  # Find busiest hour
  local busiest_hour="N/A"
  local busiest_count=0
  local busiest_data

  if ((total_requests > 0)); then
    busiest_data=$(
      for hour in "${!hour_count[@]}"; do
        printf '%s %s\n' "${hour_count[$hour]}" "$hour"
      done | sort -rn | head -1
    )

    busiest_count="${busiest_data%% *}"
    busiest_hour="${busiest_data#* }"
  fi

  # Display top 10 entries
  local key

  print_top10() {
    local -n arr="$1"

    for key in "${!arr[@]}"; do
      printf '%s\t%s\n' "${arr[$key]}" "$key"
    done | sort -rn | head -10 |
      while IFS=$'\t' read -r count name; do
        printf "%-10s %s\n" "$count" "$name"
      done
  }

  # Generate text report
  if [[ "$OUTPUT_FORMAT" == "text" ]]; then
    echo "===== TRAFFIC SUMMARY ====="
    echo "Analysis date: $ANALYSIS_DATE"
    echo "Total requests: $total_requests"
    echo "Error requests: $error_requests"
    echo "Error rate: $error_rate%"
    echo "5xx errors: $server_errors"
    echo "5xx error rate: $server_error_rate%"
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
  fi

  # Generate HTML table rows from an associative array
  html_rows() {
    local -n arr="$1"
    local key count name escaped_name

    for key in "${!arr[@]}"; do
      printf '%s\t%s\n' "${arr[$key]}" "$key"
    done | sort -rn | head -10 |
      while IFS=$'\t' read -r count name; do
        escaped_name=$(jq -nr --arg value "$name" '$value | @html')
        printf '<tr><td>%s</td><td>%s</td></tr>\n' \
          "$escaped_name" "$count"
      done
  }

  # Generate JSON report
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    jq -n \
      --arg date "$ANALYSIS_DATE" \
      --argjson total "$total_requests" \
      --argjson errors "$error_requests" \
      --arg error_rate "$error_rate" \
      --argjson server_errors "$server_errors" \
      --arg server_error_rate "$server_error_rate" \
      --arg busiest_hour "$busiest_hour" \
      --argjson busiest_count "$busiest_count" \
      --argjson status "$(for key in "${!status_count[@]}"; do
        printf '%s\t%s\n' "$key" "${status_count[$key]}"
      done | jq -Rn '
                [inputs | split("\t") | {key: .[0], value: (.[1] | tonumber)}] | from_entries
            ')" \
      --argjson ips "$(for key in "${!ip_count[@]}"; do
        printf '%s\t%s\n' "$key" "${ip_count[$key]}"
      done | jq -Rn '
                [inputs | split("\t") | {key: .[0], value: (.[1] | tonumber)}] | from_entries
            ')" \
      --argjson paths "$(for key in "${!path_count[@]}"; do
        printf '%s\t%s\n' "$key" "${path_count[$key]}"
      done | jq -Rn '
                [inputs | split("\t") | {key: .[0], value: (.[1] | tonumber)}] | from_entries
            ')" \
      '{
                analysis_date: $date,
                total_requests: $total,
                error_requests: $errors,
                error_rate: $error_rate,
                server_errors: $server_errors,
                server_error_rate: $server_error_rate,
                busiest_hour: $busiest_hour,
                busiest_hour_requests: $busiest_count,
                status_codes: $status,
                ip_addresses: $ips,
                request_paths: $paths
            }'
  fi

  # Generate HTML report
  if [[ "$OUTPUT_FORMAT" == "html" ]]; then
    cat <<EOF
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
        <tr><td>Date</td><td>$ANALYSIS_DATE</td></tr>
        <tr><td>Total requests</td><td>$total_requests</td></tr>
        <tr><td>Error requests</td><td>$error_requests</td></tr>
        <tr><td>Error rate</td><td>$error_rate%</td></tr>
        <tr><td>5xx errors</td><td>$server_errors</td></tr>
        <tr><td>5xx error rate</td><td>$server_error_rate%</td></tr>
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
EOF
  fi
}

cmd_logs() {
  local subcommand="${1:-}"
  shift || true

  case "$subcommand" in
    analyze)
      logs_analyze "$@"
      ;;
    -h | --help | "")
      logs_help
      ;;
    *)
      log_error "Unknown logs command: $subcommand"
      logs_help
      return 2
      ;;
  esac
}

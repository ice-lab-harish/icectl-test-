#!/usr/bin/env bash
# Shared alerting for icectl: webhook delivery with retries and a failure log.
# Settings: WEBHOOK_URL, ICECTL_ALERT_LOG, ICECTL_RETRY_SLEEP

alert_log_path() {
  echo "${ICECTL_ALERT_LOG:-${HOME:-/tmp}/.local/state/icectl/alerts.log}"
}

alert_log_write() {
  local f
  f="$(alert_log_path)"
  ensure_dir "$(dirname -- "$f")" || return 0
  printf '[%(%Y-%m-%d %H:%M:%S)T] ERROR: %s\n' -1 "$*" >>"$f"
}

# send_alert MESSAGE: POST to WEBHOOK_URL, 3 attempts. Payload has both
# "message" and "text" so it works with generic and Slack-style webhooks.
send_alert() {
  local message="$1" attempt=1 max=3 payload
  if [[ -z "${WEBHOOK_URL:-}" ]]; then
    alert_log_write "WEBHOOK_URL is not configured. $message"
    log_error "WEBHOOK_URL is not configured."
    return 1
  fi
  payload="$(jq -n --arg m "$message" '{message: $m, text: $m}')"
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

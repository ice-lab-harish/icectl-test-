#!/usr/bin/env bash
# Config loading. Order (later wins):
#   built-in defaults -> /etc/icectl.conf -> ~/.config/icectl.conf
#   -> environment variables -> command-line flags (applied by bin/icectl)
# Add new settings to ICECTL_DEFAULTS and they get the whole chain for free.

declare -gA ICECTL_DEFAULTS=(
  [ICECTL_LOG_LEVEL]=INFO
  [ICECTL_QUIET]=0
  [ICECTL_DEBUG]=0
  [ICECTL_DRY_RUN]=0
  [ICECTL_ERROR_THRESHOLD]=5
  [ICECTL_RETRY_SLEEP]=1
  [ICECTL_ALERT_LOG]=""
  [WEBHOOK_URL]=""
  [ICECTL_APP_DIR]=/opt/acme-app
  [ICECTL_ARTIFACT_DIR]=/srv/artifacts
  [ICECTL_LOCK_FILE]=/var/lock/acme-deploy.lock
  [ICECTL_SERVICE]=acme-app
  [ICECTL_HEALTH_URL]=http://localhost/health
  [ICECTL_HEALTH_ATTEMPTS]=10
  [ICECTL_HEALTH_SLEEP]=3
  [ICECTL_KEEP_RELEASES]=4
  [ICECTL_WARN_THRESHOLD]=80
  [ICECTL_CRIT_THRESHOLD]=90
  [ICECTL_HEALTH_SERVICES]="nginx acme-app ssh cron"
  [ICECTL_HEALTH_PORTS]="80 22"
  [ICECTL_HEALTH_CHECK_URL]=http://127.0.0.1/
  [ICECTL_REPORT_FILE]=/var/www/html/health.html
  [ICECTL_INVENTORY]=""
  [ICECTL_FLEET_PARALLELISM]=5
  [ICECTL_FLEET_TIMEOUT]=30
  [ICECTL_FLEET_RESULTS_DIR]=""
  [ICECTL_GH_API_BASE]=https://api.github.com
  [ICECTL_GH_TOKEN_FILE]=""
  [ICECTL_GH_STALE_DAYS]=90
  [ICECTL_GH_STALE_BRANCH_DAYS]=60
  [ICECTL_GH_FORMAT]=csv
  [ICECTL_GH_OUT_DIR]=""
  [ICECTL_APP_DIR]=/opt/acme-app
  [ICECTL_ARTIFACT_DIR]=/srv/artifacts
  [ICECTL_LOCK_FILE]=/var/lock/acme-deploy.lock
  [ICECTL_SERVICE]=acme-app
  [ICECTL_HEALTH_URL]=http://localhost/health
  [ICECTL_HEALTH_ATTEMPTS]=10
  [ICECTL_HEALTH_SLEEP]=3
  [ICECTL_KEEP_RELEASES]=4
  [ICECTL_WARN_THRESHOLD]=80
  [ICECTL_CRIT_THRESHOLD]=90
  [ICECTL_HEALTH_SERVICES]="nginx acme-app ssh cron"
  [ICECTL_HEALTH_PORTS]="80 22"
  [ICECTL_HEALTH_CHECK_URL]=http://127.0.0.1/
  [ICECTL_REPORT_FILE]=/var/www/html/health.html
  [ICECTL_INVENTORY]=""
  [ICECTL_FLEET_PARALLELISM]=5
  [ICECTL_FLEET_TIMEOUT]=30
  [ICECTL_FLEET_RESULTS_DIR]=""
  [ICECTL_GH_API_BASE]=https://api.github.com
  [ICECTL_GH_TOKEN_FILE]=""
  [ICECTL_GH_STALE_DAYS]=90
  [ICECTL_GH_STALE_BRANCH_DAYS]=60
  [ICECTL_GH_FORMAT]=csv
  [ICECTL_GH_OUT_DIR]=""
)

load_config() {
  local key f
  local -A from_env=()

  # 1. remember what the environment already set
  for key in "${!ICECTL_DEFAULTS[@]}"; do
    if [[ -n "${!key+x}" ]]; then from_env[$key]="${!key}"; fi
  done

  # 2. built-in defaults
  for key in "${!ICECTL_DEFAULTS[@]}"; do
    printf -v "$key" '%s' "${ICECTL_DEFAULTS[$key]}"
  done

  # 3. system then user config (paths overridable for tests)
  for f in "${ICECTL_SYSTEM_CONF:-/etc/icectl.conf}" \
    "${ICECTL_USER_CONF:-$HOME/.config/icectl.conf}"; do
    # shellcheck source=/dev/null
    if [[ -r "$f" ]]; then source "$f"; fi
  done

  # 4. environment wins over files
  for key in "${!from_env[@]}"; do
    printf -v "$key" '%s' "${from_env[$key]}"
  done
}

# Shared helpers for the icectl test suite.
bats_require_minimum_version 1.5.0

ICECTL_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
ICECTL="$ICECTL_ROOT/bin/icectl"
export ICECTL_ROOT ICECTL

# Isolated environment: temp HOME, stub dir first in PATH, no real config files.
common_setup() {
  TEST_TMP="$(mktemp -d)"
  export TEST_TMP
  export LC_ALL=C
  export HOME="$TEST_TMP/home"
  mkdir -p "$HOME"
  STUB_DIR="$TEST_TMP/stubs"
  mkdir -p "$STUB_DIR"
  export STUB_DIR
  export STUB_CALLS="$TEST_TMP/calls"
  export PATH="$STUB_DIR:$PATH"
  export ICECTL_SYSTEM_CONF=/nonexistent ICECTL_USER_CONF=/nonexistent
  export ICECTL_ALERT_LOG="$TEST_TMP/alerts.log"
  export ICECTL_RETRY_SLEEP=0
  unset ICECTL_LOG_LEVEL ICECTL_QUIET ICECTL_DEBUG ICECTL_DRY_RUN
  unset WEBHOOK_URL GITHUB_TOKEN NO_COLOR ICECTL_INVENTORY STUB_MODE STUB_FAIL
}

common_teardown() {
  rm -rf "$TEST_TMP"
}

# make_stub NAME 'sh body'
make_stub() {
  printf '#!/bin/sh\n%s\n' "$2" >"$STUB_DIR/$1"
  chmod +x "$STUB_DIR/$1"
}

# srun FILE 'code': run code after sourcing the libraries and commands/FILE.sh
srun() {
  run bash -c '
    root=$1; f=$2; code=$3
    source "$root/lib/log.sh"; source "$root/lib/utils.sh"; source "$root/lib/alert.sh"
    source "$root/commands/$f.sh"
    eval "$code"' _ "$ICECTL_ROOT" "$1" "$2"
}

# --- deploy sandbox: a fake app tree with v1.2 active and artifacts for 1.3/1.4 ---
deploy_sandbox() {
  APP="$TEST_TMP/app"
  ART="$TEST_TMP/art"
  mkdir -p "$APP/releases/v1.2-20260101000000" "$APP/shared/config" "$ART" "$TEST_TMP/pk"
  echo v1.2 >"$APP/releases/v1.2-20260101000000/app.py"
  ln -s "$APP/releases/v1.2-20260101000000" "$APP/current"
  local v
  for v in 1.3 1.4; do
    echo "v$v" >"$TEST_TMP/pk/app.py"
    tar -czf "$ART/acme-$v.tar.gz" -C "$TEST_TMP/pk" app.py
    (cd "$ART" && sha256sum "acme-$v.tar.gz" >"acme-$v.tar.gz.sha256")
  done
  # shellcheck disable=SC2016
  make_stub systemctl 'echo "systemctl $*" >> "$STUB_CALLS"; exit 0'
  cat >"$STUB_DIR/curl" <<'STUB'
#!/bin/sh
cur=$(readlink "$ICECTL_APP_DIR/current")
case "$STUB_MODE:$cur" in
  down:*|*:*v1.4*) printf 'fail\n500' ;;
  *) v=$(printf '%s' "$cur" | sed -E 's#.*/v([0-9]+\.[0-9]+).*#\1#'); printf 'ok v%s\n200' "$v" ;;
esac
STUB
  chmod +x "$STUB_DIR/curl"
  export ICECTL_APP_DIR="$APP" ICECTL_ARTIFACT_DIR="$ART" ICECTL_LOCK_FILE="$TEST_TMP/lock"
  export ICECTL_HEALTH_SLEEP=0 ICECTL_HEALTH_ATTEMPTS=2
}

# --- health sandbox: every check deterministic and healthy (10 checks) ---
health_sandbox() {
  printf 'MemTotal: 1000 kB\nMemAvailable: %s kB\n' "${1:-500}" >"$TEST_TMP/meminfo"
  echo "0.10 0.20 0.30 1/100 1234" >"$TEST_TMP/loadavg"
  export ICECTL_MEMINFO="$TEST_TMP/meminfo" ICECTL_LOADAVG="$TEST_TMP/loadavg" ICECTL_CPU_COUNT=2
  make_stub df "printf 'Use%% Mounted\n 10%% /\n'"
  make_stub systemctl 'echo active'
  make_stub ss 'echo "LISTEN 0 128 0.0.0.0:80 0.0.0.0:*"; echo "LISTEN 0 128 0.0.0.0:22 0.0.0.0:*"'
  make_stub curl 'printf 200'
}

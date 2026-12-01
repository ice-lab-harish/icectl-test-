#!/usr/bin/env bash
# Shared logging library for icectl.
# Levels: DEBUG < INFO < WARN < ERROR. All output goes to stderr.
# Controls: ICECTL_LOG_LEVEL, ICECTL_DEBUG=1 (shows DEBUG), ICECTL_QUIET=1
# (shows WARN and ERROR only). If both are set, quiet wins.

_log_num() {
  case "$1" in
    DEBUG) echo 10 ;;
    INFO) echo 20 ;;
    WARN) echo 30 ;;
    ERROR) echo 40 ;;
    *) echo 20 ;;
  esac
}

# Colour only when stderr is a terminal and NO_COLOR is not set.
_log_color() {
  [[ -t 2 && -z "${NO_COLOR:-}" ]] || return 0
  case "$1" in
    DEBUG) printf '\033[0;36m' ;;
    INFO) printf '\033[0;32m' ;;
    WARN) printf '\033[0;33m' ;;
    ERROR) printf '\033[0;31m' ;;
  esac
}

_log() {
  local level="$1"
  shift
  local threshold
  threshold="$(_log_num "${ICECTL_LOG_LEVEL:-INFO}")"

  if [[ "${ICECTL_DEBUG:-0}" == "1" ]]; then
    threshold=10
  fi
  if [[ "${ICECTL_QUIET:-0}" == "1" ]] && ((threshold < 30)); then
    threshold=30
  fi
  (($(_log_num "$level") >= threshold)) || return 0

  local color reset=''
  color="$(_log_color "$level")"
  [[ -n "$color" ]] && reset=$'\033[0m'
  printf '%s[%(%Y-%m-%d %H:%M:%S %Z)T] [%-5s] %s%s\n' \
    "$color" -1 "$level" "$*" "$reset" >&2
}

log_debug() { _log DEBUG "$@"; }
log_info() { _log INFO "$@"; }
log_warn() { _log WARN "$@"; }
log_error() { _log ERROR "$@"; }

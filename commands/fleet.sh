#!/usr/bin/env bash
# Fleet execution for icectl (from Task 10).
# Settings: ICECTL_INVENTORY, ICECTL_FLEET_PARALLELISM, ICECTL_FLEET_TIMEOUT,
#   ICECTL_FLEET_RESULTS_DIR, ICECTL_SSH_CONNECT_TIMEOUT

fleet_help() {
  cat <<'HELP'
icectl fleet - Run commands across a group of hosts over SSH

USAGE:
  icectl fleet run -g GROUP (-c COMMAND | -s SCRIPT) [OPTIONS]

OPTIONS:
  -g, --group GROUP     Inventory group, or "all" (required)
  -c, --command CMD     Command to run on every host
  -s, --script FILE     Local script to run on every host via 'bash -s'
  -p, --parallel N      Hosts at once (default: 5)
  -t, --timeout SEC     Per-host timeout in seconds (default: 30)
  -i, --inventory FILE  Inventory (default: ~/.config/icectl/inventory.ini)
  -h, --help            Show this help

INVENTORY:
  INI style: [group] headers, one host per line, # comments.

RESULTS:
  Per run, in ICECTL_FLEET_RESULTS_DIR (default ~/.local/state/icectl/fleet-results):
  HOST.out HOST.err HOST.exit HOST.duration and summary.txt.
  Status per host: OK, TIMEOUT, UNREACHABLE (ssh 255) or FAILED.
  --dry-run lists the hosts and the command; it runs no ssh.

EXIT CODES:
  0 every host OK   1 a host failed or runtime error   2 usage error

EXAMPLES:
  icectl fleet run -g web -c 'uptime -p'
  icectl --dry-run fleet run -g all -c 'df -h /'
  icectl fleet run -g db -s ./healthcheck.sh -p 2 -t 60
HELP
}

# fleet_status_for EXITCODE -> OK | TIMEOUT | UNREACHABLE | FAILED
fleet_status_for() {
  case "$1" in
    0) echo OK ;;
    124) echo TIMEOUT ;;
    255) echo UNREACHABLE ;;
    *) echo FAILED ;;
  esac
}

# fleet_hosts INVENTORY GROUP -> one host per line
fleet_hosts() {
  local inv="$1" group="$2" line cur=""
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" ]] && continue
    if [[ "$line" =~ ^\[([^]]+)\]$ ]]; then
      cur="${BASH_REMATCH[1]}"
      continue
    fi
    if [[ "$group" == all || "$group" == "$cur" ]]; then echo "$line"; fi
  done <"$inv"
}

valid_host() { [[ "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9._@-]*$ ]]; }
_is_posint() { [[ "$1" =~ ^[1-9][0-9]*$ ]]; }

# fleet_run_host HOST   (uses FLEET_* variables; writes the result files)
fleet_run_host() {
  local host="$1" start=$SECONDS rc=0 base="$FLEET_RESULTS/$1"
  local -a opts=(-o BatchMode=yes -o "ConnectTimeout=${ICECTL_SSH_CONNECT_TIMEOUT:-5}"
    -o StrictHostKeyChecking=accept-new)
  if [[ -n "$FLEET_SCRIPT" ]]; then
    timeout "$FLEET_TIMEOUT" ssh "${opts[@]}" -- "$host" 'bash -s' \
      <"$FLEET_SCRIPT" >"$base.out" 2>"$base.err" || rc=$?
  else
    timeout "$FLEET_TIMEOUT" ssh "${opts[@]}" -- "$host" "$FLEET_COMMAND" \
      >"$base.out" 2>"$base.err" </dev/null || rc=$?
  fi
  echo "$rc" >"$base.exit"
  echo "$((SECONDS - start))" >"$base.duration"
}

fleet_run() {
  local group="" inv="" parallel timeout_s
  parallel="${ICECTL_FLEET_PARALLELISM:-5}"
  timeout_s="${ICECTL_FLEET_TIMEOUT:-30}"
  FLEET_COMMAND="" FLEET_SCRIPT=""

  while (($# > 0)); do
    case "$1" in
      -h | --help)
        fleet_help
        return 0
        ;;
      -g | --group | -c | --command | -s | --script | -p | --parallel | -t | --timeout | -i | --inventory)
        if (($# < 2)); then
          log_error "Option $1 requires a value."
          return 2
        fi
        case "$1" in
          -g | --group) group="$2" ;;
          -c | --command) FLEET_COMMAND="$2" ;;
          -s | --script) FLEET_SCRIPT="$2" ;;
          -p | --parallel) parallel="$2" ;;
          -t | --timeout) timeout_s="$2" ;;
          *) inv="$2" ;;
        esac
        shift 2
        ;;
      *)
        log_error "Unknown argument: $1"
        return 2
        ;;
    esac
  done

  require_arg "$group" "group (-g)" || {
    fleet_help >&2
    return 2
  }
  if [[ -z "$FLEET_COMMAND" && -z "$FLEET_SCRIPT" ]]; then
    log_error "A command (-c) or a script (-s) is required."
    return 2
  fi
  if [[ -n "$FLEET_COMMAND" && -n "$FLEET_SCRIPT" ]]; then
    log_error "Use either -c or -s, not both."
    return 2
  fi
  _is_posint "$parallel" || {
    log_error "Parallelism must be a positive integer."
    return 2
  }
  _is_posint "$timeout_s" || {
    log_error "Timeout must be a positive integer (seconds)."
    return 2
  }
  FLEET_TIMEOUT="$timeout_s"
  if [[ -n "$FLEET_SCRIPT" && ! -f "$FLEET_SCRIPT" ]]; then
    log_error "Script not found: $FLEET_SCRIPT"
    return 2
  fi

  inv="${inv:-${ICECTL_INVENTORY:-$HOME/.config/icectl/inventory.ini}}"
  if [[ ! -r "$inv" ]]; then
    log_error "Inventory not found or not readable: $inv"
    return 1
  fi
  local -a hosts=()
  local host
  mapfile -t hosts < <(fleet_hosts "$inv" "$group" | awk '!seen[$0]++')
  if ((${#hosts[@]} == 0)); then
    log_error "No hosts found for group: $group"
    return 1
  fi
  for host in "${hosts[@]}"; do
    valid_host "$host" || {
      log_error "Invalid host name in inventory: $host"
      return 1
    }
  done
  log_info "Group '$group': ${#hosts[@]} host(s), parallel=$parallel, timeout=${timeout_s}s"

  if [[ "${ICECTL_DRY_RUN:-0}" == 1 ]]; then
    for host in "${hosts[@]}"; do
      log_info "DRY-RUN: Would run on $host: ${FLEET_COMMAND:-script $FLEET_SCRIPT}"
    done
    return 0
  fi

  FLEET_RESULTS="${ICECTL_FLEET_RESULTS_DIR:-$HOME/.local/state/icectl/fleet-results}/$(date +%Y%m%d_%H%M%S)_$$"
  ensure_dir "$FLEET_RESULTS" || return 1
  log_info "Results directory: $FLEET_RESULTS"

  local running=0
  for host in "${hosts[@]}"; do
    fleet_run_host "$host" &
    ((running += 1))
    if ((running >= parallel)); then
      wait -n || true
      ((running -= 1))
    fi
  done
  wait

  local summary="$FLEET_RESULTS/summary.txt" rc dur st bad=0
  printf 'HOST\tSTATUS\tEXIT_CODE\tDURATION(s)\n' >"$summary"
  for host in "${hosts[@]}"; do
    rc="$(cat "$FLEET_RESULTS/$host.exit" 2>/dev/null || echo 1)"
    dur="$(cat "$FLEET_RESULTS/$host.duration" 2>/dev/null || echo 0)"
    st="$(fleet_status_for "$rc")"
    [[ "$st" == OK ]] || ((bad += 1))
    printf '%s\t%s\t%s\t%s\n' "$host" "$st" "$rc" "$dur" >>"$summary"
  done

  if command_exists column; then column -t -s $'\t' "$summary"; else cat "$summary"; fi
  log_info "Done: $((${#hosts[@]} - bad)) ok, $bad not ok"
  ((bad == 0))
}

cmd_fleet() {
  local sub="${1:-}"
  case "$sub" in
    "" | -h | --help) fleet_help ;;
    run)
      shift
      fleet_run "$@"
      ;;
    *)
      log_error "Unknown fleet subcommand: $sub"
      fleet_help >&2
      return 2
      ;;
  esac
}

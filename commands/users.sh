#!/usr/bin/env bash
# User management commands for icectl.
# Overridable for tests: ICECTL_ALLOWED_TEAMS, ICECTL_SHELLS_FILE, ICECTL_BACKUP_DIR

users_help() {
  cat <<'HELP'
icectl users - User management commands

USAGE:
  icectl users onboard [OPTIONS]

COMMANDS:
  onboard          Create or remove users from a CSV file

OPTIONS:
  -f FILE          CSV input file (required)
  -n               Dry-run: report what would happen, change nothing
  -v               Verbose (show DEBUG messages)
  -h, --help       Show this help

CSV FORMAT:
  username,full_name,team,shell,action     (action: create | remove)

EXIT CODES:
  0 success   1 invalid rows or runtime failure   2 usage error

EXAMPLES:
  icectl users onboard -f users.csv -n
  sudo icectl users onboard -f users.csv
HELP
}

# validate_user_row USERNAME TEAM SHELL ACTION
# Prints the reason on stdout and returns 1 when the row is invalid.
validate_user_row() {
  local username="$1" team="$2" shell="$3" action="$4" t ok=1
  local shells_file="${ICECTL_SHELLS_FILE:-/etc/shells}"

  if [[ ! "$username" =~ ^[a-z][a-z0-9._-]{2,31}$ ]]; then
    echo "Username: $username"
    return 1
  fi
  for t in ${ICECTL_ALLOWED_TEAMS:-devs qa ops}; do
    [[ "$team" == "$t" ]] && ok=0
  done
  if ((ok != 0)); then
    echo "Team: $team"
    return 1
  fi
  if ! grep -Fxq -- "$shell" "$shells_file" 2>/dev/null; then
    echo "Shell: $shell"
    return 1
  fi
  case "$action" in
    create | remove) ;;
    *)
      echo "Action: $action"
      return 1
      ;;
  esac
}

users_onboard() {
  local opt csv_file="" dry_run=0 verbose=0
  local invalid=0 created=0 removed=0 skipped=0
  local username full_name team shell action reason password uid home_dir
  local backup_dir="${ICECTL_BACKUP_DIR:-/backup}"

  [[ "${ICECTL_DRY_RUN:-0}" == "1" ]] && dry_run=1

  if [[ "${1:-}" == "--help" ]]; then
    users_help
    return 0
  fi

  OPTIND=1
  while getopts ":f:nvh" opt; do
    case "$opt" in
      f) csv_file="$OPTARG" ;;
      n) dry_run=1 ;;
      v) verbose=1 ;;
      h)
        users_help
        return 0
        ;;
      :)
        log_error "Option -$OPTARG requires an argument."
        return 2
        ;;
      *)
        log_error "Invalid option: -$OPTARG"
        return 2
        ;;
    esac
  done
  shift $((OPTIND - 1))

  if (($# > 0)); then
    log_error "Unexpected argument: $1"
    return 2
  fi
  if ! require_arg "$csv_file" "CSV file (-f)"; then
    users_help >&2
    return 2
  fi
  if [[ ! -f "$csv_file" || ! -r "$csv_file" ]]; then
    log_error "CSV file not found or not readable: $csv_file"
    return 1
  fi

  if ((verbose == 1)); then export ICECTL_DEBUG=1; fi

  # Root is only needed when we actually change the system.
  if ((dry_run == 0 && EUID != 0)); then
    log_error "User onboarding must be run as root (or use --dry-run)."
    return 1
  fi

  if ((dry_run == 1)); then
    log_info "Starting user onboarding in dry-run mode."
  else
    log_info "Starting user onboarding."
  fi

  while IFS=, read -r username full_name team shell action; do
    action="${action%$'\r'}"
    [[ -z "$username" ]] && continue
    log_debug "Processing user: $username"

    if ! reason="$(validate_user_row "$username" "$team" "$shell" "$action")"; then
      log_warn "INVALID: $reason"
      ((invalid += 1))
      continue
    fi

    case "$action" in
      create)
        if id -u "$username" >/dev/null 2>&1; then
          log_info "SKIPPED: User already exists: $username"
          ((skipped += 1))
          continue
        fi
        if ((dry_run == 1)); then
          getent group "$team" >/dev/null || log_info "DRY-RUN: Would create group: $team"
          log_info "DRY-RUN: Would create user: $username"
          log_info "DRY-RUN: Would set a random password and force change at first login"
          log_info "DRY-RUN: Would save credentials to $backup_dir/user-passwords.txt"
          continue
        fi
        if ! getent group "$team" >/dev/null; then
          groupadd "$team" || {
            log_error "Failed to create group: $team"
            return 1
          }
          log_info "Group created: $team"
        fi
        useradd -m -s "$shell" -g "$team" -c "$full_name" "$username" || {
          log_error "Failed to create user: $username"
          return 1
        }
        password="$(openssl rand -hex 8)"
        printf '%s:%s\n' "$username" "$password" | chpasswd || {
          log_error "Failed to set password for: $username"
          return 1
        }
        chage -d 0 "$username"
        mkdir -p "$backup_dir"
        (
          umask 077
          printf '%s,%s\n' "$username" "$password" >>"$backup_dir/user-passwords.txt"
        )
        log_info "CREATED: $username"
        ((created += 1))
        ;;
      remove)
        if ! id -u "$username" >/dev/null 2>&1; then
          log_info "SKIPPED: User does not exist: $username"
          ((skipped += 1))
          continue
        fi
        uid="$(id -u "$username")"
        if ((uid < 1000)); then
          log_warn "Refusing to remove system account: $username (UID: $uid)"
          ((invalid += 1))
          continue
        fi
        home_dir="$(getent passwd "$username" | cut -d: -f6)"
        if ((dry_run == 1)); then
          log_info "DRY-RUN: Would lock user: $username"
          log_info "DRY-RUN: Would archive home directory: $home_dir"
          log_info "DRY-RUN: Would delete user: $username"
          continue
        fi
        usermod -L "$username" || {
          log_error "Failed to lock user: $username"
          return 1
        }
        if [[ -n "$home_dir" && -d "$home_dir" ]]; then
          mkdir -p "$backup_dir/users"
          tar -czf "$backup_dir/users/${username}-home-$(date +%Y%m%d%H%M%S).tar.gz" \
            -C "$(dirname "$home_dir")" "$(basename "$home_dir")" || {
            log_error "Failed to archive home directory: $home_dir"
            return 1
          }
        fi
        userdel -r "$username" || {
          log_error "Failed to remove user: $username"
          return 1
        }
        log_info "REMOVED: $username"
        ((removed += 1))
        ;;
    esac
  done < <(tail -n +2 "$csv_file")

  log_info "Summary: created=$created removed=$removed skipped=$skipped invalid=$invalid"
  ((invalid == 0))
}

cmd_users() {
  local sub="${1:-}"
  case "$sub" in
    "" | -h | --help)
      users_help
      ;;
    onboard)
      shift
      users_onboard "$@"
      ;;
    *)
      log_error "Unknown users subcommand: $sub"
      users_help >&2
      return 2
      ;;
  esac
}

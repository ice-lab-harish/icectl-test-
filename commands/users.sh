#!/usr/bin/env bash

# User management commands for icectl

users_help() {
  cat <<'EOF'
icectl users - User management commands

USAGE:
    icectl users onboard [OPTIONS]

COMMANDS:
    onboard          Onboard or remove users from a CSV file

OPTIONS:
    -f FILE          CSV input file (required)
    -n               Dry-run mode
    -v               Verbose mode
    -h, --help       Display help

EXAMPLES:
    icectl users onboard -f users.csv
    icectl users onboard -f users.csv -n
    icectl users onboard --help
EOF
}

users_onboard_help() {
  users_help
}

users_onboard() {
  local CSV_FILE=""
  local DRY_RUN=false
  local VERBOSE=false
  local invalid=0
  local created=0
  local removed=0
  local skipped=0

  local username full_name team shell action
  local password uid home_dir

  # Handle help
  if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    users_onboard_help
    return 0
  fi

  # Parse options
  OPTIND=1

  while getopts ":f:nvh" opt; do
    case "$opt" in
      f) CSV_FILE="$OPTARG" ;;
      n) DRY_RUN=true ;;
      v) VERBOSE=true ;;
      h)
        users_onboard_help
        return 0
        ;;
      :)
        log_error "Option -$OPTARG requires an argument."
        return 2
        ;;
      \?)
        log_error "Invalid option: -$OPTARG"
        users_onboard_help
        return 2
        ;;
    esac
  done

  shift $((OPTIND - 1))

  if [[ $# -gt 0 ]]; then
    log_error "Unexpected argument: $1"
    return 2
  fi

  # Validate input
  if ! require_arg "$CSV_FILE" "CSV file"; then
    users_onboard_help
    return 2
  fi

  if [[ ! -f "$CSV_FILE" || ! -r "$CSV_FILE" ]]; then
    log_error "CSV file not found or not readable: $CSV_FILE"
    return 1
  fi

  # Check root privileges
  if [[ "$EUID" -ne 0 ]]; then
    log_error "User onboarding must be run as root."
    return 1
  fi

  if [[ "$DRY_RUN" == true ]]; then
    log_info "Starting user onboarding in dry-run mode."
  else
    log_info "Starting user onboarding."
  fi

  # Process CSV records, skipping the header
  while IFS=, read -r username full_name team shell action; do

    if [[ "$VERBOSE" == true ]]; then
      log_debug "Processing user: $username"
    fi

    # Skip blank lines
    [[ -z "$username" ]] && continue

    # Validate username
    if [[ ! "$username" =~ ^[a-z][a-z0-9._-]{2,31}$ ]]; then
      log_warn "INVALID: Username: $username"
      ((invalid += 1))
      continue
    fi

    # Validate team
    case "$team" in
      devs | qa | ops) ;;
      *)
        log_warn "INVALID: Team: $team"
        ((invalid += 1))
        continue
        ;;
    esac

    # Validate shell
    if ! grep -Fxq "$shell" /etc/shells; then
      log_warn "INVALID: Shell: $shell"
      ((invalid += 1))
      continue
    fi

    # Process requested action
    case "$action" in
      create)

        if id -u "$username" >/dev/null 2>&1; then
          ((skipped += 1))
          log_info "SKIPPED: User already exists: $username"
          continue
        fi

        if [[ "$DRY_RUN" == true ]]; then
          if ! getent group "$team" >/dev/null; then
            log_info "DRY-RUN: Would create group: $team"
          fi

          log_info "DRY-RUN: Would create user: $username"
          log_info "DRY-RUN: Would generate password and force password change"
          log_info "DRY-RUN: Would save credentials to /backup/user-passwords.txt"
        else
          if ! getent group "$team" >/dev/null; then
            if ! groupadd "$team"; then
              log_error "Failed to create group: $team"
              return 1
            fi
            log_info "Group created: $team"
          fi

          if ! useradd -m -s "$shell" -g "$team" -c "$full_name" "$username"; then
            log_error "Failed to create user: $username"
            return 1
          fi

          password=$(openssl rand -hex 8)

          if ! printf '%s:%s\n' "$username" "$password" | chpasswd; then
            log_error "Failed to set password for: $username"
            return 1
          fi

          chage -d 0 "$username"

          mkdir -p /backup
          touch /backup/user-passwords.txt
          chown root:root /backup/user-passwords.txt
          chmod 600 /backup/user-passwords.txt
          printf '%s,%s\n' "$username" "$password" >>/backup/user-passwords.txt

          log_info "CREATED: $username"
          ((created += 1))
        fi
        ;;

      remove)

        if ! id -u "$username" >/dev/null 2>&1; then
          log_info "SKIPPED: User does not exist: $username"
          ((skipped += 1))
          continue
        fi

        uid=$(id -u "$username")

        if ((uid < 1000)); then
          log_warn "Refusing to remove system account: $username (UID: $uid)"
          ((invalid += 1))
          continue
        fi

        home_dir=$(getent passwd "$username" | cut -d: -f6)

        if [[ "$DRY_RUN" == true ]]; then
          log_info "DRY-RUN: Would lock user: $username"
          log_info "DRY-RUN: Would archive home directory: $home_dir"
          log_info "DRY-RUN: Would delete user: $username"
        else
          if ! usermod -L "$username"; then
            log_error "Failed to lock user: $username"
            return 1
          fi

          if [[ -n "$home_dir" && -d "$home_dir" ]]; then
            mkdir -p /backup/users

            if ! tar -czf "/backup/users/${username}-home-$(date +%Y%m%d%H%M%S).tar.gz" \
              -C "$(dirname "$home_dir")" "$(basename "$home_dir")"; then
              log_error "Failed to archive home directory: $home_dir"
              return 1
            fi
          fi

          if ! userdel -r "$username"; then
            log_error "Failed to remove user: $username"
            return 1
          fi

          log_info "REMOVED: $username"
          ((removed += 1))
        fi
        ;;

      *)
        log_warn "INVALID: Action: $action"
        ((invalid += 1))
        ;;
    esac

  done < <(tail -n +2 "$CSV_FILE")

  # Display summary
  log_info "========== ONBOARDING SUMMARY =========="
  log_info "Created : $created"
  log_info "Removed : $removed"
  log_info "Skipped : $skipped"
  log_info "Invalid : $invalid"
  log_info "========================================"

  if [[ "$DRY_RUN" == false ]] && ((created == 0 && removed == 0)); then
    log_info "No account changes were made during this run."
  fi

  if ((invalid > 0)); then
    return 1
  fi

  return 0
}

# Main users command dispatcher
cmd_users() {
  local subcommand="${1:-}"

  if [[ -z "$subcommand" || "$subcommand" == "--help" || "$subcommand" == "-h" ]]; then
    users_help
    return 0
  fi

  shift

  case "$subcommand" in
    onboard)
      users_onboard "$@"
      ;;
    *)
      log_error "Unknown users subcommand: $subcommand"
      users_help
      return 2
      ;;
  esac
}

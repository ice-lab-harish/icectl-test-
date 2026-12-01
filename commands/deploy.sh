#!/usr/bin/env bash
# Deploy command for icectl (from Task 9).
# Settings: ICECTL_APP_DIR, ICECTL_ARTIFACT_DIR, ICECTL_LOCK_FILE, ICECTL_SERVICE,
#   ICECTL_HEALTH_URL, ICECTL_HEALTH_ATTEMPTS, ICECTL_HEALTH_SLEEP,
#   ICECTL_KEEP_RELEASES, ICECTL_DEPLOY_LOG

deploy_help() {
  cat <<'HELP'
icectl deploy - Deploy, list or roll back an application release

USAGE:
  icectl deploy VERSION         Deploy VERSION (format: 1.2)
  icectl deploy --list          List releases ([ACTIVE] marks the current one)
  icectl deploy --rollback      Switch back to the previous release

OPTIONS:
  -n, --dry-run    Verify the artifact and report the plan; change nothing
  -h, --help       Show this help

A deploy verifies the artifact checksum, extracts it, atomically switches the
'current' symlink, restarts the service and health-checks it. If the new
release is unhealthy it is rolled back automatically.

EXIT CODES:
  0 success   1 failure   2 deploy failed and was rolled back
  3 rollback failed (alert sent)   64 usage error

EXAMPLES:
  icectl deploy --list
  icectl --dry-run deploy 1.3
  sudo icectl deploy 1.3
HELP
}

_deploy_init() {
  DEPLOY_APP="${ICECTL_APP_DIR:-/opt/acme-app}"
  DEPLOY_RELEASES="$DEPLOY_APP/releases"
  DEPLOY_SHARED="$DEPLOY_APP/shared"
  DEPLOY_CURRENT="$DEPLOY_APP/current"
  DEPLOY_ARTIFACTS="${ICECTL_ARTIFACT_DIR:-/srv/artifacts}"
  DEPLOY_LOCK="${ICECTL_LOCK_FILE:-/var/lock/acme-deploy.lock}"
  DEPLOY_SERVICE="${ICECTL_SERVICE:-acme-app}"
  DEPLOY_HEALTH_URL="${ICECTL_HEALTH_URL:-http://localhost/health}"
  DEPLOY_ATTEMPTS="${ICECTL_HEALTH_ATTEMPTS:-10}"
  DEPLOY_SLEEP="${ICECTL_HEALTH_SLEEP:-3}"
  DEPLOY_KEEP="${ICECTL_KEEP_RELEASES:-4}"
  DEPLOY_DRY=0
}

valid_version() { [[ "$1" =~ ^[0-9]+\.[0-9]+$ ]]; }

# release_version PATH: v1.2-20261126191031 -> 1.2
release_version() {
  local b
  b="$(basename -- "$1")"
  b="${b#v}"
  echo "${b%%-*}"
}

deploy_audit() {
  local f="${ICECTL_DEPLOY_LOG:-${ICECTL_APP_DIR:-/opt/acme-app}/shared/logs/deploy.log}"
  [[ -d "$(dirname -- "$f")" && -w "$(dirname -- "$f")" ]] || return 0
  printf '[%(%Y-%m-%d %H:%M:%S)T] %s\n' -1 "$*" >>"$f"
}

deploy_lock() {
  if ! exec 200>"$DEPLOY_LOCK"; then
    log_error "Cannot open lock file: $DEPLOY_LOCK"
    return 1
  fi
  if ! flock -n 200; then
    log_error "Another deployment is already running. Exiting."
    exec 200>&-
    return 1
  fi
  log_debug "Deployment lock acquired"
}

# switch_link TARGET: atomically point 'current' at TARGET
switch_link() {
  local target="$1" tmp="${DEPLOY_CURRENT}.new.$$"
  ln -s "$target" "$tmp" || return 1
  mv -Tf "$tmp" "$DEPLOY_CURRENT" || {
    rm -f "$tmp"
    return 1
  }
}

restart_service() { systemctl restart "$DEPLOY_SERVICE"; }

# health_wait VERSION: succeed when the health URL returns 200 and mentions vVERSION
health_wait() {
  local version="$1" n=1 out code body
  while ((n <= DEPLOY_ATTEMPTS)); do
    out="$(curl -s --max-time 3 -w $'\n%{http_code}' "$DEPLOY_HEALTH_URL" 2>/dev/null || true)"
    code="${out##*$'\n'}"
    body="${out%$'\n'*}"
    if [[ "$code" == "200" && "$body" == *"v$version"* ]]; then
      return 0
    fi
    log_warn "Health check attempt $n/$DEPLOY_ATTEMPTS failed"
    if ((n < DEPLOY_ATTEMPTS)); then sleep "$DEPLOY_SLEEP"; fi
    ((n += 1))
  done
  return 1
}

# Keep the active release plus the DEPLOY_KEEP newest others
cleanup_old_releases() {
  local cur rel kept=0
  cur="$(readlink -f "$DEPLOY_CURRENT")"
  if [[ ! -d "$cur" ]]; then
    log_error "Cannot clean releases: active release is missing"
    return 1
  fi
  while IFS= read -r rel; do
    [[ "$rel" == "$cur" ]] && continue
    ((kept += 1))
    if ((kept > DEPLOY_KEEP)); then
      log_info "Removing old release: $rel"
      rm -rf -- "$rel"
    fi
  done < <(find "$DEPLOY_RELEASES" -mindepth 1 -maxdepth 1 -type d -name 'v*' \
    -printf '%T@ %p\n' | sort -nr | cut -d' ' -f2-)
}

deploy_list() {
  local rel
  echo "Available releases:"
  for rel in "$DEPLOY_RELEASES"/v*; do
    [[ -d "$rel" ]] || continue
    if [[ "$rel" -ef "$DEPLOY_CURRENT" ]]; then
      echo "[ACTIVE] $(basename -- "$rel")"
    else
      echo "         $(basename -- "$rel")"
    fi
  done
}

# find_rollback_target: newest release whose version is <= the current one
find_rollback_target() {
  local cur cur_v cand cand_v
  cur="$(readlink -f "$DEPLOY_CURRENT")"
  [[ -d "$cur" ]] || return 1
  cur_v="$(release_version "$cur")"
  while IFS= read -r cand; do
    [[ "$cand" == "$cur" ]] && continue
    cand_v="$(release_version "$cand")"
    if [[ "$(printf '%s\n' "$cur_v" "$cand_v" | sort -V | tail -n 1)" == "$cur_v" ]]; then
      echo "$cand"
      return 0
    fi
  done < <(find "$DEPLOY_RELEASES" -mindepth 1 -maxdepth 1 -type d -name 'v*' | sort -Vr)
  return 1
}

deploy_rollback() {
  local target
  if ! target="$(find_rollback_target)"; then
    log_error "No suitable previous release found"
    return 1
  fi
  if ((DEPLOY_DRY == 1)); then
    log_info "DRY-RUN: Would roll back to: $target"
    return 0
  fi
  log_warn "Manually rolling back to: $target"
  switch_link "$target" || {
    log_error "Could not switch rollback symlink"
    return 1
  }
  restart_service || {
    log_error "Application restart failed during manual rollback"
    return 3
  }
  log_info "Manual rollback completed. Verify application health."
}

# auto_rollback PREVIOUS: returns 2 if rolled back healthy, 3 if that failed too
auto_rollback() {
  local previous="$1"
  log_warn "Starting automatic rollback to: $previous"
  switch_link "$previous" || {
    log_error "Failed to restore previous release symlink"
    return 3
  }
  restart_service || {
    log_error "Rollback service restart failed"
    return 3
  }
  if health_wait "$(release_version "$previous")"; then
    log_error "ROLLED BACK to previous release: $previous"
    return 2
  fi
  log_error "ROLLBACK FAILED: Previous release is not healthy"
  send_alert "ALERT: ACME deployment rollback failed. Manual intervention required." || true
  return 3
}

deploy_release() {
  local version="$1" artifact checksum previous release_dir healthy=0
  artifact="$DEPLOY_ARTIFACTS/acme-$version.tar.gz"
  checksum="$artifact.sha256"

  [[ -f "$artifact" ]] || {
    log_error "Artifact not found: $artifact"
    return 1
  }
  [[ -f "$checksum" ]] || {
    log_error "Checksum file not found: $checksum"
    return 1
  }
  if ! (cd "$DEPLOY_ARTIFACTS" && sha256sum -c --quiet -- "$(basename -- "$checksum")" >/dev/null 2>&1); then
    log_error "Artifact checksum verification failed"
    return 1
  fi
  log_info "Artifact and checksum verified for version $version"

  previous="$(readlink -f "$DEPLOY_CURRENT")"
  if [[ ! -d "$previous" ]]; then
    log_error "Current release is missing or invalid: $previous"
    return 1
  fi
  release_dir="$DEPLOY_RELEASES/v$version-$(date +%Y%m%d%H%M%S)"

  if ((DEPLOY_DRY == 1)); then
    log_info "DRY-RUN: Would extract to $release_dir"
    log_info "DRY-RUN: Would switch $DEPLOY_CURRENT from $previous"
    log_info "DRY-RUN: Would restart $DEPLOY_SERVICE and health-check $DEPLOY_HEALTH_URL"
    return 0
  fi

  if [[ -e "$release_dir" ]]; then
    log_error "Release directory already exists: $release_dir"
    return 1
  fi
  mkdir -p "$release_dir"
  if ! tar -xzf "$artifact" -C "$release_dir"; then
    log_error "Failed to extract artifact"
    rm -rf "$release_dir"
    return 1
  fi
  if [[ ! -f "$release_dir/app.py" ]]; then
    log_error "Application file app.py is missing from artifact"
    rm -rf "$release_dir"
    return 1
  fi
  if ! ln -s "$DEPLOY_SHARED/config" "$release_dir/config"; then
    log_error "Failed to link shared configuration"
    rm -rf "$release_dir"
    return 1
  fi
  switch_link "$release_dir" || {
    log_error "Failed to switch current release"
    return 1
  }
  log_info "Current release switched to: $release_dir"

  if restart_service; then
    health_wait "$version" && healthy=1
  else
    log_error "Failed to restart $DEPLOY_SERVICE"
  fi
  if ((healthy == 1)); then
    log_info "Health check passed for version $version"
    cleanup_old_releases
    return 0
  fi
  log_error "Health check failed for version $version"
  auto_rollback "$previous"
}

cmd_deploy() {
  local mode=deploy version="" dry=0 rc=0
  [[ "${ICECTL_DRY_RUN:-0}" == "1" ]] && dry=1

  while (($# > 0)); do
    case "$1" in
      -h | --help)
        deploy_help
        return 0
        ;;
      --list) mode=list ;;
      --rollback) mode=rollback ;;
      -n | --dry-run) dry=1 ;;
      -*)
        log_error "Unknown option: $1"
        return 64
        ;;
      *)
        if [[ -n "$version" ]]; then
          log_error "Unexpected argument: $1"
          return 64
        fi
        version="$1"
        ;;
    esac
    shift
  done

  if [[ "$mode" == deploy ]]; then
    if [[ -z "$version" ]]; then
      log_error "Missing version."
      deploy_help >&2
      return 64
    fi
    if ! valid_version "$version"; then
      log_error "Invalid version format. Example: 1.2"
      return 64
    fi
  elif [[ -n "$version" ]]; then
    log_error "A version cannot be combined with --$mode"
    return 64
  fi

  _deploy_init
  DEPLOY_DRY=$dry
  if [[ ! -d "$DEPLOY_RELEASES" ]]; then
    log_error "Releases directory not found: $DEPLOY_RELEASES"
    return 1
  fi
  if [[ "$mode" == list ]]; then
    deploy_list
    return 0
  fi
  if ((dry == 0)); then
    if [[ ! -w "$DEPLOY_RELEASES" ]]; then
      log_error "No write access to $DEPLOY_RELEASES (try sudo, or use --dry-run)"
      return 1
    fi
    deploy_lock || return 1
  fi

  case "$mode" in
    rollback) deploy_rollback || rc=$? ;;
    deploy) deploy_release "$version" || rc=$? ;;
  esac

  if ((dry == 0)); then
    deploy_audit "mode=$mode version=${version:-n/a} exit=$rc user=${USER:-unknown}"
    exec 200>&-
  fi
  return "$rc"
}

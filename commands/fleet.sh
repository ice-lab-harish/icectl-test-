#!/usr/bin/env bash

# Fleet execution command for icectl

cmd_fleet() {
  local fleet_dir="$HOME/task10-fleet"
  local fleet_script="$fleet_dir/fleet.sh"

  if [[ ! -f "$fleet_script" ]]; then
    log_error "Fleet script not found: $fleet_script"
    return 1
  fi

  if [[ ! -f "$fleet_dir/inventory.ini" ]]; then
    log_error "Fleet inventory not found: $fleet_dir/inventory.ini"
    return 1
  fi

  log_info "Starting fleet execution."

  if (
    cd "$fleet_dir" &&
      bash "$fleet_script" "$@"
  ); then
    log_info "Fleet execution completed."
  else
    local rc=$?
    log_error "Fleet execution failed with exit code $rc."
    return "$rc"
  fi
}

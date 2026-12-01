#!/usr/bin/env bash

# Health check command for icectl

cmd_health() {
  log_info "Starting system health check."

  echo "Hostname: $(hostname)"
  echo "Uptime: $(uptime -p)"
  echo "Disk usage:"
  df -h /

  log_info "System health check completed."
}

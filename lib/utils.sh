#!/usr/bin/env bash

# Shared utility functions for icectl

# Check whether a command exists
command_exists() {
  command -v "$1" >/dev/null 2>&1
}

# Verify that a required external command is installed
require_command() {
  local cmd="$1"

  if ! command_exists "$cmd"; then
    log_error "Required command not found: $cmd"
    return 1
  fi
}

# Verify that a required argument is not empty
require_arg() {
  local value="$1"
  local name="$2"

  if [[ -z "$value" ]]; then
    log_error "Missing required argument: $name"
    return 1
  fi
}

# Create a directory if it does not already exist
ensure_dir() {
  local dir="$1"

  if [[ -d "$dir" ]]; then
    return 0
  fi

  if ! mkdir -p "$dir"; then
    log_error "Failed to create directory: $dir"
    return 1
  fi
}

# Print an error and exit
die() {
  log_error "$*"
  exit 1
}

# Escape text for safe inclusion in HTML
_html_escape() {
  local v="$1"
  v="${v//&/&amp;}"
  v="${v//</&lt;}"
  v="${v//>/&gt;}"
  v="${v//\"/&quot;}"
  v="${v//\'/&#39;}"
  printf '%s' "$v"
}

#!/usr/bin/env bash
#
# Connects to a Cisco IOS XE sandbox, applies a harmless dummy config change,
# fetches the running configuration, and commits it into the current Git repo.

set -o errexit
set -o nounset
set -o pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly EXPECT_SCRIPT="$SCRIPT_DIR/sandbox_session.expect"

readonly SANDBOX_HOST='devnetsandboxiosxec9k.cisco.com'
readonly SANDBOX_USER='alexharv074'
readonly SANDBOX_PASS='_43N4bE7wo_rqBXK'

readonly DEVICE_NAME='catalyst9000-always-on'
readonly CONFIG_PATH="$SCRIPT_DIR/$DEVICE_NAME.cfg"

usage() {
  cat <<EOF
Usage:
  ./sandbox_backup.sh

This script:
  1. Logs into the Cisco sandbox
  2. Applies a harmless dummy config change
  3. Fetches the full running config
  4. Commits the config into the current Git repo

Defaults:
  Host:        $SANDBOX_HOST
  Username:    $SANDBOX_USER
  Device name: $DEVICE_NAME
  Config path: $CONFIG_PATH
EOF
}

log() {
  local message="$1"
  printf '%s\n' "$message"
}

die() {
  local message="$1"
  printf 'ERROR: %s\n' "$message" >&2
  exit 1
}

require_command() {
  local cmd="$1"

  if ! command -v "$cmd" >/dev/null 2>&1; then
    die "Required command not found: $cmd"
  fi
}

validate_files() {
  if [[ ! -x "$EXPECT_SCRIPT" ]]; then
    die "Expect script is missing or not executable: $EXPECT_SCRIPT"
  fi
}

init_repo() {
  if ! git -C "$SCRIPT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    die "Current directory is not inside a Git repository: $SCRIPT_DIR"
  fi

  if [[ -z "$(git -C "$SCRIPT_DIR" config --get user.name || true)" ]]; then
    git -C "$SCRIPT_DIR" config user.name 'Sandbox Config Backup'
  fi

  if [[ -z "$(git -C "$SCRIPT_DIR" config --get user.email || true)" ]]; then
    git -C "$SCRIPT_DIR" config user.email 'sandbox-config-backup@example.invalid'
  fi
}

normalize_capture() {
  local raw_capture="$1"
  local normalized_capture="$2"

  tr -d '\r' < "$raw_capture" > "$normalized_capture"
}

extract_running_config() {
  local normalized_capture="$1"

  awk '
    $0 ~ /(^|#)[[:space:]]*show running-config[[:space:]]*$/ {
      capture = 1
      next
    }
    capture && $0 ~ /^[^[:space:]]+#[[:space:]]*$/ {
      capture = 0
      next
    }
    capture && $0 ~ /^[^[:space:]]+#[[:space:]]*(exit|logout)[[:space:]]*$/ {
      capture = 0
      next
    }
    capture {
      print
    }
  ' "$normalized_capture" > "$CONFIG_PATH"

  if [[ ! -s "$CONFIG_PATH" ]]; then
    die "Failed to extract running-config into $CONFIG_PATH"
  fi
}

commit_config() {
  local timestamp
  timestamp="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"

  git -C "$SCRIPT_DIR" add "$DEVICE_NAME.cfg"

  if git -C "$SCRIPT_DIR" diff --cached --quiet --exit-code; then
    log 'No config change detected; nothing to commit.'
    return
  fi

  git -C "$SCRIPT_DIR" commit \
    -m "Backup running-config from $DEVICE_NAME ($timestamp)" >/dev/null

  log "Committed $CONFIG_PATH"
}

build_dummy_cmd() {
  local token="$1"
  printf 'banner exec @git-backup-token %s@' "$token"
}

build_dummy_token() {
  openssl rand -hex 4
}

run_expect_session() {
  local raw_capture="$1"
  local dummy_cmd="$2"

  "$EXPECT_SCRIPT" \
    "$SANDBOX_HOST" \
    "$SANDBOX_USER" \
    "$SANDBOX_PASS" \
    "$raw_capture" \
    "$dummy_cmd"
}

main() {
  local raw_capture
  local normalized_capture
  local dummy_token
  local dummy_cmd

  if [[ "${1:-}" == '--help' ]]; then
    usage
    return 0
  fi

  require_command expect
  require_command git
  require_command ssh
  require_command awk
  require_command tr
  require_command mktemp
  require_command date
  require_command openssl

  validate_files
  init_repo

  raw_capture="$(mktemp)"
  normalized_capture="$(mktemp)"
  dummy_token="$(build_dummy_token)"
  dummy_cmd="$(build_dummy_cmd "$dummy_token")"

  trap 'rm -f "${raw_capture:-}" "${normalized_capture:-}"' EXIT

  log "Connecting to $SANDBOX_HOST as $SANDBOX_USER..."
  log "Applying dummy config change: $dummy_cmd"
  run_expect_session "$raw_capture" "$dummy_cmd"

  normalize_capture "$raw_capture" "$normalized_capture"
  extract_running_config "$normalized_capture"
  commit_config
}

if [[ "$0" == "${BASH_SOURCE[0]}" ]]; then
  main "$@"
fi

#!/usr/bin/env bash

set -Eeuo pipefail

COMMON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${COMMON_DIR}/../.." && pwd)"
CONFIG_FILE="${PROJECT_DIR}/config/versions.env"

# shellcheck disable=SC1090
source "${CONFIG_FILE}"

LOG_DIR="${PROJECT_DIR}/logs"
mkdir -p "${LOG_DIR}"

CURRENT_STAGE="startup"
CURRENT_LOG="${LOG_DIR}/automation.log"

_timestamp() {
  date '+%Y-%m-%d %H:%M:%S'
}

log() {
  printf '[%s] %s\n' "$(_timestamp)" "$*" | tee -a "${CURRENT_LOG}"
}

warn() {
  printf '[%s] WARNING: %s\n' "$(_timestamp)" "$*" | tee -a "${CURRENT_LOG}" >&2
}

fatal() {
  printf '[%s] ERROR: %s\n' "$(_timestamp)" "$*" | tee -a "${CURRENT_LOG}" >&2
  exit 1
}

on_error() {
  local rc=$?
  local line=${BASH_LINENO[0]:-unknown}
  local command=${BASH_COMMAND:-unknown}
  printf '[%s] FAILED stage=%s rc=%s line=%s command=%q\n' \
    "$(_timestamp)" "${CURRENT_STAGE}" "${rc}" "${line}" "${command}" \
    | tee -a "${CURRENT_LOG}" >&2
  exit "${rc}"
}
trap on_error ERR

start_stage() {
  CURRENT_STAGE="$1"
  CURRENT_LOG="${LOG_DIR}/${CURRENT_STAGE}.log"
  : > "${CURRENT_LOG}"
  log "Starting stage: ${CURRENT_STAGE}"
}

run_logged() {
  local -a status

  log "+ $*"

  if "$@" 2>&1 | tee -a "${CURRENT_LOG}"; then
    return 0
  else
    status=("${PIPESTATUS[@]}")

    if (( status[0] != 0 )); then
      return "${status[0]}"
    fi

    return "${status[1]}"
  fi
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || fatal "Required command not found: $1"
}

require_file() {
  [[ -f "$1" ]] || fatal "Required file not found: $1"
}

require_dir() {
  [[ -d "$1" ]] || fatal "Required directory not found: $1"
}

assert_equals() {
  local expected="$1"
  local actual="$2"
  local label="$3"
  [[ "${actual}" == "${expected}" ]] || fatal "${label}: expected '${expected}', got '${actual}'"
}

source_openrv_environment() {
  assert_equals "${EXPECTED_MSYSTEM}" "${MSYSTEM:-}" "MSYS2 environment"
  assert_equals "${EXPECTED_ARCH}" "$(uname -m)" "Architecture"

  [[ -n "${QT_HOME:-}" ]] || fatal "QT_HOME is not set."

  require_dir "${QT_HOME}"

  log "Using existing MSYS2 MINGW64 build environment."
  log "QT_HOME=${QT_HOME}"
}

is_pe_x64() {
  file "$1" 2>/dev/null | grep -q 'PE32+.*x86-64'
}

openrv_source_dir() {
  printf '%s\n' "${1:-${OPENRV_SOURCE_DIR}}"
}

available_disk_kib() {
  df -Pk "$1" | awk 'END {print $4}'
}

check_disk_space() {
  local path="$1"
  local minimum_gib="$2"
  local mode="${3:-require}"
  local available_kib minimum_kib available_gib

  [[ "${minimum_gib}" =~ ^[0-9]+$ ]] \
    || fatal "Invalid disk-space threshold: ${minimum_gib}"

  available_kib="$(available_disk_kib "${path}")"

  [[ "${available_kib}" =~ ^[0-9]+$ ]] \
    || fatal "Unable to determine available disk space: ${path}"

  minimum_kib=$((minimum_gib * 1024 * 1024))

  available_gib="$(awk -v kib="${available_kib}" \
    'BEGIN {printf "%.2f", kib / 1048576}')"

  log "Available disk space at ${path}: ${available_gib} GiB"
  log "Recommended minimum: ${minimum_gib} GiB"

  if (( available_kib < minimum_kib )); then
    if [[ "${mode}" == "warn" ]]; then
      warn "Available disk space is below the recommended minimum."
    else
      fatal "Insufficient disk space at ${path}."
    fi
  else
    log "Disk-space check passed."
  fi
}

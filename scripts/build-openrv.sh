#!/usr/bin/env bash

set -Eeuo pipefail
shopt -s expand_aliases

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/common.sh"

SOURCE_DIR="${OPENRV_SOURCE_DIR}"
MODE="build"

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--source DIR] [--prepare-source|--configure-only|--build]

Default: reproduce the validated OpenRV ${OPENRV_VERSION} / ${VFX_PLATFORM} Windows build.

Run from a provisioned MSYS2 MINGW64 shell.
USAGE
}

while (($#)); do
  case "$1" in
    --source)
      (($# >= 2)) || fatal "--source requires a directory."
      SOURCE_DIR="$2"
      shift 2
      ;;
    --prepare-source)
      MODE="prepare"
      shift
      ;;
    --configure-only)
      MODE="configure"
      shift
      ;;
    --build)
      MODE="build"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      fatal "Unknown argument: $1"
      ;;
  esac
done

start_stage "build-openrv"

# Verify the provisioned Windows environment.
source_openrv_environment

for cmd in git cmake python python3 qmake cl sccache file; do
  require_command "${cmd}"
done

assert_equals "${CMAKE_VERSION}" \
  "$(cmake --version | awk 'NR==1 {print $3}')" "CMake version"

assert_equals "${PYTHON_VERSION}" \
  "$(python --version | awk '{print $2}')" "System Python version"

assert_equals "${QT_VERSION}" \
  "$(qmake -query QT_VERSION)" "Qt version"

run_logged git --version
run_logged sccache --version
run_logged df -h /c

# Prepare OpenRV source.
if [[ ! -d "${SOURCE_DIR}/.git" ]]; then
  [[ ! -e "${SOURCE_DIR}" ]] \
    || fatal "${SOURCE_DIR} exists but is not a Git repository."

  run_logged git clone --recursive --branch "${OPENRV_TAG}" \
    "${OPENRV_REPOSITORY}" "${SOURCE_DIR}"
else
  remote="$(git -C "${SOURCE_DIR}" remote get-url origin)"

  [[ "${remote}" == "${OPENRV_REPOSITORY}" ||
     "${remote}" == "git@github.com:AcademySoftwareFoundation/OpenRV.git" ]] \
    || fatal "Unexpected OpenRV origin: ${remote}"
fi

actual_tag="$(git -C "${SOURCE_DIR}" describe --tags --exact-match 2>/dev/null || true)"
assert_equals "${OPENRV_TAG}" "${actual_tag}" "OpenRV checkout"

run_logged git -C "${SOURCE_DIR}" submodule sync --recursive
run_logged git -C "${SOURCE_DIR}" submodule update --init --recursive

run_logged bash "${SCRIPT_DIR}/apply-openrv-patches.sh" \
  --source "${SOURCE_DIR}"

if [[ "${MODE}" == "prepare" ]]; then
  log "Source preparation completed."
  exit 0
fi

# Check available disk space before configuration or compilation.
if [[ -f "${SOURCE_DIR}/_build/stage/app/bin/rv.exe" ]]; then
  log "Existing compiled build detected."
  check_disk_space "${SOURCE_DIR}" "${MIN_BUILD_FREE_GIB}" warn
else
  log "Fresh or incomplete build detected."
  check_disk_space "${SOURCE_DIR}" "${MIN_BUILD_FREE_GIB}" require
fi

cd "${SOURCE_DIR}"

export RV_VFX_PLATFORM="${VFX_PLATFORM}"

# OpenRV's rvcmds.sh manages its own environment and error handling.
set +e
set +u
set +o pipefail
trap - ERR

# shellcheck disable=SC1091
source rvcmds.sh
source_rc=$?

set -Eeuo pipefail
trap on_error ERR

(( source_rc == 0 )) || fatal "Failed to source rvcmds.sh."

# Verify the initialized OpenRV environment.
assert_equals "${VFX_PLATFORM}" \
  "${RV_VFX_PLATFORM}" "VFX Platform"

assert_equals "${MSVC_GENERATOR}" \
  "${CMAKE_GENERATOR}" "CMake generator"

assert_equals "-T ${MSVC_TOOLSET}" \
  "${RV_TOOLCHAIN}" "MSVC toolset"

assert_equals "-A ${MSVC_ARCH}" \
  "${CMAKE_WIN_ARCH}" "MSVC architecture"

assert_equals "${BUILD_TYPE}" \
  "${RV_BUILD_TYPE}" "Build type"

assert_equals "${CMAKE_VERSION}" \
  "$(cmake --version | awk 'NR==1 {print $3}')" "CMake version after rvcmds.sh"

assert_equals "${QT_VERSION}" \
  "$(qmake -query QT_VERSION)" "Qt version after rvcmds.sh"

log "RV_HOME=${RV_HOME}"
log "RV_BUILD_DIR=${RV_BUILD_DIR}"
log "RV_INST_DIR=${RV_INST_DIR}"
log "RV_BUILD_PARALLELISM=${RV_BUILD_PARALLELISM}"
log "WIN_PERL=${WIN_PERL}"

# OpenRV aliases must run without the wrapper's strict shell options.
# Capture both the OpenRV command and tee exit statuses.
restore_shell_options() {
  set -Eeuo pipefail
  trap on_error ERR
}

check_stage_status() {
  local stage="$1"
  local command_rc="$2"
  local tee_rc="$3"

  (( command_rc == 0 )) \
    || fatal "${stage} failed with exit code ${command_rc}."

  (( tee_rc == 0 )) \
    || fatal "${stage} logging failed with exit code ${tee_rc}."
}

# Install OpenRV's build-time Python requirements.
log "Running rvsetup."

set +e
set +u
set +o pipefail
trap - ERR

rvsetup 2>&1 | tee -a "${CURRENT_LOG}"
stage_status=("${PIPESTATUS[@]}")

restore_shell_options
check_stage_status "rvsetup" "${stage_status[@]}"

# Configure OpenRV.
log "Running rvcfg with the validated decoder list."

set +e
set +u
set +o pipefail
trap - ERR

rvcfg -DRV_FFMPEG_NON_FREE_DECODERS_TO_ENABLE="${FFMPEG_DECODERS}" \
  2>&1 | tee -a "${CURRENT_LOG}"
stage_status=("${PIPESTATUS[@]}")

restore_shell_options
check_stage_status "rvcfg" "${stage_status[@]}"

# Validate CMake configuration.
cache="${RV_BUILD_DIR}/CMakeCache.txt"
require_file "${cache}"

cache_value() {
  awk -v key="$1" '
    index($0, key ":") == 1 {
      sub(/^[^=]*=/, "")
      sub(/\r$/, "")
      print
      exit
    }
  ' "${cache}"
}

assert_equals "${VFX_PLATFORM}" \
  "$(cache_value RV_VFX_PLATFORM)" "Cached VFX Platform"

assert_equals "${FFMPEG_VERSION}" \
  "$(cache_value RV_FFMPEG)" "Cached FFmpeg version"

assert_equals "${FFMPEG_DECODERS}" \
  "$(cache_value RV_FFMPEG_NON_FREE_DECODERS_TO_ENABLE)" "Cached FFmpeg decoders"

assert_equals "${MSVC_GENERATOR}" \
  "$(cache_value CMAKE_GENERATOR)" "Cached generator"

assert_equals "${MSVC_TOOLSET}" \
  "$(cache_value CMAKE_GENERATOR_TOOLSET)" "Cached toolset"

assert_equals "${MSVC_ARCH}" \
  "$(cache_value CMAKE_GENERATOR_PLATFORM)" "Cached architecture"

assert_equals "${BUILD_TYPE}" \
  "$(cache_value CMAKE_BUILD_TYPE)" "Cached build type"

assert_equals "${QT_VERSION}" \
  "$(cache_value RV_DEPS_QT_VERSION)" "Cached Qt version"

log "CMake cache validation passed."

if [[ "${MODE}" == "configure" ]]; then
  log "Configuration completed."
  exit 0
fi

# Compile using OpenRV's native build and error reporting.
log "Running rvbuild."

set +e
set +u
set +o pipefail
trap - ERR

rvbuild 2>&1 | tee -a "${CURRENT_LOG}"
stage_status=("${PIPESTATUS[@]}")

restore_shell_options
check_stage_status "rvbuild" "${stage_status[@]}"

# Validate the staged Windows executable.
staged_rv="${RV_BUILD_DIR}/stage/app/bin/rv.exe"

require_file "${staged_rv}"
run_logged file "${staged_rv}"

is_pe_x64 "${staged_rv}" \
  || fatal "Staged RV executable is not PE x86-64."

log "OpenRV build completed successfully."
log "Packaging is a separate stage."

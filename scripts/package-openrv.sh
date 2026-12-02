#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/common.sh"

SOURCE_DIR="${OPENRV_SOURCE_DIR}"
OUTPUT_DIR="${PROJECT_DIR}/output"

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--source DIR] [--output DIR]

Installs, verifies, and packages OpenRV ${OPENRV_VERSION} / ${VFX_PLATFORM}.

Options:
  --source DIR    OpenRV source directory.
                  Default: ${OPENRV_SOURCE_DIR}
  --output DIR    Archive output directory.
                  Default: ${PROJECT_DIR}/output
  -h, --help      Show this help.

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
    --output)
      (($# >= 2)) || fatal "--output requires a directory."
      OUTPUT_DIR="$2"
      shift 2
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

start_stage "package-openrv"
source_openrv_environment

for cmd in git cmake file zip unzip sha256sum cygpath; do
  require_command "${cmd}"
done

require_dir "${SOURCE_DIR}"
require_dir "${SOURCE_DIR}/.git"

SOURCE_DIR="$(cd "${SOURCE_DIR}" && pwd)"
mkdir -p "${OUTPUT_DIR}"
OUTPUT_DIR="$(cd "${OUTPUT_DIR}" && pwd)"

# Verify the upstream source repository and release tag.
remote="$(git -C "${SOURCE_DIR}" remote get-url origin 2>/dev/null || true)"

[[ "${remote}" == "${OPENRV_REPOSITORY}" ||
   "${remote}" == "git@github.com:AcademySoftwareFoundation/OpenRV.git" ]] \
  || fatal "Unexpected OpenRV origin: ${remote:-unknown}"

actual_tag="$(git -C "${SOURCE_DIR}" describe --tags --exact-match 2>/dev/null || true)"
assert_equals "${OPENRV_TAG}" "${actual_tag}" "OpenRV checkout"

# Verify the existing build configuration.
BUILD_DIR="${SOURCE_DIR}/_build"
cache="${BUILD_DIR}/CMakeCache.txt"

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
  "$(cache_value RV_VFX_PLATFORM)" "VFX Platform"

assert_equals "${BUILD_TYPE}" \
  "$(cache_value CMAKE_BUILD_TYPE)" "Build type"

assert_equals "${MSVC_GENERATOR}" \
  "$(cache_value CMAKE_GENERATOR)" "CMake generator"

assert_equals "${MSVC_TOOLSET}" \
  "$(cache_value CMAKE_GENERATOR_TOOLSET)" "MSVC toolset"

assert_equals "${MSVC_ARCH}" \
  "$(cache_value CMAKE_GENERATOR_PLATFORM)" "Architecture"

assert_equals "${QT_VERSION}" \
  "$(cache_value RV_DEPS_QT_VERSION)" "Qt version"

assert_equals "${FFMPEG_VERSION}" \
  "$(cache_value RV_FFMPEG)" "FFmpeg version"

assert_equals "${FFMPEG_DECODERS}" \
  "$(cache_value RV_FFMPEG_NON_FREE_DECODERS_TO_ENABLE)" "FFmpeg decoders"

assert_equals "${BUNDLED_PYTHON_VERSION}" \
  "$(cache_value RV_DEPS_PYTHON3_VERSION)" "Bundled Python version"

# Verify that compilation has completed.
STAGED_RV="${BUILD_DIR}/stage/app/bin/rv.exe"

require_file "${STAGED_RV}"

is_pe_x64 "${STAGED_RV}" \
  || fatal "Staged RV executable is not PE x86-64."

run_logged file "${STAGED_RV}"
run_logged df -h "${SOURCE_DIR}" "${OUTPUT_DIR}"
# Check space for the temporary installation and compressed archive.
log "Checking packaging disk-space requirements."

check_disk_space "${SOURCE_DIR}" "${MIN_PACKAGE_FREE_GIB}" require
check_disk_space "${OUTPUT_DIR}" "${MIN_PACKAGE_FREE_GIB}" require

ARCHIVE="${OUTPUT_DIR}/${OUTPUT_NAME}"
CHECKSUM="${ARCHIVE}.sha256"
MANIFEST="${OUTPUT_DIR}/OpenRV-${OPENRV_VERSION}-build-manifest.txt"

# Refuse to overwrite previously generated artifacts.
for artifact in "${ARCHIVE}" "${CHECKSUM}" "${MANIFEST}"; do
  [[ ! -e "${artifact}" ]] \
    || fatal "Output already exists: ${artifact}"
done

# Install into a fresh temporary directory.
# Preserve the user's existing _install directory.
PACKAGE_ROOT="OpenRV-${OPENRV_VERSION}"
WORK_DIR="$(mktemp -d "${SOURCE_DIR}/_package-work.XXXXXX")"
INSTALL_DIR="${WORK_DIR}/${PACKAGE_ROOT}"

TEMP_ARCHIVE="${OUTPUT_DIR}/.${OUTPUT_NAME%.zip}.partial.zip"

[[ ! -e "${TEMP_ARCHIVE}" ]] \
  || fatal "Partial archive already exists: ${TEMP_ARCHIVE}"

cleanup() {
  local rc=$?

  if (( rc == 0 )); then
    rm -rf -- "${WORK_DIR}"
  else
    printf 'Packaging failed. Installation retained at: %s\n' \
      "${WORK_DIR}" >&2
  fi

  rm -f -- "${TEMP_ARCHIVE}"
}

trap cleanup EXIT

log "Installing OpenRV into a fresh packaging directory."

# Equivalent to the upstream rvinst CMake installation command,
# but with an explicit clean installation prefix.
run_logged cmake --install "$(cygpath -m "${BUILD_DIR}")" \
  --prefix "$(cygpath -m "${INSTALL_DIR}")" \
  --config "${BUILD_TYPE}"

# Validate the installed runtime layout.
log "Validating installed runtime components."

required_files=(
  "bin/rv.exe"
  "bin/rvio.exe"
  "bin/python.exe"
  "bin/python311.dll"
  "bin/Qt6Core.dll"
  "bin/avcodec-62.dll"
  "bin/OpenColorIO_2_4.dll"
  "bin/OpenImageIO.dll"
  "bin/vcruntime140.dll"
  "bin/msvcp140.dll"
  "PlugIns/Qt/platforms/qwindows.dll"
  "lib/site-packages/opentimelineio/_otio.cp311-win_amd64.pyd"
)

for relative_path in "${required_files[@]}"; do
  require_file "${INSTALL_DIR}/${relative_path}"
  log "Verified: ${relative_path}"
done

for relative_path in bin/rv.exe bin/rvio.exe bin/python.exe; do
  is_pe_x64 "${INSTALL_DIR}/${relative_path}" \
    || fatal "Not a PE x86-64 executable: ${relative_path}"
done

log "Installed runtime component validation passed."

# Create the archive directly in the requested output directory.
log "Creating ZIP archive."

(
  cd "${WORK_DIR}"
  run_logged zip -q -r "${TEMP_ARCHIVE}" "${PACKAGE_ROOT}"
)

# Validate the compressed archive before publishing it.
run_logged unzip -tq "${TEMP_ARCHIVE}"

mv -- "${TEMP_ARCHIVE}" "${ARCHIVE}"

# Create a portable SHA-256 checksum.
(
  cd "${OUTPUT_DIR}"
  sha256sum "${OUTPUT_NAME}" > "${OUTPUT_NAME}.sha256"
  run_logged sha256sum -c "${OUTPUT_NAME}.sha256"
)

# Generate the build manifest.
{
  echo "Packaging timestamp: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  echo "Platform: Windows"
  echo "Architecture: ${MSVC_ARCH}"
  echo "OpenRV version: ${OPENRV_VERSION}"
  echo "OpenRV tag: ${actual_tag}"
  echo "OpenRV commit: $(git -C "${SOURCE_DIR}" rev-parse HEAD)"
  echo "VFX Platform: ${VFX_PLATFORM}"
  echo "Build type: ${BUILD_TYPE}"
  echo "CMake generator: ${MSVC_GENERATOR}"
  echo "MSVC toolset: ${MSVC_TOOLSET}"
  echo "Qt: ${QT_VERSION}"
  echo "Bundled Python: ${BUNDLED_PYTHON_VERSION}"
  echo "FFmpeg: ${FFMPEG_VERSION}"
  echo "FFmpeg decoders: ${FFMPEG_DECODERS}"
  echo "Archive: ${OUTPUT_NAME}"
  echo "SHA-256: $(awk '{print $1}' "${CHECKSUM}")"
  echo "Installed runtime component validation: PASSED"
  echo "Executable architecture validation: PASSED"
  echo "ZIP integrity validation: PASSED"
  echo "Independent workstation runtime validation: Not performed"
  echo
  echo "Source modifications:"
  git -C "${SOURCE_DIR}" status --short --untracked-files=no
} > "${MANIFEST}"

log "Packaging completed successfully."
log "Archive: ${ARCHIVE}"
log "Checksum: ${CHECKSUM}"
log "Manifest: ${MANIFEST}"

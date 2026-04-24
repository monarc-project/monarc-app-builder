#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="${ROOT_DIR}/dist"
PACKAGES_DIR="${DIST_DIR}/packages"
WORK_DIR="${DIST_DIR}/.package-work"

target="${1:-windows-amd64}"
src_dir="${DIST_DIR}/${target}"
binary_path="${src_dir}/monarc-local.exe"
archive_name="monarc-local-${target}"

if [[ ! -f "${binary_path}" ]]; then
  echo "error: expected Windows binary at ${binary_path}" >&2
  exit 1
fi

mkdir -p "${PACKAGES_DIR}" "${WORK_DIR}"

stage_dir="${WORK_DIR}/${archive_name}"
rm -rf "${stage_dir}"
mkdir -p "${stage_dir}"
cp -R "${src_dir}/." "${stage_dir}/"
cp "${ROOT_DIR}/scripts/monarc-windows-launcher.ps1" "${stage_dir}/monarc-local-gui.ps1"

cat > "${stage_dir}/Monarc Local.bat" <<'EOF'
@echo off
setlocal
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Sta -WindowStyle Hidden -File "%~dp0monarc-local-gui.ps1"
EOF

if command -v zip >/dev/null 2>&1; then
  (
    cd "${WORK_DIR}"
    rm -f "${PACKAGES_DIR}/${archive_name}.zip"
    zip -r -q "${PACKAGES_DIR}/${archive_name}.zip" "${archive_name}"
  )
else
  tar -C "${WORK_DIR}" -czf "${PACKAGES_DIR}/${archive_name}.tar.gz" "${archive_name}"
fi

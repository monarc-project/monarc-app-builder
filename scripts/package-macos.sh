#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="${ROOT_DIR}/dist"
PACKAGES_DIR="${DIST_DIR}/packages"
WORK_DIR="${DIST_DIR}/.package-work"

target="${1:-darwin-arm64}"
src_dir="${DIST_DIR}/${target}"
binary_path="${src_dir}/monarc-local"
archive_name="monarc-local-${target}"
app_name="Monarc Local"
bundle_version="${MONARC_PACKAGE_VERSION:-0.0.0-dev}"
codesign_identity="${MONARC_CODESIGN_IDENTITY:-}"
notary_profile="${MONARC_NOTARY_KEYCHAIN_PROFILE:-}"
notary_keychain="${MONARC_NOTARY_KEYCHAIN:-}"
system_xattr="/usr/bin/xattr"

sanitize_version() {
  local raw="${1#v}"
  raw="$(printf '%s' "${raw}" | tr -cs 'A-Za-z0-9.+:~-' '-')"
  raw="${raw#-}"
  raw="${raw%-}"
  if [[ -z "${raw}" ]]; then
    raw="0.0.0-dev"
  fi
  printf '%s' "${raw}"
}

have_cmd() {
  command -v "$1" >/dev/null 2>&1
}

create_zip_archive() {
  local source_dir="$1"
  local app_bundle_name="$2"
  local output_path="$3"

  rm -f "${output_path}"
  if have_cmd ditto; then
    (
      cd "${source_dir}"
      ditto -c -k --sequesterRsrc --keepParent "${app_bundle_name}.app" "${output_path}"
    )
    return
  fi

  if have_cmd zip; then
    (
      cd "${source_dir}"
      zip -r -q "${output_path}" "${app_bundle_name}.app"
    )
    return
  fi

  echo "error: zip archive requires either ditto or zip on macOS" >&2
  exit 1
}

maybe_codesign_file() {
  local path="$1"

  if [[ -z "${codesign_identity}" ]] || ! have_cmd codesign || [[ ! -e "${path}" ]]; then
    return
  fi

  if have_cmd file && ! file -b "${path}" | grep -q "Mach-O"; then
    return
  fi

  codesign \
    --force \
    --sign "${codesign_identity}" \
    --options runtime \
    --timestamp \
    "${path}"
}

notarize_app() {
  local app_path="$1"
  local app_parent_dir="$2"
  local tmp_zip="${WORK_DIR}/${archive_name}-notary.zip"
  local -a args

  if [[ -z "${notary_profile}" ]]; then
    return
  fi
  if [[ -z "${codesign_identity}" ]]; then
    echo "error: MONARC_NOTARY_KEYCHAIN_PROFILE requires MONARC_CODESIGN_IDENTITY" >&2
    exit 1
  fi
  if ! have_cmd xcrun; then
    echo "error: xcrun is required for notarization" >&2
    exit 1
  fi

  create_zip_archive "${app_parent_dir}" "${app_name}" "${tmp_zip}"

  args=(notarytool submit "${tmp_zip}" --keychain-profile "${notary_profile}" --wait)
  if [[ -n "${notary_keychain}" ]]; then
    args+=(--keychain "${notary_keychain}")
  fi
  xcrun "${args[@]}"

  xcrun stapler staple "${app_path}"
  xcrun stapler validate "${app_path}"
  rm -f "${tmp_zip}"
}

if [[ ! -x "${binary_path}" ]]; then
  echo "error: expected macOS binary at ${binary_path}" >&2
  exit 1
fi

mkdir -p "${PACKAGES_DIR}" "${WORK_DIR}"
bundle_version="$(sanitize_version "${bundle_version}")"

stage_dir="${WORK_DIR}/${archive_name}"
app_dir="${stage_dir}/${app_name}.app"
rm -rf "${stage_dir}"
mkdir -p "${app_dir}/Contents/MacOS" "${app_dir}/Contents/Resources/bin" "${app_dir}/Contents/Resources/compose"

cp "${binary_path}" "${app_dir}/Contents/Resources/bin/monarc-local"
cp -R "${src_dir}/compose/." "${app_dir}/Contents/Resources/compose/"

if command -v swiftc >/dev/null 2>&1; then
  mkdir -p "${WORK_DIR}/swift-module-cache" "${WORK_DIR}/clang-module-cache"
  env \
    CLANG_MODULE_CACHE_PATH="${WORK_DIR}/clang-module-cache" \
    swiftc \
    -module-cache-path "${WORK_DIR}/swift-module-cache" \
    -O \
    -o "${app_dir}/Contents/MacOS/${app_name}" \
    "${ROOT_DIR}/scripts/monarc-macos-launcher.swift"
else
  cat > "${app_dir}/Contents/MacOS/${app_name}" <<'EOF'
#!/bin/sh
set -eu

APP_ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
exec "${APP_ROOT}/Resources/run-monarc.sh" help
EOF
fi

cat > "${app_dir}/Contents/Resources/run-monarc.sh" <<'EOF'
#!/bin/sh
set -eu

RESOURCE_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
BIN="${RESOURCE_DIR}/bin/monarc-local"
COMPOSE_DIR="${RESOURCE_DIR}/compose"
MONARC_HOME_DIR="${MONARC_HOME_DIR:-${HOME}/.monarc-local}"
USER_COMPOSE_DIR="${MONARC_HOME_DIR}/compose"
USER_ENV_FILE="${USER_COMPOSE_DIR}/.env"

export PATH="/opt/homebrew/bin:/usr/local/bin:/Applications/Docker.app/Contents/Resources/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

mkdir -p "${USER_COMPOSE_DIR}"
if [ ! -f "${USER_ENV_FILE}" ] && [ -f "${COMPOSE_DIR}/.env.example" ]; then
  cp "${COMPOSE_DIR}/.env.example" "${USER_ENV_FILE}"
fi

if [ -z "${MONARC_COMPOSE_FILE:-}" ]; then
  export MONARC_COMPOSE_FILE="${COMPOSE_DIR}/docker-compose.release.yml"
fi

if [ -z "${MONARC_ENV_FILE:-}" ]; then
  export MONARC_ENV_FILE="${USER_ENV_FILE}"
fi

if [ "$#" -eq 0 ]; then
  set -- help
fi

exec "${BIN}" "$@"
EOF

cat > "${app_dir}/Contents/Resources/monarc-local.command" <<'EOF'
#!/bin/sh
set -eu

RESOURCE_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
exec "${RESOURCE_DIR}/run-monarc.sh" "$@"
EOF

chmod 755 \
  "${app_dir}/Contents/MacOS/${app_name}" \
  "${app_dir}/Contents/Resources/run-monarc.sh" \
  "${app_dir}/Contents/Resources/monarc-local.command"

cat > "${app_dir}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDisplayName</key>
  <string>${app_name}</string>
  <key>CFBundleExecutable</key>
  <string>${app_name}</string>
  <key>CFBundleIdentifier</key>
  <string>${MONARC_PACKAGE_IDENTIFIER:-lu.circl.monarc.local}</string>
  <key>CFBundleName</key>
  <string>${app_name}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${bundle_version}</string>
  <key>CFBundleVersion</key>
  <string>${bundle_version}</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

if [[ -x "${system_xattr}" ]]; then
  "${system_xattr}" -cr "${app_dir}" || true
fi

if [[ -n "${codesign_identity}" ]] && have_cmd codesign; then
  maybe_codesign_file "${app_dir}/Contents/MacOS/${app_name}"
  maybe_codesign_file "${app_dir}/Contents/Resources/bin/monarc-local"
  codesign \
    --force \
    --deep \
    --sign "${codesign_identity}" \
    --options runtime \
    --timestamp \
    "${app_dir}"
  codesign --verify --deep --strict --verbose=2 "${app_dir}"
fi

notarize_app "${app_dir}" "${stage_dir}"

create_zip_archive "${stage_dir}" "${app_name}" "${PACKAGES_DIR}/${archive_name}.zip"

if [[ "${MONARC_CREATE_DMG:-0}" == "1" ]] && command -v hdiutil >/dev/null 2>&1; then
  rm -f "${PACKAGES_DIR}/${archive_name}.dmg"
  hdiutil create -volname "${app_name}" -srcfolder "${app_dir}" -ov -format UDZO "${PACKAGES_DIR}/${archive_name}.dmg" >/dev/null
fi

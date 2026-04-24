#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="${ROOT_DIR}/dist"
PACKAGES_DIR="${DIST_DIR}/packages"
WORK_DIR="${DIST_DIR}/.package-work"
HOST_OS="$(uname -s)"

target="${1:-linux-amd64}"
src_dir="${DIST_DIR}/${target}"
binary_path="${src_dir}/monarc-local"
archive_name="monarc-local-${target}"
package_version="${MONARC_PACKAGE_VERSION:-0.0.0-dev}"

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

map_deb_arch() {
  case "$1" in
    amd64) printf 'amd64' ;;
    arm64) printf 'arm64' ;;
    *) printf '%s' "$1" ;;
  esac
}

if [[ ! -x "${binary_path}" ]]; then
  echo "error: expected Linux binary at ${binary_path}" >&2
  exit 1
fi

mkdir -p "${PACKAGES_DIR}" "${WORK_DIR}"

archive_stage="${WORK_DIR}/${archive_name}"
rm -rf "${archive_stage}"
mkdir -p "${archive_stage}"
cp -R "${src_dir}/." "${archive_stage}/"
cp "${ROOT_DIR}/scripts/monarc-linux-launcher.py" "${archive_stage}/monarc-local-gui.py"

cat > "${archive_stage}/monarc-local-gui.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if command -v python3 >/dev/null 2>&1; then
  exec python3 "${SCRIPT_DIR}/monarc-local-gui.py" "$@"
fi

echo "error: python3 is required to run the MONARC desktop launcher" >&2
exec "${SCRIPT_DIR}/monarc-local" "$@"
EOF

cat > "${archive_stage}/Monarc Local.desktop" <<'EOF'
[Desktop Entry]
Version=1.0
Type=Application
Name=Monarc Local
Comment=MONARC local launcher
Exec=sh -c 'cd "$(dirname "%k")" && ./monarc-local-gui.sh'
Terminal=false
Categories=Utility;
EOF

chmod 755 "${archive_stage}/monarc-local-gui.py" "${archive_stage}/monarc-local-gui.sh" "${archive_stage}/Monarc Local.desktop"

tar -C "${WORK_DIR}" -czf "${PACKAGES_DIR}/${archive_name}.tar.gz" "${archive_name}"

deb_root="${WORK_DIR}/${archive_name}-deb"
deb_version="$(sanitize_version "${package_version}")"
deb_arch="$(map_deb_arch "${target#linux-}")"

rm -rf "${deb_root}"
mkdir -p "${deb_root}/DEBIAN" "${deb_root}/opt/monarc-local/compose" "${deb_root}/usr/bin" "${deb_root}/usr/share/applications"
cp "${binary_path}" "${deb_root}/opt/monarc-local/monarc-local"
cp -R "${src_dir}/compose/." "${deb_root}/opt/monarc-local/compose/"
cp "${ROOT_DIR}/scripts/monarc-linux-launcher.py" "${deb_root}/opt/monarc-local/monarc-local-gui.py"
ln -s /opt/monarc-local/monarc-local "${deb_root}/usr/bin/monarc-local"
ln -s /opt/monarc-local/monarc-local-gui.sh "${deb_root}/usr/bin/monarc-local-gui"

cat > "${deb_root}/opt/monarc-local/monarc-local-gui.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if command -v python3 >/dev/null 2>&1; then
  exec python3 "${SCRIPT_DIR}/monarc-local-gui.py" "$@"
fi

echo "error: python3 is required to run the MONARC desktop launcher" >&2
exec "${SCRIPT_DIR}/monarc-local" "$@"
EOF

cat > "${deb_root}/usr/share/applications/monarc-local.desktop" <<EOF
[Desktop Entry]
Version=1.0
Type=Application
Name=Monarc Local
Comment=MONARC local launcher
Exec=/opt/monarc-local/monarc-local-gui.sh
Icon=/opt/monarc-local/compose/logo-monarc.png
Terminal=false
Categories=Utility;
EOF

chmod 755 "${deb_root}/opt/monarc-local/monarc-local" "${deb_root}/opt/monarc-local/monarc-local-gui.py" "${deb_root}/opt/monarc-local/monarc-local-gui.sh"

cat > "${deb_root}/DEBIAN/control" <<EOF
Package: monarc-local
Version: ${deb_version}
Section: utils
Priority: optional
Architecture: ${deb_arch}
Maintainer: MONARC Project
Description: MONARC local launcher bundled with compose configuration
EOF

if [[ "${HOST_OS}" == "Darwin" ]] && command -v docker >/dev/null 2>&1; then
  docker run --rm \
    -v "${ROOT_DIR}:/src" \
    -w /src \
    debian:bookworm-slim \
    dpkg-deb --root-owner-group --build \
      "/src/dist/.package-work/${archive_name}-deb" \
      "/src/dist/packages/${archive_name}.deb" >/dev/null
  exit 0
fi

if ! command -v dpkg-deb >/dev/null 2>&1; then
  echo "warning: dpkg-deb not found; skipping .deb packaging for ${target}" >&2
  exit 0
fi

dpkg_build_args=(--build)
if dpkg-deb --help | grep -q -- "--root-owner-group"; then
  dpkg_build_args=(--root-owner-group --build)
fi

dpkg-deb "${dpkg_build_args[@]}" "${deb_root}" "${PACKAGES_DIR}/${archive_name}.deb" >/dev/null

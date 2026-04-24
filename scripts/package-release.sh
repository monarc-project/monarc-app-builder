#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="${ROOT_DIR}/dist"

if [[ ! -d "${DIST_DIR}" ]]; then
  echo "error: dist directory not found; run ./scripts/build-release.sh first" >&2
  exit 1
fi

targets=("$@")
if [[ ${#targets[@]} -eq 0 ]]; then
  targets=(linux-amd64 linux-arm64 darwin-amd64 darwin-arm64 windows-amd64)
fi

for target in "${targets[@]}"; do
  case "${target}" in
    linux-*)
      "${ROOT_DIR}/scripts/package-linux.sh" "${target}"
      ;;
    darwin-*)
      "${ROOT_DIR}/scripts/package-macos.sh" "${target}"
      ;;
    windows-*)
      "${ROOT_DIR}/scripts/package-windows.sh" "${target}"
      ;;
    *)
      echo "error: unsupported packaging target ${target}" >&2
      exit 1
      ;;
  esac
done

echo "Packaged artifacts created in ${DIST_DIR}/packages"

#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="${ROOT_DIR}/dist"

rm -rf "${DIST_DIR}"
mkdir -p "${DIST_DIR}"

if command -v go >/dev/null 2>&1; then
  BUILD_MODE="local-go"
elif command -v docker >/dev/null 2>&1; then
  BUILD_MODE="docker-go"
else
  echo "error: neither 'go' nor 'docker' is available in PATH" >&2
  exit 1
fi

build_target() {
  local goos="$1"
  local goarch="$2"
  local bin_name="monarc-local"
  local out_dir="${DIST_DIR}/${goos}-${goarch}"

  if [[ "${goos}" == "windows" ]]; then
    bin_name="monarc-local.exe"
  fi

  mkdir -p "${out_dir}/compose"
  cp "${ROOT_DIR}/compose/docker-compose.release.yml" "${out_dir}/compose/docker-compose.release.yml"
  cp "${ROOT_DIR}/compose/docker-compose.stage.yml" "${out_dir}/compose/docker-compose.stage.yml"
  cp "${ROOT_DIR}/compose/docker-compose.windows.yml" "${out_dir}/compose/docker-compose.windows.yml"
  cp "${ROOT_DIR}/compose/docker-entrypoint-monarc-local.sh" "${out_dir}/compose/docker-entrypoint-monarc-local.sh"
  cp "${ROOT_DIR}/compose/.env.example" "${out_dir}/compose/.env.example"
  if [[ -f "${ROOT_DIR}/compose/logo-monarc.png" ]]; then
    cp -L "${ROOT_DIR}/compose/logo-monarc.png" "${out_dir}/compose/logo-monarc.png"
  fi

  if [[ "${BUILD_MODE}" == "local-go" ]]; then
    (
      cd "${ROOT_DIR}/launcher"
      CGO_ENABLED=0 GOOS="${goos}" GOARCH="${goarch}" go build -trimpath -ldflags="-s -w" -o "${out_dir}/${bin_name}" .
    )
  else
    docker run --rm \
      -v "${ROOT_DIR}:/src" \
      -w /src/launcher \
      -e CGO_ENABLED=0 \
      -e GOOS="${goos}" \
      -e GOARCH="${goarch}" \
      golang:1.23 \
      /usr/local/go/bin/go build -trimpath -ldflags="-s -w" -o "/src/dist/${goos}-${goarch}/${bin_name}" .
  fi
}

build_target windows amd64
build_target darwin amd64
build_target darwin arm64
build_target linux amd64
build_target linux arm64

echo "Artifacts created in ${DIST_DIR}"

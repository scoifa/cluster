#!/usr/bin/env bash
set -euo pipefail

here=$(cd -- "$(dirname -- "$0")" && pwd -P)
# shellcheck source=scripts/common.sh
source "$here/common.sh"

usage() {
  cat <<'EOF'
Usage:
  bash scripts/images.sh status SERVICES_CHECKOUT RELEASE
  bash scripts/images.sh site SERVICES_CHECKOUT BUNDLE SHA256

Set SCOIFA_IMAGE_PLATFORM to linux/amd64 or linux/arm64 to build for a
different Linux architecture. The images are loaded into the local engine.
EOF
  exit 2
}

[[ $# -ge 2 ]] || usage
operation=$1
services=$(cd -- "$2" && pwd -P)
require_local_docker
platform=${SCOIFA_IMAGE_PLATFORM:-$(docker_platform)}
case "$platform" in
  linux/amd64 | linux/arm64) ;;
  *) fail 'Choose linux/amd64 or linux/arm64.' ;;
esac
build_args=(--builder default --platform "$platform" --load)

case "$operation" in
  status)
    [[ $# == 3 ]] || usage
    image="scoifa-status:$3"
    valid_status_image "$image" || fail 'Use a lowercase status release of up to 40 letters, digits, or hyphens.'
    docker buildx build "${build_args[@]}" --build-arg "RELEASE=$3" --tag "$image" "$services/status-service"
    ;;
  site)
    [[ $# == 4 ]] || usage
    bundle=$(cd -- "$3" && pwd -P)
    image="scoifa-site:sha-$4"
    valid_site_image "$image" || fail 'Provide the SHA-256 printed by lab-publish bundle.'
    docker buildx build "${build_args[@]}" --file "$services/hosting/Dockerfile" \
      --build-context "bundle=$bundle" --build-arg "BUNDLE_SHA256=$4" --tag "$image" "$services"
    ;;
  *) usage ;;
esac
test "$(docker image inspect --format '{{.Os}}/{{.Architecture}}' "$image")" = "$platform"
printf 'Built %s for %s in the local engine.\n' "$image" "$platform"

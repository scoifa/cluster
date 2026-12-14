#!/usr/bin/env bash

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

require_local_docker() {
  local endpoint
  if [[ -n ${DOCKER_CONTEXT:-} ]]; then
    endpoint=$(docker context inspect "$DOCKER_CONTEXT" --format '{{.Endpoints.docker.Host}}')
  else
    endpoint=${DOCKER_HOST:-$(docker context inspect --format '{{.Endpoints.docker.Host}}')}
  fi
  case "$endpoint" in
    unix://* | npipe://*) ;;
    *) fail 'Use a local Docker engine.' ;;
  esac
}

docker_platform() {
  case "$(docker info --format '{{.OSType}}/{{.Architecture}}')" in
    linux/x86_64 | linux/amd64) echo linux/amd64 ;;
    linux/aarch64 | linux/arm64) echo linux/arm64 ;;
    *) fail 'Use a Linux AMD64 or ARM64 Docker engine.' ;;
  esac
}

valid_status_image() {
  [[ $1 =~ ^scoifa-status:[a-z0-9][a-z0-9-]{0,39}$ ]]
}

valid_site_image() {
  [[ $1 =~ ^scoifa-site:sha-[a-f0-9]{64}$ ]]
}

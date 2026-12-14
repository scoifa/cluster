#!/usr/bin/env bash
set -euo pipefail
umask 077

here=$(cd -- "$(dirname -- "$0")" && pwd -P)
# shellcheck source=scripts/common.sh
source "$here/common.sh"
[[ $# == 1 ]] || fail 'Usage: bash scripts/rehearse.sh SERVICES_CHECKOUT'
services=$(cd -- "$1" && pwd -P)
require_local_docker
platform=$(docker_platform)
[[ ${SCOIFA_IMAGE_PLATFORM:-$platform} == "$platform" ]] || fail 'Use the Docker engine architecture for a k3d rehearsal.'

work=$(mktemp -d)
state="$work/cluster"
releases="$work/publishing"
publisher="$work/lab-publish"
mkdir -m 700 "$state"
printf 'Development cluster workspace %s\n' "$state"
images=()
# Detect writes to the caller's kubeconfig while all commands use private state.
printf 'apiVersion: v1\nkind: Config\nclusters: []\ncontexts: []\nusers: []\n# preserved by the rehearsal\n' >"$work/caller-kubeconfig"
cp -- "$work/caller-kubeconfig" "$work/caller-original"
export KUBECONFIG="$work/caller-kubeconfig"

cluster() { bash "$here/cluster.sh" "$state" "$@"; }
kube() { kubectl --kubeconfig "$state/kubeconfig" "$@"; }
lab() { "$publisher" --state "$releases" "$@"; }

cleanup() {
  local result=$? image available
  if [[ -f $state/cluster ]] && ! cluster down; then
    printf 'Cluster cleanup stopped. Retry down with workspace %s.\n' "$state" >&2
    printf 'Rehearsal image tags: %s\n' "${images[*]}" >&2
    exit 1
  fi
  if ((${#images[@]})); then
    if ! available=$(docker image ls --format '{{.Repository}}:{{.Tag}}'); then
      printf 'Could not list Docker images. Keep %s and retry cleanup of: %s\n' "$state" "${images[*]}" >&2
      exit 1
    fi
    for image in "${images[@]}"; do
      if grep -Fxq -- "$image" <<<"$available" && ! docker image rm "$image" >/dev/null; then
        printf 'Keep %s and retry removing image %s.\n' "$state" "$image" >&2
        exit 1
      fi
    done
  fi
  if [[ -n $work && $work != / && -d $state ]]; then
    rm -rf -- "$work" || result=1
  fi
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

verify_preview() (
  local revision=$1 expected=$2 address attempt
  "$publisher" --state "$releases" preview "$revision" --port 0 >"$work/preview.log" 2>&1 &
  local listener=$!
  trap 'kill "$listener" 2>/dev/null || true; wait "$listener" 2>/dev/null || true' EXIT
  for ((attempt=0; attempt<50; attempt++)); do
    address=$(sed -nE 's@^(http://127\.0\.0\.1:[0-9]+/)$@\1@p' "$work/preview.log")
    if [[ -n $address ]]; then
      local page
      page=$(curl --noproxy 127.0.0.1 -fsS --max-time 5 "$address")
      [[ $page == *"$expected"* ]] || fail "Preview for $revision did not contain the expected heading."
      exit 0
    fi
    sleep 0.2
  done
  cat "$work/preview.log" >&2
  fail 'Preview never opened its loopback listener.'
)

verify_http() (
  local target=$1 expected=$2 digest=${3:-} port attempt
  bash "$here/cluster.sh" "$state" forward "$target" >"$work/forward.log" 2>&1 &
  local listener=$!
  trap 'kill "$listener" 2>/dev/null || true; wait "$listener" 2>/dev/null || true' EXIT
  for ((attempt=0; attempt<50; attempt++)); do
    port=$(sed -nE 's/^Forwarding from 127\.0\.0\.1:([0-9]+) -> 8080.*/\1/p' "$work/forward.log")
    if [[ -n $port ]]; then
      local url="http://127.0.0.1:$port" page
      local fetch=(curl --noproxy 127.0.0.1 -fsS --max-time 5)
      "${fetch[@]}" "$url/healthz" >/dev/null
      "${fetch[@]}" "$url/readyz" >/dev/null
      if [[ $target == status ]]; then
        page=$("${fetch[@]}" "$url/status")
        [[ $page == '{"release":"'"$expected"'"}' ]] || fail 'Status service returned the wrong release.'
      else
        page=$("${fetch[@]}" -D "$work/response-headers" "$url/")
        [[ $page == *"$expected"* ]] || fail 'Hosted page returned the wrong heading.'
        tr -d '\r' <"$work/response-headers" | grep -Fxi "X-Scoifa-Bundle-Sha256: $digest" >/dev/null
        "${fetch[@]}" "$url/style.css" >"$work/served-style.css"
        cmp "$services/samples/campus-tree-guide/style.css" "$work/served-style.css"
      fi
      printf 'Verified %s health, readiness, and content for %s.\n' "$target" "$expected"
      exit 0
    fi
    sleep 0.2
  done
  cat "$work/forward.log" >&2
  fail "Could not forward $target on loopback."
)

expect_denied() {
  local namespace=$1 pod=$2 url=$3 failure
  if failure=$(kube -n "$namespace" exec "$pod" -- curl -fsS --connect-timeout 2 --max-time 3 "$url" 2>&1); then
    fail "Unexpected network access from $namespace/$pod."
  else
    local code=$?
    # A policy may reject the connection immediately or let it time out.
    if [[ $code != 7 && $code != 28 ]]; then
      printf '%s\n' "$failure" >&2
      fail "Expected a blocked connection from $namespace/$pod, got $code."
    fi
  fi
}

verify_network_and_rbac() {
  local status_address site_address namespace ownership reader
  kube -n scoifa-checks wait pod/allowed-reader pod/denied-reader --for=condition=Ready --timeout=120s
  kube -n scoifa-system wait pod/denied-egress --for=condition=Ready --timeout=120s
  status_address=$(kube -n scoifa-system get service/status -o jsonpath='{.spec.clusterIP}')
  site_address=$(kube -n scoifa-hosting get service/project-site -o jsonpath='{.spec.clusterIP}')
  kube -n scoifa-checks exec allowed-reader -- curl -fsS --retry 5 --retry-all-errors --max-time 3 "http://$status_address:8080/readyz" >/dev/null
  kube -n scoifa-checks exec allowed-reader -- curl -fsS --retry 5 --retry-all-errors --max-time 3 "http://$site_address:8080/readyz" >/dev/null
  expect_denied scoifa-checks denied-reader "http://$status_address:8080/readyz"
  expect_denied scoifa-checks denied-reader "http://$site_address:8080/readyz"
  # The hosting ingress policy allows this source. The system egress policy blocks it.
  expect_denied scoifa-system denied-egress "http://$site_address:8080/readyz"
  echo 'Verified allowed application traffic and blocked ingress and egress.'

  reader=system:serviceaccount:scoifa-system:scoifa-reader
  for namespace in scoifa-system scoifa-hosting; do
    kube -n "$namespace" --as="$reader" auth can-i get services --quiet
    kube -n "$namespace" --as="$reader" auth can-i list services --quiet
    kube -n "$namespace" --as="$reader" auth can-i list endpointslices.discovery.k8s.io --quiet
    for ownership in 'get secrets' 'patch deployments.apps' 'create pods --subresource=portforward'; do
      local -a verb
      read -ra verb <<<"$ownership"
      if kube -n "$namespace" --as="$reader" auth can-i "${verb[@]}" --quiet; then
        fail "The read-only service identity can $ownership in $namespace."
      fi
    done
  done
  if kube -n kube-system --as="$reader" auth can-i list services --quiet; then
    fail 'The read-only service identity can inspect the system namespace.'
  fi
  echo 'Verified namespaced reader access and denied secrets, mutation, and port forwarding.'
}

check_cli() {
  [[ -n ${SCOIFACTL:-} ]] || return 0
  "$SCOIFACTL" cluster status --kubeconfig "$state/kubeconfig" | jq -e '.nodes | length == 1 and all(.[]; .ready == "True")' >/dev/null
  kube -n scoifa-system create token scoifa-reader --duration=10m >"$work/reader-token"
  kube config view --raw --minify --flatten -o json | jq --rawfile token "$work/reader-token" \
    '.users[].user = {token: ($token | sub("\n$"; ""))}' >"$work/reader-kubeconfig"
  "$SCOIFACTL" services list --kubeconfig "$work/reader-kubeconfig" | jq -e \
    '(.services | map(.namespace + "/" + .name) | sort) == ["scoifa-hosting/project-site", "scoifa-system/status"]' >/dev/null
  "$SCOIFACTL" services inspect project-site --namespace scoifa-hosting --kubeconfig "$work/reader-kubeconfig" | jq -e \
    '.service.name == "project-site" and .endpoints.ready >= 1' >/dev/null
  rm -f -- "$work/reader-token" "$work/reader-kubeconfig"
  echo 'Verified scoifactl read-only service list and endpoint inspection.'
}

(cd -- "$services" && CGO_ENABLED=0 go build -trimpath -o "$publisher" ./cmd/lab-publish)
cp -R -- "$services/samples/campus-tree-guide" "$work/v1"
cp -R -- "$work/v1" "$work/v2"
sed -i 's/Campus Tree Guide/Tree Guide Field Notes/g' "$work/v2/index.html"
nonce=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
v1="sample-$nonce-v1"
v2="sample-$nonce-v2"
status_release="cluster-$nonce"

lab submit rejected "$work/v1"
lab reject rejected
if lab bundle rejected "$work/rejected-bundle"; then
  fail 'Rejected content produced a deployment bundle.'
fi
lab submit "$v1" "$work/v1"
verify_preview "$v1" 'Campus Tree Guide'
lab approve "$v1"
first=$(lab bundle "$v1" "$work/bundle-v1")
lab export "$v1" "$work/export"
diff -r -- "$work/v1" "$work/export"
lab submit "$v2" "$work/v2"
lab approve "$v2"
second=$(lab bundle "$v2" "$work/bundle-v2")
status_image="scoifa-status:$status_release"
first_image="scoifa-site:sha-$first"
second_image="scoifa-site:sha-$second"
valid_site_image "$first_image" && valid_site_image "$second_image" && [[ $first != "$second" ]] || fail 'Expected two distinct approved bundle digests.'
for image in "$status_image" "$first_image" "$second_image"; do
  if docker image inspect "$image" >/dev/null 2>&1; then fail "Image $image already exists."; fi
done
images=("$status_image" "$first_image" "$second_image")

bash "$here/images.sh" status "$services" "$status_release"
bash "$here/images.sh" site "$services" "$work/bundle-v1" "$first"
bash "$here/images.sh" site "$services" "$work/bundle-v2" "$second"
cluster start
name=$(<"$state/cluster")
[[ $(docker port "k3d-$name-server-0" 6443/tcp) =~ ^127\.0\.0\.1:[0-9]+$ ]] || fail 'K3s API is not bound exclusively to loopback.'
cluster deploy "$status_image" "$first_image" integration
verify_http status "$status_release"
verify_http project-site 'Campus Tree Guide' "$first"
verify_network_and_rbac
check_cli

backup_image="scoifa-rehearsal-backup:$nonce"
if docker image inspect "$backup_image" >/dev/null 2>&1; then fail "Image $backup_image already exists."; fi
images+=("$backup_image")
docker image tag "$first_image" "$backup_image"
docker image tag "$second_image" "$first_image"
if cluster publish "$first_image"; then
  fail 'A bundle digest mismatch was accepted for publication.'
fi
docker image tag "$backup_image" "$first_image"
verify_http project-site 'Campus Tree Guide' "$first"
cluster publish "$second_image"
verify_http project-site 'Tree Guide Field Notes' "$second"
cluster rollback
verify_http project-site 'Campus Tree Guide' "$first"
cluster restart
kube -n scoifa-system rollout status deployment/status --timeout=100s
kube -n scoifa-hosting rollout status deployment/project-site --timeout=100s
verify_http status "$status_release"
verify_http project-site 'Campus Tree Guide' "$first"
cluster status
cluster down
[[ -z $(docker ps -aq --filter "label=k3d.cluster=$name") && ! -e $state/kubeconfig ]] || fail 'The rehearsal left cluster containers or its kubeconfig.'
# An interruption before k3d creates resources leaves only the name marker.
printf '%s\n' "$name" >"$state/cluster"
cluster down
[[ ! -e $state/cluster ]] || fail 'Cleanup left an interrupted-start marker.'
cluster down
cmp "$work/caller-original" "$KUBECONFIG"
echo 'Verified two workloads, approved publishing, rollback, restart, and cleanup.'

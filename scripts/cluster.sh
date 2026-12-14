#!/usr/bin/env bash
set -euo pipefail
umask 077

here=$(cd -- "$(dirname -- "$0")" && pwd -P)
# shellcheck source=scripts/common.sh
source "$here/common.sh"
repository=$(cd -- "$here/.." && pwd -P)

usage() {
  cat <<'EOF'
Use a private directory from mktemp -d as STATE.

  bash scripts/cluster.sh STATE start
  bash scripts/cluster.sh STATE deploy STATUS_IMAGE SITE_IMAGE [local|integration]
  bash scripts/cluster.sh STATE publish SITE_IMAGE
  bash scripts/cluster.sh STATE rollback
  bash scripts/cluster.sh STATE restart
  bash scripts/cluster.sh STATE status
  bash scripts/cluster.sh STATE logs status|project-site
  bash scripts/cluster.sh STATE forward status|project-site [PORT]
  bash scripts/cluster.sh STATE down
EOF
  exit 2
}

kube() { kubectl --kubeconfig "$state/kubeconfig" "$@"; }
k3d_local() {
  [[ ! -L $state/kubeconfig && ! -L $state/k3d ]] || fail 'Use files and directories owned by this workspace for k3d.'
  KUBECONFIG="$state/kubeconfig" XDG_CONFIG_HOME="$state/k3d" k3d "$@"
}

refresh_kubeconfig() (
  temporary=$(mktemp "$state/kubeconfig.XXXXXXXX")
  trap 'rm -f -- "$temporary"' EXIT
  k3d_local kubeconfig get "$cluster" >"$temporary"
  mv -T -- "$temporary" "$state/kubeconfig"
)

verify_kubeconfig() {
  [[ ! -L $state/kubeconfig && -f $state/kubeconfig ]] || fail 'Start or restart this development cluster first.'
  local endpoint context bound
  endpoint=$(kube config view --minify -o jsonpath='{.clusters[0].cluster.server}')
  context=$(kube config current-context)
  bound=$(docker port "k3d-$cluster-server-0" 6443/tcp)
  if [[ ! $bound =~ ^127\.0\.0\.1:[0-9]+$ || $endpoint != "https://$bound" || $context != "k3d-$cluster" ]]; then
    fail 'The private kubeconfig does not identify this development cluster on loopback.'
  fi
}

wait_for_workload() {
  kube -n "$1" rollout status "deployment/$2" --timeout=100s
}

remember_image() {
  local image=$1 actual_id record
  actual_id=$(docker image inspect --format '{{.Id}}' "$image")
  [[ $actual_id =~ ^sha256:[a-f0-9]{64}$ ]] || fail "Cannot identify local image $image."
  record="$state/image-${image/:/-}"
  if [[ -e $record ]]; then
    [[ $(<"$record") == "$actual_id" ]] || fail "The local image tag $image changed. Use a new revision or a new cluster."
  else
    (set -o noclobber; printf '%s\n' "$actual_id" >"$record")
  fi
}

verify_site_image() {
  local image=$1 digest
  valid_site_image "$image" || fail 'Use the content-addressed scoifa-site image built from an approved bundle.'
  digest=$(docker image inspect --format '{{index .Config.Labels "org.scoifa.bundle.sha256"}}' "$image")
  [[ "$image" == "scoifa-site:sha-$digest" ]] || fail 'The image tag does not match the approved bundle digest label.'
  remember_image "$image"
}

deploy() (
  local status_image=$1 site_image=$2 variant=${3:-local}
  valid_status_image "$status_image" || fail 'Use a local scoifa-status image.'
  case "$variant" in local | integration) ;; *) usage ;; esac
  remember_image "$status_image"
  verify_site_image "$site_image"
  k3d_local image import --cluster "$cluster" "$status_image" "$site_image"

  render=$(mktemp -d "$state/render.XXXXXXXX")
  trap '[[ $render == "$state"/render.* ]] && rm -rf -- "$render"' EXIT
  cp -R -- "$repository/deploy" "$render/deploy"
  cat >"$render/kustomization.yaml" <<EOF
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - deploy/overlays/$variant
images:
  - name: scoifa-status
    newTag: ${status_image#*:}
  - name: scoifa-site
    newTag: ${site_image#*:}
EOF
  kube apply --validate=strict -k "$render"
  if [[ $variant == local ]]; then
    for namespace in scoifa-system scoifa-hosting; do
      kube -n "$namespace" delete networkpolicy allow-integration-probe --ignore-not-found
    done
    kube -n scoifa-system delete pod denied-egress --ignore-not-found
    kube delete namespace scoifa-checks --ignore-not-found --wait=false
  fi
  wait_for_workload scoifa-system status
  wait_for_workload scoifa-hosting project-site
)

select_workload() {
  case "$1" in
    status) namespace=scoifa-system ;;
    project-site) namespace=scoifa-hosting ;;
    *) usage ;;
  esac
}

remove_cluster() {
  # A failed start can leave either a partial cluster or just its local marker.
  # Query the engine before clearing the marker so an engine failure is retryable.
  k3d_local cluster delete "$cluster" || printf 'Checking the Docker resources for %s.\n' "$cluster" >&2
  local containers networks volumes
  containers=$(docker ps -aq --filter "label=k3d.cluster=$cluster")
  networks=$(docker network ls --format '{{.Name}}')
  volumes=$(docker volume ls --format '{{.Name}}')
  if [[ -n $containers ]] || grep -Fxq "k3d-$cluster" <<<"$networks" || grep -Fxq "k3d-$cluster-images" <<<"$volumes"; then
    fail "Docker still contains resources for $cluster. Keep the workspace and retry down."
  fi
  if [[ -d $state/k3d ]]; then rmdir -- "$state/k3d"; fi
  rm -f -- "$state/kubeconfig" "$state/cluster" "$state"/image-scoifa-{status,site}-*
}

[[ $# -ge 2 ]] || usage
[[ -d $1 && ! -L $1 && -O $1 ]] || fail 'Use a private, owner-controlled workspace directory.'
[[ $(stat -c '%a' -- "$1") =~ ^[0-7]00$ ]] || fail 'Set workspace permissions to 0700 or use mktemp -d.'
state=$(cd -- "$1" && pwd -P)
action=$2
shift 2
require_local_docker

if [[ $action == start ]]; then
  [[ $# == 0 ]] || usage
  [[ ! -e $state/cluster && ! -L $state/cluster ]] || fail 'This workspace already has a development cluster. Use restart or down.'
  cluster="scoifa-dev-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  (set -o noclobber; printf '%s\n' "$cluster" >"$state/cluster")
  k3d_local cluster create "$cluster" --config "$repository/deploy/k3d.yaml"
  refresh_kubeconfig
  verify_kubeconfig
  kube wait node --all --for=condition=Ready --timeout=120s
  exit 0
fi

if [[ $action == down && $# == 0 && ! -e $state/cluster && ! -L $state/cluster ]]; then
  exit 0
fi
[[ ! -L $state/cluster && -f $state/cluster ]] || fail 'Start a development cluster in this workspace first.'
cluster=$(<"$state/cluster")
[[ $cluster =~ ^scoifa-dev-[a-f0-9]{16}$ ]] || fail 'Invalid development cluster marker.'

if [[ $action != down && $action != restart ]]; then
  verify_kubeconfig
fi
case "$action" in
  deploy)
    [[ $# == 2 || $# == 3 ]] || usage
    deploy "$@"
    ;;
  publish)
    [[ $# == 1 ]] || usage
    verify_site_image "$1"
    k3d_local image import --cluster "$cluster" "$1"
    kube -n scoifa-hosting set image deployment/project-site "http=$1"
    wait_for_workload scoifa-hosting project-site
    ;;
  rollback)
    [[ $# == 0 ]] || usage
    kube -n scoifa-hosting rollout undo deployment/project-site
    wait_for_workload scoifa-hosting project-site
    ;;
  restart)
    [[ $# == 0 ]] || usage
    k3d_local cluster stop "$cluster"
    k3d_local cluster start "$cluster" --wait --timeout 180s
    refresh_kubeconfig
    verify_kubeconfig
    kube wait node --all --for=condition=Ready --timeout=120s
    ;;
  status)
    [[ $# == 0 ]] || usage
    kube get nodes
    kube -n scoifa-system get deployments,services
    kube -n scoifa-hosting get deployments,services
    ;;
  logs)
    [[ $# == 1 ]] || usage
    select_workload "$1"
    kube -n "$namespace" logs "deployment/$1" --tail=100
    ;;
  forward)
    [[ $# == 1 || $# == 2 ]] || usage
    select_workload "$1"
    port=${2:-0}
    if [[ ! $port =~ ^[0-9]{1,5}$ ]] || (( 10#$port > 65535 )); then
      fail 'Use a port from 0 to 65535.'
    fi
    if (( 10#$port == 0 )); then port=; fi
    exec kubectl --kubeconfig "$state/kubeconfig" -n "$namespace" port-forward --address 127.0.0.1 "service/$1" "$port:8080"
    ;;
  down)
    [[ $# == 0 ]] || usage
    remove_cluster
    ;;
  *) usage ;;
esac

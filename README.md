# SCOIFA cluster

This repository owns Kubernetes workloads, Kustomize overlays, access policy, and integration tests. [Services](https://github.com/scoifa/services) owns the Go applications and Dockerfiles. [Infra](https://github.com/scoifa/infra) owns NixOS, K3s installation on hosts, and hardware commissioning.

The development cluster runs one K3s server in Docker. Two restricted workloads serve status and one approved synthetic student project. Each service is a ClusterIP. Access it through a loopback `kubectl port-forward`. The development cluster's API is also loopback-only.

## Run the rehearsal

On Linux AMD64 or ARM64, use Nix with flakes enabled and a running local Linux-container Docker engine that your account can already access. The flake pins the command-line tools. The rehearsal pins the K3s and test probe images and builds the applications for the engine's architecture.

```sh
git clone https://github.com/scoifa/cluster.git
cd cluster
nix develop

sources=$(mktemp -d)
git init "$sources/services"
revision=$(cat integration/services-revision)
git -C "$sources/services" fetch --depth=1 https://github.com/scoifa/services.git "$revision"
git -C "$sources/services" switch --detach FETCH_HEAD
bash scripts/rehearse.sh "$sources/services"
```

The rehearsal uses the publisher to submit, preview, approve, bundle and export the sample. It builds the status and site images, imports them into k3d, checks both services, publishes an updated page, rolls back, restarts the cluster, and checks the restored revision. It tests NetworkPolicy and read-only Kubernetes access before removing the cluster, generated credentials, and test image tags. The fetched source stays in `$sources` for reuse. After a hard interruption, use the workspace path printed at startup with `bash scripts/cluster.sh STATE down`.

CI builds the standalone [scoifactl](https://github.com/scoifa/scoifactl) revision pinned in [`integration/scoifactl-revision`](integration/scoifactl-revision). To run the same checks locally, repeat with `SCOIFACTL` set to the executable path. The rehearsal checks the exact two Services and a ready project endpoint using an expiring, namespace-scoped read-only credential. The credential stays in the private temporary workspace and is removed after the check.

The [cluster workflow](.github/workflows/check.yml) runs the rehearsal on Linux AMD64. The local rehearsal also ran with an AMD64 Docker engine under WSL2 and exercised both applications inside K3s. Services verified the two ARM64 application images under Docker emulation. Native ARM64 K3s and physical Pi commissioning are follow-up work. [Services PR #14](https://github.com/scoifa/services/pull/14)

## Work interactively

Use the `services` checkout from the rehearsal. Set `state` and `publisher_state` to private temporary directories outside both repositories. The publisher handles approval and output artifacts. The cluster commands start with an already approved artifact and use the development cluster's own credentials.

```sh
services="$sources/services"
state=$(mktemp -d)
publisher_state=$(mktemp -d)
(cd "$services" && go build -o "$publisher_state/lab-publish" ./cmd/lab-publish)
lab() { "$publisher_state/lab-publish" --state "$publisher_state/state" "$@"; }

lab submit v1 "$services/samples/campus-tree-guide"
lab preview v1 --port 0
```

Open the printed URL to review the sample. Stop the preview with Ctrl+C, then approve it. Use `lab reject v1` to close the submission after a failed review and submit a fresh revision with a new name.

```sh
lab approve v1
first=$(lab bundle v1 "$publisher_state/bundle-v1")
bash scripts/images.sh status "$services" dev-v1
bash scripts/images.sh site "$services" "$publisher_state/bundle-v1" "$first"
bash scripts/cluster.sh "$state" start
bash scripts/cluster.sh "$state" deploy scoifa-status:dev-v1 "scoifa-site:sha-$first"
bash scripts/cluster.sh "$state" status
bash scripts/cluster.sh "$state" logs project-site
bash scripts/cluster.sh "$state" forward project-site
```

Open the forwarded `http://127.0.0.1:PORT/` URL and check the Campus Tree Guide. `/healthz` and `/readyz` are available on the same URL. To inspect status, stop the forward with Ctrl+C and use `forward status` to check `/status`.

Prepare a synthetic edit, review it, and publish its approved digest.

```sh
cp -R "$services/samples/campus-tree-guide" "$publisher_state/edit"
sed -i 's/Campus Tree Guide/Tree Guide Field Notes/g' "$publisher_state/edit/index.html"
lab submit v2 "$publisher_state/edit"
lab preview v2 --port 0
```

After reviewing and stopping that preview, run:

```sh
lab approve v2
second=$(lab bundle v2 "$publisher_state/bundle-v2")
bash scripts/images.sh site "$services" "$publisher_state/bundle-v2" "$second"
bash scripts/cluster.sh "$state" publish "scoifa-site:sha-$second"
bash scripts/cluster.sh "$state" forward project-site
```

Check the edited title and stop the forward. Roll back, export the earlier source, and restart the cluster to confirm the earlier page remains active.

```sh
bash scripts/cluster.sh "$state" rollback
lab export v1 "$publisher_state/export-v1"
bash scripts/cluster.sh "$state" restart
bash scripts/cluster.sh "$state" forward project-site
```

Stop the forward and clean up the development cluster with `bash scripts/cluster.sh "$state" down`. This removes its kubeconfig and owned Docker cluster resources. The interactive image builds and exported source stay with you. If a start or removal is interrupted, keep `$state` and retry `down` before starting again.

## Deployment and access boundaries

- The local overlay denies ingress and egress for application pods. Kubelet health checks and operator port forwarding still work. The integration overlay adds a test-only allowed probe and verifies denied traffic from the other probe and the system workload namespace.
- Application pods run as non-root on read-only filesystems, drop all Linux capabilities, and use service accounts without mounted API credentials. The `scoifa-reader` role grants read access to Services and EndpointSlices in the two SCOIFA namespaces. The cluster operator owns image imports, deployment, and port forwarding.
- The publisher emits a digest for an approved bundle. The site image build verifies it, and the cluster workflow checks the content-derived tag and matching image label before import. The workspace records the image ID for each imported tag. Use a fresh tag or a fresh development cluster when rebuilding with a different image ID.
- The initial Docker cluster remains a local operator-controlled environment. Rehearse physical Pi boot, operator access, recovery, and hardware fit separately through [infra](https://github.com/scoifa/infra).

The status deployment and single-node rehearsal build on [infra PR #19](https://github.com/scoifa/infra/pull/19). See [CONTRIBUTING.md](CONTRIBUTING.md) and the [MIT license](LICENSE).

# Contribute

Start with an unassigned [open issue](https://github.com/scoifa/cluster/issues) and the [SCOIFA contribution guide](https://github.com/scoifa/.github/blob/main/CONTRIBUTING.md). Use a disposable local cluster and synthetic project files for changes.

```sh
nix develop
shellcheck -x scripts/*.sh
kubectl kustomize deploy/overlays/local >/dev/null
kubectl kustomize deploy/overlays/integration >/dev/null
bash scripts/rehearse.sh /path/to/services
```

Include the tested engine architecture and the rehearsal result in any pull request that changes deployment behavior. Share redacted application logs when helpful. Keep kubeconfigs, tokens, publisher state, and real network details in private workspaces.

# Cluster repository

- Use Bash, k3d, kubectl, and Kustomize for the disposable local workflow. Keep host NixOS and K3s modules in `infra`, and application source and Dockerfiles in `services`.
- Keep the Kubernetes API and all operator port forwards on loopback. Use synthetic content, restricted pod security, and a workspace outside the checkout for kubeconfigs and publisher state.
- Verify shell syntax and ShellCheck, render both overlays, and run the end-to-end rehearsal against the pinned services source. Report local emulation and native runtime evidence separately.
- Preserve contributor authorship. Stage named files, review changes, and scan for secrets before pushing.

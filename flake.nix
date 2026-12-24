{
  description = "SCOIFA development cluster tools";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { nixpkgs, ... }:
    let
      forLinux = nixpkgs.lib.genAttrs [
        "x86_64-linux"
        "aarch64-linux"
      ];
    in
    {
      devShells = forLinux (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.mkShellNoCC {
            packages = with pkgs; [
              bash
              coreutils
              curl
              docker-buildx
              docker-client
              gnugrep
              gnused
              go_1_26
              jq
              k3d
              kubectl
              shellcheck
            ];
            DOCKER_CLI_PLUGIN_DIRS = "${pkgs.docker-buildx}/libexec/docker/cli-plugins";
            GOTOOLCHAIN = "local";
          };
        }
      );
      checks = forLinux (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          inherit (nixpkgs) lib;
        in
        {
          shellcheck =
            pkgs.runCommand "cluster-shellcheck"
              {
                src = lib.fileset.toSource {
                  root = ./.;
                  fileset = ./scripts;
                };
                nativeBuildInputs = [ pkgs.shellcheck ];
              }
              ''
                cd "$src"
                shellcheck -x scripts/*.sh
                touch "$out"
              '';
          kustomize =
            pkgs.runCommand "cluster-kustomize"
              {
                src = lib.fileset.toSource {
                  root = ./.;
                  fileset = ./deploy;
                };
                nativeBuildInputs = [ pkgs.kubectl ];
              }
              ''
                cd "$src"
                kubectl kustomize deploy/overlays/local >/dev/null
                kubectl kustomize deploy/overlays/integration >/dev/null
                touch "$out"
              '';
        }
      );
      formatter = forLinux (system: nixpkgs.legacyPackages.${system}.nixfmt-tree);
    };
}

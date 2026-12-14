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
      formatter = forLinux (system: nixpkgs.legacyPackages.${system}.nixfmt-tree);
    };
}

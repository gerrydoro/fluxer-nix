# SPDX-License-Identifier: AGPL-3.0-or-later
{
  description = "Fluxer Nix flake - self-hosted Fluxer server";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-24.11";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      ...
    }:
    let
      # Create the NixOS module at top level (not per-system)
      # Using a fixed system (x86_64-linux) for the module since NixOS modules are system-agnostic
      # The module will be instantiated with the correct pkgs by nixosSystem
      makeFluxerModule =
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          lib = pkgs.lib;
          # Create a proper placeholder package with bin/ directory
          fluxerDist = pkgs.runCommandLocal "fluxer-dist-placeholder" { } ''
                        mkdir -p $out/bin
                        cat > $out/bin/fluxerd << 'EOF'
            #!/bin/sh
            echo "Fluxer dist placeholder - fluxerd not built"
            exit 1
            EOF
                        chmod +x $out/bin/fluxerd
                        cat > $out/bin/fluxer-server << 'EOF'
            #!/bin/sh
            echo "Fluxer dist placeholder - fluxer-server not built"
            exit 1
            EOF
                        chmod +x $out/bin/fluxer-server
          '';
          fluxerServer = pkgs.runCommandLocal "fluxer-server-placeholder" { } ''
                        mkdir -p $out/bin
                        cat > $out/bin/fluxer-server << 'EOF'
            #!/bin/sh
            echo "Fluxer server placeholder - fluxer-server not built"
            exit 1
            EOF
                        chmod +x $out/bin/fluxer-server
          '';
          fluxerd = pkgs.runCommandLocal "fluxerd-placeholder" { } ''
                        mkdir -p $out/bin
                        cat > $out/bin/fluxerd << 'EOF'
            #!/bin/sh
            echo "Fluxerd placeholder - fluxerd not built"
            exit 1
            EOF
                        chmod +x $out/bin/fluxerd
          '';
        in
        {
          config,
          pkgs,
          lib,
          ...
        }@args:
        import ./nixos-module.nix (
          args
          // {
            inherit
              pkgs
              lib
              fluxerDist
              fluxerServer
              fluxerd
              ;
          }
        );

      # Per-system outputs
      perSystem = flake-utils.lib.eachDefaultSystem (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};

          # Rust toolchain
          rustToolchain = pkgs.rustPlatform.rust;

          # Development shell with all build dependencies
          devShell = pkgs.mkShell {
            buildInputs = [
              pkgs.rustc
              pkgs.cargo
              pkgs.go
              pkgs.nodejs_20
              pkgs.pnpm
              pkgs.gleam
              pkgs.erlang
              pkgs.rebar3
              pkgs.clang
              pkgs.pkg-config
              pkgs.openssl
              pkgs.libheif
              pkgs.vips
              pkgs.cargo-nextest
              pkgs.cargo-audit
              pkgs.gnumake
              pkgs.bash
              pkgs.coreutils
              pkgs.zstd
            ];
            shellHook = ''
              export PATH=${pkgs.rustc}/bin:${pkgs.cargo}/bin:$PATH
              export PNPM_STORE_DIR=${pkgs.pnpm}/share/pnpm/store
            '';
          };
        in
        {
          packages = {
            inherit devShell;
            default = devShell;
          };

          devShells.default = devShell;

          checks = {
            # CI checks
            cargo-check =
              pkgs.runCommandLocal "cargo-check"
                {
                  buildInputs = [
                    pkgs.cargo
                    pkgs.rustc
                  ];
                }
                ''
                  cd ${self} && cargo check --workspace --locked
                '';
            cargo-test =
              pkgs.runCommandLocal "cargo-test"
                {
                  buildInputs = [
                    pkgs.cargo
                    pkgs.rustc
                  ];
                }
                ''
                  cd ${self} && cargo nextest run --workspace --locked
                '';
            go-test = pkgs.runCommandLocal "go-test" { buildInputs = [ pkgs.go ]; } ''
              cd ${self}/fluxer_native && go test ./...
            '';
            gleam-test = pkgs.runCommandLocal "gleam-test" { buildInputs = [ pkgs.gleam ]; } ''
              cd ${self}/fluxer_gateway && gleam test
            '';
            pnpm-lint =
              pkgs.runCommandLocal "pnpm-lint"
                {
                  buildInputs = [
                    pkgs.nodejs_20
                    pkgs.pnpm
                  ];
                }
                ''
                  cd ${self} && pnpm lint
                '';
          };
        }
      );

      # Top-level NixOS module (not per-system)
      nixosModules.fluxer = makeFluxerModule "x86_64-linux";

      # NixOS configurations for testing (top-level, not per-system)
      nixosConfigurations = {
        test = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          modules = [
            ./test-configuration.nix
            nixosModules.fluxer
          ];
        };
        test-minimal = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          modules = [
            ./test-minimal.nix
          ];
        };
      };
    in
    perSystem // { inherit nixosModules nixosConfigurations; };
}

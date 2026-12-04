# SPDX-License-Identifier: AGPL-3.0-or-later
{
  description = "Fluxer Nix flake - self-hosted Fluxer server";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-24.11";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    { self,
      nixpkgs,
      flake-utils,
      ...
    }:
    let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;

      # Create a proper package from the fluxer release tarball
      fluxerDist = pkgs.runCommandLocal "fluxer-dist" {
        nativeBuildInputs = [ pkgs.zstd pkgs.gnutar ];
        # Using the pre-built release tarball from GitHub
        # fluxer-release@2026.1202.31817
      } ''
        # Create output directory
        mkdir -p $out
        
        # Extract the fluxer release tarball from the flake source
        tar -xf ${self}/fluxer-2026.1202.31817-linux-amd64.tar.zst -C $out
        
        # Ensure all binaries are executable
        find $out -type f -name "fluxer*" -exec chmod +x {} \;
        find $out -type f -name "valkey*" -exec chmod +x {} \;
        find $out -type f -name "weed" -exec chmod +x {} \;
        find $out -type f -name "livekit-server" -exec chmod +x {} \;
        find $out -type f -name "meilisearch" -exec chmod +x {} \;
        find $out -type f -name "node" -exec chmod +x {} \;
        find $out -type f -name "valkey*" -exec chmod +x {} \;
        find $out -type f -name "weed" -exec chmod +x {} \;
        
        # Create bin directory with symlinks for easy access
        mkdir -p $out/bin
        ln -s $out/fluxerd $out/bin/fluxerd
        ln -s $out/fluxer-server $out/bin/fluxer-server
        ln -s $out/fluxer-media-proxy $out/bin/fluxer-media-proxy
      '';

      fluxerServer = fluxerDist;
      fluxerd = fluxerDist;

      # Create the NixOS module at top level (not per-system)
      # Using a fixed system (x86_64-linux) for the module since NixOS modules are system-agnostic
      # The module will be instantiated with the correct pkgs by nixosSystem
      makeFluxerModule =
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          lib = pkgs.lib;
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

      # Top-level NixOS module (not per-system)
      nixosModules.fluxer = makeFluxerModule "x86_64-linux";
    in
    perSystem // { inherit nixosModules nixosConfigurations; };
}

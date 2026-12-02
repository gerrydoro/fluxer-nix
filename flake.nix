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
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = nixpkgs.legacyPackages.${system};

        # Rust toolchain - use rustc and cargo from nixpkgs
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

        nixosModules = {
          fluxer = import ./nixos-module.nix {
            inherit pkgs;
            # These will be provided by the user or built externally
            fluxerDist = pkgs.writeText "fluxer-dist-placeholder" "Build fluxer-dist externally and reference it here";
            fluxerServer = pkgs.writeText "fluxer-server-placeholder" "Build fluxer-server externally and reference it here";
            fluxerd = pkgs.writeText "fluxerd-placeholder" "Build fluxerd externally and reference it here";
          };
        };
      }
    );
}

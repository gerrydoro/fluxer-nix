# SPDX-License-Identifier: AGPL-3.0-or-later
{
  description = "Fluxer Nix flake - self-hosted Fluxer server";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-24.11";
    flake-utils.url = "github:numtide/flake-utils";
    # Optional: for pre-built binaries
    # fluxer-binaries.url = "github:fluxerapp/fluxer-binaries";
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
        # Rust toolchain from the project's rust-toolchain.toml
        rustToolchain = pkgs.rust-bin.stable.latest.default;

        # Build fluxer-server and fluxerd from source
        fluxer-server = pkgs.rustPlatform.buildRustPackage {
          pname = "fluxer-server";
          version = "0.1.0";
          src = self;
          cargoSha256 = ""; # Will be filled by cargo2nix or similar
          nativeBuildInputs = [
            pkgs.pkg-config
            pkgs.openssl
            pkgs.clang
          ];
          buildInputs = [
            pkgs.openssl
            pkgs.libheif
            pkgs.libvips
            pkgs.libwebp
            pkgs.libjpeg_turbo
            pkgs.libpng
            pkgs.zlib
          ];
          CARGO_BUILD_JOBS = if builtins.currentSystem == "x86_64-linux" then "4" else "2";
          # The fluxer-server is in the fluxer_server subdirectory
          # This needs the workspace dependencies
        };

        fluxerd = pkgs.goModule.buildGoModule {
          pname = "fluxerd";
          version = "0.1.0";
          src = self;
          vendorHash = ""; # Will be filled by gomod2nix or similar
          modRoot = "fluxer_native";
          mainPackages = [ "./cmd/fluxerd" ];
          buildFlags = [
            "-trimpath"
            "-ldflags=-s -w"
          ];
        };

        # Full distribution tarball (includes all components: gateway, api, app, etc.)
        fluxer-dist =
          pkgs.runCommandLocal "fluxer-dist"
            {
              buildInputs = [
                pkgs.bash
                pkgs.coreutils
                pkgs.gnumake
                pkgs.zstd
                pkgs.nodejs_20
                pkgs.pnpm
                pkgs.gleam
                pkgs.erlang
                pkgs.rebar3
                rustToolchain
                pkgs.go
                fluxer-server
                fluxerd
              ];
            }
            ''
              export FLUXER_TOOLCHAIN=${rustToolchain}
              export PNPM_STORE_DIR=$TMPDIR/pnpm-store
              make dist DIST_DIR=$out
            '';

        # Pre-built binary option (if available)
        fluxer-prebuilt = pkgs.fetchurl {
          url = "https://pkgs.fluxer.com/server/stable/fluxer-${system}.tar.zst";
          sha256 = ""; # To be filled
        };

      in
      {
        packages = {
          inherit fluxer-server fluxerd fluxer-dist;
          # Default package is the full distribution
          default = fluxer-dist;
        };

        devShells.default = pkgs.mkShell {
          buildInputs = [
            rustToolchain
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
            pkgs.libvips
            pkgs.cargo-nextest
            pkgs.cargo-audit
          ];
          shellHook = ''
            export FLUXER_TOOLCHAIN=${rustToolchain}
            export PNPM_STORE_DIR=${pkgs.pnpm}/share/pnpm/store
          '';
        };

        checks = {
          # CI checks
          cargo-check = pkgs.cargo-nextest.run "cargo check --workspace --locked";
          cargo-test = pkgs.cargo-nextest.run "cargo nextest run --workspace --locked";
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
            fluxerDist = fluxer-dist;
            fluxerServer = fluxer-server;
            fluxerd = fluxerd;
          };
        };
      }
    );
}

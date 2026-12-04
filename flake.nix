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
      pkgs = nixpkgs.legacyPackages.x86_64-linux;

      # Create a proper package from the fluxer release tarball with patched meilisearch and gateway
      fluxerDist =
        pkgs.runCommandLocal "fluxer-dist"
          {
            nativeBuildInputs = [
              pkgs.zstd
              pkgs.gnutar
              pkgs.coreutils
              pkgs.patchelf
            ];
            buildInputs = [
              pkgs.ncurses
              pkgs.zlib
              pkgs.gcc
            ];
            # Using the pre-built release tarball from GitHub
            # fluxer-release@2026.1202.31817
          }
          (
            let
              # Build script that patches the gateway script and Erlang VM binaries
              # Using writeText to avoid string escaping issues
              # Get the dynamic linker path from glibc
              dynamicLinker = "${pkgs.glibc}/lib/ld-linux-x86-64.so.2";
              # Get the ncurses library path for RPATH
              ncursesLibPath = "${pkgs.ncurses}/lib";
              # Get the zlib library path for RPATH
              zlibLibPath = "${pkgs.zlib}/lib";
              # Get the gcc library path for RPATH (libstdc++.so.6)
              gccLibPath = "${pkgs.gcc}/lib";
              buildScript = pkgs.writeText "patch-gateway.sh" ''
                #!/bin/sh
                set -eu
                out="$1"
                mkdir -p "$out"
                tar -xf ${self}/fluxer-2026.1202.31817-linux-amd64.tar.zst -C "$out"
                rm -f "$out/bin/meilisearch"
                ln -s ${pkgs.meilisearch}/bin/meilisearch "$out/bin/meilisearch"

                # Patch the gateway script to use full path to dirname from coreutils
                # Match: $(dirname ''${BASH_SOURCE[0]})/.."
                # Replace with: $(coreutils_dirname ''${BASH_SOURCE[0]})/.."
                coreutils_dirname="${pkgs.coreutils}/bin/dirname"
                # In sed basic regex: escape [ ] . (but $ only special at end)
                # Match the full $(dirname ...) including $() to preserve command substitution
                # Replacement must include $(...) to preserve command substitution syntax
                # Need two closing parens: one for $(...), one for cd argument
                sed -i 's@$(dirname "''${BASH_SOURCE\[0\]}")/..@$('"$coreutils_dirname"' "''${BASH_SOURCE[0]}")/..@g' "$out/gateway/bin/fluxer_gateway"

                # Patch Erlang VM binaries to use NixOS dynamic linker and add ncurses/zlib/gcc to RPATH
                # Find all executables in the erts directory and patch them
                dynamic_linker="${dynamicLinker}"
                ncurses_lib_path="${ncursesLibPath}"
                zlib_lib_path="${zlibLibPath}"
                gcc_lib_path="${gccLibPath}"
                for binary in "$out"/gateway/erts-*/bin/*; do
                  if [ -f "$binary" ] && [ -x "$binary" ]; then
                    echo "Patching $binary..."
                    patchelf --set-interpreter "$dynamic_linker" "$binary"
                    # Add ncurses, zlib, and gcc library paths to RPATH
                    current_rpath=$(patchelf --print-rpath "$binary" 2>/dev/null || echo "")
                    if [ -z "$current_rpath" ]; then
                      patchelf --set-rpath "$ncurses_lib_path:$zlib_lib_path:$gcc_lib_path" "$binary"
                    else
                      patchelf --set-rpath "$current_rpath:$ncurses_lib_path:$zlib_lib_path:$gcc_lib_path" "$binary"
                    fi
                  fi
                done

                find "$out" -type f -executable -exec chmod +x {} \;
              '';
            in
            "sh " + buildScript + " \"$out\"\n"
          );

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

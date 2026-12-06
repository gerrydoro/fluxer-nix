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

      # The upstream release asset, fetched rather than vendored so the repository
      # carries no 648 MB binary. The hash is the one published in that release's
      # checksums.txt (fluxer-release@2026.1202.31817).
      fluxerTarball = pkgs.fetchurl {
        url = "https://github.com/fluxerapp/fluxer/releases/download/fluxer-release@2026.1202.31817/fluxer-2026.1202.31817-linux-amd64.tar.zst";
        hash = "sha256-VYSwCuJctTfBdEnTPrNFrKUz6pvVcSRacJ8cAUZIkMw";
      };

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
              pkgs.bzip2
              pkgs.xz
            ];
            # The pre-built release tarball comes from GitHub, see fluxerTarball
            # above (fluxer-release@2026.1202.31817).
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
              # Get the gcc runtime library path for RPATH.
              # Holds libstdc++.so.6, libgcc_s.so.1 and libatomic.so.1, which the
              # Erlang VM (beam.smp) and node need. `pkgs.gcc` is only the wrapper,
              # the actual runtime lives in the `lib` output of the unwrapped cc.
              gccLibPath = "${pkgs.stdenv.cc.cc.lib}/lib";
              # bzip2 and xz are only needed by the libraries bundled in the release's
              # lib/ (they are split-output packages, so read .out rather than the wrapper).
              bzip2LibPath = "${pkgs.bzip2.out}/lib";
              xzLibPath = "${pkgs.xz.out}/lib";
              buildScript = pkgs.writeText "patch-gateway.sh" ''
                #!/bin/sh
                set -eu
                out="$1"
                mkdir -p "$out"
                tar -xf ${fluxerTarball} -C "$out"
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

                # The release is aimed at a generic Linux userspace: it ships dynamically
                # linked executables carrying /lib64/ld-linux-x86-64.so.2, a bundle of
                # libraries in lib/, and no ld.so cache exists on NixOS. Two things have to
                # happen for any of it to start here.
                #
                # 1. The libraries the bundled lib/ set needs from outside itself live in
                #    the Nix store. Every library in lib/ already carries a DT_RUNPATH of
                #    "$ORIGIN", so putting the missing ones in lib/ as symlinks is enough
                #    for them to be found without touching 80-odd files.
                for lib in \
                  "${zlibLibPath}/libz.so.1" \
                  "${ncursesLibPath}/libtinfo.so.6" \
                  "${gccLibPath}/libstdc++.so.6" \
                  "${gccLibPath}/libgcc_s.so.1" \
                  "${gccLibPath}/libatomic.so.1" \
                  "${bzip2LibPath}/libbz2.so.1.0" \
                  "${xzLibPath}/liblzma.so.5" \
                ; do
                  ln -sf "$lib" "$out/lib/$(basename "$lib")"
                done

                # 2. The executables must use the NixOS dynamic linker and find the
                #    library directories that $out/lib links out to.
                dynamic_linker="${dynamicLinker}"
                lib_paths="$out/lib:${zlibLibPath}:${ncursesLibPath}:${gccLibPath}:${bzip2LibPath}:${xzLibPath}"

                # DT_RPATH (unlike DT_RUNPATH) is inherited by the objects a binary pulls
                # in, which the bundled $out/lib libraries need to locate the C++ runtime.
                patch_elf() {
                  binary="$1"
                  if patchelf --print-interpreter "$binary" >/dev/null 2>&1; then
                    echo "Patching $binary..."
                    patchelf --set-interpreter "$dynamic_linker" "$binary"
                    patchelf --force-rpath --set-rpath "$lib_paths" "$binary"
                  else
                    echo "Skipping (no PT_INTERP): $binary"
                  fi
                }

                for binary in "$out"/bin/* "$out"/gateway/erts-*/bin/*; do
                  # Skip directories and symlinks: bin/meilisearch is a symlink into the
                  # nixpkgs Meilisearch, which is already patched.
                  if [ ! -f "$binary" ] || [ -L "$binary" ]; then
                    continue
                  fi
                  patch_elf "$binary"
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

# Minimal test configuration for Fluxer module
{
  config,
  pkgs,
  lib,
  ...
}:

let
  fluxerDist = pkgs.writeText "fluxer-dist-placeholder" "Build fluxer-dist externally and reference it here";
  fluxerServer = pkgs.writeText "fluxer-server-placeholder" "Build fluxer-server externally and reference it here";
  fluxerd = pkgs.writeText "fluxerd-placeholder" "Build fluxerd externally and reference it here";

  fluxerModule = import ./nixos-module.nix {
    inherit
      config
      pkgs
      fluxerDist
      fluxerServer
      fluxerd
      lib
      ;
  };
in
{
  imports = [ fluxerModule ];

  # Minimal system config
  boot.loader.grub.devices = [ "/dev/null" ];
  fileSystems."/" = {
    device = "/dev/null";
    fsType = "tmpfs";
  };

  # Enable Fluxer
  services.fluxer = {
    enable = true;
    mode = "server-only";
    domain = "test.fluxer.local";
    database.bundled = true;
    kv.bundled = true;
    nats.bundled = true;
    storage.bundled = true;
    search.bundled = true;
    livekit.bundled = true;
  };
}

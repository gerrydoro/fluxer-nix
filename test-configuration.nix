# Test NixOS configuration for Fluxer module
{
  config,
  pkgs,
  lib,
  ...
}:

{
  # Minimal system configuration for testing
  boot.loader.grub.devices = [ "/dev/null" ];
  fileSystems."/" = {
    device = "/dev/null";
    fsType = "tmpfs";
  };

  # Enable Fluxer for testing
  services.fluxer = {
    enable = true;

    # Required: domain
    domain = "test.fluxer.local";

    # Use bundled services for testing
    database.bundled = true;
    kv.bundled = true;
    nats.bundled = true;
    storage.bundled = true;
    search.bundled = true;
    livekit.bundled = true;

    # Use placeholder package (we'll build the real one later)
    # The module will use the placeholder text files
  };

  # Needed for the test
  users.users.testuser = {
    isNormalUser = true;
    uid = 1000;
  };
}

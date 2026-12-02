---
# SPDX-License-Identifier: AGPL-3.0-or-later
title: Nix Flake and NixOS Module
description: Use the Fluxer Nix flake for development shells and CI checks, and the NixOS module to run Fluxer on NixOS.
---

Fluxer provides a [Nix flake](https://nixos.wiki/wiki/Flakes) for development and a NixOS module for running Fluxer on NixOS.

## Nix Flake

The flake provides:

- A development shell with all build dependencies (Rust, Go, Node.js, Gleam, Erlang, etc.)
- CI checks that run in CI (cargo check/test, go test, gleam test, pnpm lint)
- A NixOS module for running Fluxer on NixOS

### Use the Development Shell

```sh
# Enter the dev shell
nix develop github:fluxerapp/fluxer

# Or if you have the repository cloned
nix develop
```

The shell includes:
- Rust (rustc, cargo)
- Go
- Node.js 20 with pnpm
- Gleam and Erlang/OTP
- Build tools (clang, pkg-config, cmake, make)
- System libraries (OpenSSL, libheif, libvips, etc.)
- CI tools (cargo-nextest, cargo-audit)

### Run CI Checks Locally

```sh
# Run all checks
nix flake check github:fluxerapp/fluxer

# Run individual checks
nix build github:fluxerapp/fluxer#checks.x86_64-linux.cargo-check
nix build github:fluxerapp/fluxer#checks.x86_64-linux.cargo-test
nix build github:fluxerapp/fluxer#checks.x86_64-linux.go-test
nix build github:fluxerapp/fluxer#checks.x86_64-linux.gleam-test
nix build github:fluxerapp/fluxer#checks.x86_64-linux.pnpm-lint
```

## NixOS Module

The NixOS module lets you run Fluxer on NixOS with declarative configuration.

### Enable the Module

Add the flake to your NixOS configuration:

```nix
# /etc/nixos/flake.nix
{
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-24.11";
    fluxer.url = "github:fluxerapp/fluxer";
  };

  outputs = { self, nixpkgs, fluxer, ... }: {
    nixosConfigurations.your-host = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        fluxer.nixosModules.fluxer
        ./configuration.nix
      ];
    };
  };
}
```

### Basic Configuration

```nix
# /etc/nixos/configuration.nix
{ config, pkgs, ... }:

{
  services.fluxer = {
    enable = true;
    
    # Choose mode: "full" (fluxerd with all services) or "server-only" (Rust services only)
    mode = "full";
    
    # Required: your public domain
    domain = "chat.example.com";
    
    # Use bundled services (simpler setup) or configure external ones
    database.bundled = true;
    kv.bundled = true;
    nats.bundled = true;
    storage.bundled = true;
    search.bundled = true;
    livekit.bundled = true;
  };
}
```

### Full Configuration Reference

```nix
services.fluxer = {
  enable = true;
  mode = "full";  # or "server-only"
  
  # User/group
  user = "fluxer";
  group = "fluxer";
  
  # Directories
  dataDir = "/var/lib/fluxer";
  configDir = "/etc/fluxer";
  configFile = "/etc/fluxer/fluxer.env";
  
  # Domain and public URLs
  domain = "chat.example.com";        # Required for full mode
  publicScheme = "https";             # "http" or "https"
  publicPort = 443;                   # Public port
  httpPort = 80;                      # HTTP port for edge proxy
  httpsPort = 443;                    # HTTPS port for edge proxy
  
  # Database (PostgreSQL)
  database = {
    backend = "postgres";             # "postgres" or "cassandra"
    host = "localhost";
    port = 5432;
    name = "fluxer";
    user = "fluxer";
    password = null;                  # Required if database.bundled = false
    ssl = false;
    maxConnections = 20;
    bundled = true;                   # Use bundled PostgreSQL
    version = "17";                   # PostgreSQL version for bundled instance
  };
  
  # Key-value store (Valkey/Redis)
  kv = {
    mode = "postgres";                # "standalone", "cluster", or "postgres"
    url = null;                       # External Redis URL if not bundled
    password = null;                  # Valkey password if not bundled
    bundled = true;                   # Use bundled Valkey
    maxMemory = "192mb";
  };
  
  # NATS
  nats = {
    url = null;                       # External NATS URL if not bundled
    authToken = null;                 # NATS auth token
    bundled = true;                   # Use bundled NATS
    maxMemoryStore = "64MB";
    maxFileStore = "10GB";
  };
  
  # Object storage (S3/SeaweedFS)
  storage = {
    backend = "s3";                   # "s3" or "filesystem"
    endpoint = null;                  # External S3 endpoint if not bundled
    publicEndpoint = null;            # Public S3 endpoint
    region = "us-east-1";
    accessKey = null;                 # Required if not bundled
    secretKey = null;                 # Required if not bundled
    forcePathStyle = true;
    buckets = {
      cdn = "fluxer";
      uploads = "fluxer-uploads";
      reports = "fluxer-reports";
      harvests = "fluxer-harvests";
      static = "fluxer-static";
    };
    bundled = true;                   # Use bundled SeaweedFS
  };
  
  # Search (Meilisearch)
  search = {
    engine = "meilisearch";           # "meilisearch" or "none"
    url = null;                       # External Meilisearch URL if not bundled
    apiKey = null;                    # Meilisearch API key
    bundled = true;                   # Use bundled Meilisearch
  };
  
  # LiveKit (Voice/Video)
  livekit = {
    enabled = true;
    url = null;                       # External LiveKit URL if not bundled
    internalUrl = null;               # Internal LiveKit URL
    apiKey = null;                    # Required if not bundled
    apiSecret = null;                 # Required if not bundled
    bundled = true;                   # Use bundled LiveKit
    tcpPort = 7881;
    udpPort = 7882;
  };
  
  # Email
  email = {
    enabled = false;
    fromEmail = null;
    fromName = null;
    smtp = {
      host = null;
      port = 587;
      username = null;
      password = null;
      tlsMode = "starttls";           # "none", "starttls", or "tls"
    };
  };
  
  # Push notifications
  push = {
    apns = {
      enabled = false;
      teamId = null;
      keyId = null;
      privateKey = null;              # Base64 encoded
    };
    fcm = {
      enabled = false;
      projectId = null;
      clientEmail = null;
      privateKey = null;
    };
  };
  
  # Secrets (auto-generated if not provided)
  secrets = {
    sudoMode = null;
    connectionInitiation = null;
    profilePseudonym = null;
    vapidPublicKey = null;
    vapidPrivateKey = null;
    vapidEmail = null;
    passkeyRpId = null;
    passkeyRpName = null;
    mediaProxySecret = null;
    mediaProxyUploadRelaySecret = null;
    mediaProxyAttachmentUrlSecrets = null;
    adminSecretKeyBase = null;
    adminOauthClientSecret = null;
    gatewayRpcAuthToken = null;
    natsAuthToken = null;
    setupToken = null;
  };
  
  # Rust process mode
  rustProcess = "per-service";        # "single" or "per-service"
  
  # Edge proxy settings
  edge = {
    mode = "bundled";                 # "bundled", "proxy", or "tunnel"
    bind = null;
    listenAddress = null;
    trustedProxies = null;
    tls = null;
  };
  
  # Additional environment variables
  extraEnvironment = { };
  
  # Multiple instances support
  instances = {
    # instance-name = {
    #   enable = true;
    #   domain = "chat2.example.com";
    #   dataDir = "/var/lib/fluxer2";
    #   configFile = "/etc/fluxer2/fluxer.env";
    #   httpPort = 8081;
    #   httpsPort = 8444;
    #   extraEnvironment = { };
    # };
  };
};
```

### Multiple Instances

Run multiple Fluxer instances on the same machine:

```nix
services.fluxer = {
  enable = true;
  mode = "full";
  domain = "chat.example.com";
  
  # ... main instance config ...
  
  instances = {
    instance2 = {
      enable = true;
      domain = "chat2.example.com";
      dataDir = "/var/lib/fluxer2";
      configFile = "/etc/fluxer2/fluxer.env";
      httpPort = 8081;
      httpsPort = 8444;
      extraEnvironment = { };
    };
    
    instance3 = {
      enable = true;
      domain = "chat3.example.com";
      dataDir = "/var/lib/fluxer3";
      configFile = "/etc/fluxer3/fluxer.env";
      httpPort = 8082;
      httpsPort = 8445;
    };
  };
};
```

Each instance gets its own systemd service (`fluxer-instance2`, `fluxer-instance3`), data directory, and configuration.

### Health Check

```sh
# Check if Fluxer is healthy
fluxer-healthcheck

# Or via systemd
systemctl status fluxer
systemctl status fluxer-instance2  # for additional instances
```

### Backup

When using bundled PostgreSQL, a daily backup timer is enabled:

```sh
# Manual backup
fluxerd backup --dir /var/lib/fluxer/backups

# List backups
ls /var/lib/fluxer/backups/
```

### Building the Distribution

The NixOS module requires a Fluxer distribution. You can build it from source:

```sh
# From the repository root
nix develop
make dist DIST_DIR=/path/to/output
```

Or use the flake to build it:

```sh
nix build github:fluxerapp/fluxer#fluxer-dist
```

The distribution contains all components: `fluxerd`, `fluxer-server`, `fluxer-media-proxy`, gateway, API, app, and bundled services (PostgreSQL, Valkey, NATS, Meilisearch, LiveKit, SeaweedFS).

### Migrating from Docker Compose

If you're currently running Fluxer with Docker Compose:

1. Build the distribution: `make dist DIST_DIR=/opt/fluxer`
2. Configure the NixOS module with the same settings from your `.env` file
3. Enable the module and run `nixos-rebuild switch`
4. The systemd service will start Fluxer with the same configuration

The module creates the same directory structure and uses the same configuration format as the Docker Compose setup.
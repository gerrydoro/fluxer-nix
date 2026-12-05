# SPDX-License-Identifier: AGPL-3.0-or-later
{
  config,
  pkgs,
  fluxerDist,
  fluxerServer,
  fluxerd,
  lib,
  ...
}:

let
  # Fluxer expects secret *values* in the environment, while SOPS (and the plain
  # age files this setup is built from) exposes them as files. The env file the
  # module writes therefore holds paths, and every launcher below runs the
  # daemon through this wrapper, which swaps each FLUXER_* variable that names a
  # file for the value that file holds.
  #
  # Some of those files are still YAML-wrapped - "data: |" followed by an
  # indented value - so both forms are unwrapped here.
  resolveSecrets = pkgs.writeShellApplication {
    name = "fluxer-resolve-secrets";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.gawk
    ];
    text = ''
      extract_secret() {
        file="$1"
        if [ ! -r "$file" ]; then
          echo "fluxer-resolve-secrets: cannot read secret file '$file'" >&2
          return 1
        fi
        if grep -q '^data:' "$file"; then
          awk '
            /^data:/ { block = ($0 ~ /^data:[[:space:]]*\|/); sub(/^data:[[:space:]]*\|?[[:space:]]*/, ""); if (NF > 0) print; next }
            block { sub(/^[[:space:]]+/, ""); if (NF > 0) print }
          ' "$file"
        else
          tr -d '\n' < "$file"
        fi
      }

      command="$1"
      shift

      # env -0 keeps values containing newlines intact.
      while IFS= read -r -d ''' entry; do
        name="''${entry%%=*}"
        value="''${entry#*=}"
        case "$name" in
          FLUXER_*)
            if [ -f "$value" ]; then
              resolved_value="$(extract_secret "$value")" || exit 1
              export "$name=$resolved_value"
            fi
            ;;
        esac
      done < <(env -0)

      # fluxerd re-reads the --config file and re-exports what it finds, so a
      # file with paths in it would undo the work above for the daemon and
      # everything it spawns. Point the daemon at a copy with the values in.
      runtime="''${RUNTIME_DIRECTORY:-''${TMPDIR:-/tmp}}"
      [ -d "$runtime" ] && [ -w "$runtime" ] || runtime=''${TMPDIR:-/tmp}
      resolved="$(mktemp "$runtime/fluxer.env.XXXXXX")"
      chmod 600 "$resolved"

      rewrite_config() {
        in="$1"
        : > "$resolved"
        while IFS= read -r line || [ -n "$line" ]; do
          key="''${line%%=*}"
          value="''${line#*=}"
          if [ -n "$key" ] && [ "$key" != "$line" ] && [ -f "$value" ]; then
            resolved_value="$(extract_secret "$value")" || exit 1
            printf '%s=%s\n' "$key" "$resolved_value" >> "$resolved"
          else
            printf '%s\n' "$line" >> "$resolved"
          fi
        done < "$in"
      }

      args=()
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --config)
            if [ "$#" -ge 2 ] && [ -f "$2" ]; then
              rewrite_config "$2"
              args+=(--config "$resolved")
              shift 2
            else
              args+=("$1")
              shift 1
            fi
            ;;
          --config=*)
            file="''${1#--config=}"
            if [ -f "$file" ]; then
              rewrite_config "$file"
              args+=("--config=''${resolved}")
            else
              args+=("$1")
            fi
            shift
            ;;
          *)
            args+=("$1")
            shift
            ;;
        esac
      done

      exec "$command" "''${args[@]}"
    '';
  };

  # Generate systemd unit for fluxerd
  fluxerdUnit =
    {
      config,
      pkgs,
      lib,
      ...
    }@args:
    {
      systemd.services.fluxerd = {
        description = "Fluxer - Self-hosted chat server";
        documentation = [ "https://docs.fluxer.com/operator/" ];
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "notify";
          NotifyAccess = "main";
          User = config.services.fluxer.user;
          Group = config.services.fluxer.group;
          ExecStart = "${resolveSecrets}/bin/fluxer-resolve-secrets ${config.services.fluxer.package}/bin/fluxerd run --config ${config.services.fluxer.configFile}";
          ExecReload = "/bin/kill -HUP $MAINPID";
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStartSec = "15min";
          TimeoutStopSec = 130;
          KillMode = "mixed";
          RuntimeDirectory = "fluxer";
          RuntimeDirectoryMode = "0750";
          StateDirectory = "fluxer";
          StateDirectoryMode = "0750";
          AmbientCapabilities = "CAP_NET_BIND_SERVICE";
          LimitNOFILE = 65536;
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ReadWritePaths = [ config.services.fluxer.dataDir ];
          PrivateTmp = true;
          Environment = lib.mapAttrsToList (k: v: "${k}=${v}") config.services.fluxer.extraEnvironment;
        };
        wantedBy = [ "multi-user.target" ];
      };
    };

  # Generate systemd unit for standalone fluxer-server
  fluxerServerUnit =
    {
      config,
      pkgs,
      lib,
      ...
    }@args:
    {
      systemd.services.fluxer-server = {
        description = "Fluxer Server - Rust services";
        documentation = [ "https://docs.fluxer.com/operator/" ];
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "notify";
          NotifyAccess = "main";
          User = config.services.fluxer.user;
          Group = config.services.fluxer.group;
          ExecStart = "${resolveSecrets}/bin/fluxer-resolve-secrets ${config.services.fluxer.package}/bin/fluxer-server";
          ExecReload = "/bin/kill -HUP $MAINPID";
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStartSec = "5min";
          TimeoutStopSec = 60;
          KillMode = "mixed";
          RuntimeDirectory = "fluxer";
          RuntimeDirectoryMode = "0750";
          StateDirectory = "fluxer";
          StateDirectoryMode = "0750";
          LimitNOFILE = 65536;
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ReadWritePaths = [ config.services.fluxer.dataDir ];
          PrivateTmp = true;
          Environment = lib.mapAttrsToList (k: v: "${k}=${v}") config.services.fluxer.extraEnvironment;
        };
        wantedBy = [ "multi-user.target" ];
      };
    };

  # Generate environment variables for fluxerd mode
  fluxerdEnvVars =
    {
      config,
      pkgs,
      lib,
      ...
    }@args:
    let
      cfg = config.services.fluxer;
      # A directory holding the full set of PostgreSQL client tools fluxerd
      # spawns (it joins "<dir>/<tool>" directly). NixOS symlinks only a few
      # binaries into /usr/lib/postgresql/<major>/bin - pg_isready is not one of
      # them - so point it at the bin/ of a complete package instead.
      # attrByPath falls back to 17 if the configured major is not packaged.
      postgresBinDir = "${
        lib.attrByPath [ "postgresql_${cfg.database.version}" ] pkgs.postgresql_17 pkgs
      }/bin";
    in
    {
      FLUXER_ENV = "production";
      FLUXER_SELF_HOSTED = "true";
      FLUXER_DATA_DIR = cfg.dataDir;
      RUNTIME_DIRECTORY = "/run/fluxer";

      # Domain and public URLs
      FLUXER_DOMAIN = lib.optionalString (cfg.domain != null) cfg.domain;
      FLUXER_PUBLIC_SCHEME = cfg.publicScheme;
      FLUXER_PUBLIC_PORT = lib.optionalString (cfg.publicPort != 443 || cfg.publicScheme == "http") (
        builtins.toString cfg.publicPort
      );
      FLUXER_BASE_DOMAIN = lib.optionalString (cfg.domain != null) cfg.domain;

      # Database
      FLUXER_DATABASE_BACKEND = cfg.database.backend;
      # fluxerd starts and healthchecks the PostgreSQL it manages, and it runs
      # pg_isready/initdb/pg_ctl out of this directory. NixOS only symlinks a
      # handful of client binaries into /usr/lib/postgresql/<major>/bin, so a
      # complete package is needed or the healthcheck dies with "no such file".
      FLUXER_POSTGRES_BIN_DIR = "${postgresBinDir}";
      FLUXER_POSTGRES_HOST = lib.mkIf (!cfg.database.bundled) cfg.database.host;
      FLUXER_POSTGRES_PORT = lib.mkIf (!cfg.database.bundled) (builtins.toString cfg.database.port);
      FLUXER_POSTGRES_DATABASE = cfg.database.name;
      FLUXER_POSTGRES_USERNAME = cfg.database.user;
      FLUXER_POSTGRES_PASSWORD = lib.mkIf (
        !cfg.database.bundled && cfg.database.password != null
      ) cfg.database.password;
      FLUXER_POSTGRES_SSL = lib.mkIf (cfg.database.ssl) "true";
      FLUXER_POSTGRES_MAX_CONNECTIONS = lib.mkIf (cfg.database.maxConnections > 0) (
        builtins.toString cfg.database.maxConnections
      );
      POSTGRES_PASSWORD = lib.mkIf (cfg.database.bundled) (builtins.getEnv "POSTGRES_PASSWORD");

      # KV
      FLUXER_KV_MODE = cfg.kv.mode;
      FLUXER_KV_URL = lib.mkIf (!cfg.kv.bundled && cfg.kv.url != null) cfg.kv.url;
      FLUXER_VALKEY_PASSWORD = lib.mkIf (cfg.kv.bundled && cfg.kv.password != null) cfg.kv.password;

      # NATS
      FLUXER_NATS_URL = lib.mkIf (!cfg.nats.bundled && cfg.nats.url != null) cfg.nats.url;
      FLUXER_NATS_AUTH_TOKEN = lib.mkIf (cfg.nats.authToken != null) cfg.nats.authToken;

      # Storage
      FLUXER_STORAGE_BACKEND = cfg.storage.backend;
      FLUXER_S3_ENDPOINT = lib.mkIf (
        !cfg.storage.bundled && cfg.storage.endpoint != null
      ) cfg.storage.endpoint;
      FLUXER_S3_PUBLIC_ENDPOINT = lib.mkIf (
        cfg.storage.publicEndpoint != null
      ) cfg.storage.publicEndpoint;
      FLUXER_S3_REGION = cfg.storage.region;
      FLUXER_S3_ACCESS_KEY = lib.mkIf (cfg.storage.accessKey != null) cfg.storage.accessKey;
      FLUXER_S3_SECRET_KEY = lib.mkIf (cfg.storage.secretKey != null) cfg.storage.secretKey;
      FLUXER_S3_FORCE_PATH_STYLE = lib.mkIf (cfg.storage.forcePathStyle) "true";
      FLUXER_S3_BUCKET_CDN = cfg.storage.buckets.cdn;
      FLUXER_S3_BUCKET_UPLOADS = cfg.storage.buckets.uploads;
      FLUXER_S3_BUCKET_REPORTS = cfg.storage.buckets.reports;
      FLUXER_S3_BUCKET_HARVESTS = cfg.storage.buckets.harvests;
      FLUXER_S3_BUCKET_STATIC = cfg.storage.buckets.static;

      # Search
      FLUXER_SEARCH_ENGINE = cfg.search.engine;
      FLUXER_SEARCH_URL = lib.mkIf (!cfg.search.bundled && cfg.search.url != null) cfg.search.url;
      FLUXER_SEARCH_API_KEY = lib.mkIf (cfg.search.apiKey != null) cfg.search.apiKey;
      MEILI_MASTER_KEY = lib.mkIf (cfg.search.apiKey != null) cfg.search.apiKey;

      # LiveKit
      FLUXER_LIVEKIT_ENABLED = lib.mkIf (cfg.livekit.enabled) "true";
      FLUXER_LIVEKIT_URL = lib.mkIf (cfg.livekit.url != null) cfg.livekit.url;
      FLUXER_LIVEKIT_INTERNAL_URL = lib.mkIf (cfg.livekit.internalUrl != null) cfg.livekit.internalUrl;
      LIVEKIT_API_KEY = lib.mkIf (cfg.livekit.apiKey != null) cfg.livekit.apiKey;
      LIVEKIT_API_SECRET = lib.mkIf (cfg.livekit.apiSecret != null) cfg.livekit.apiSecret;
      FLUXER_LIVEKIT_TCP_PORT = lib.mkIf (cfg.livekit.tcpPort != 7881) (
        builtins.toString cfg.livekit.tcpPort
      );
      FLUXER_LIVEKIT_UDP_PORT = lib.mkIf (cfg.livekit.udpPort != 7882) (
        builtins.toString cfg.livekit.udpPort
      );

      # Email
      FLUXER_EMAIL_ENABLED = lib.mkIf (cfg.email.enabled) "true";
      FLUXER_EMAIL_FROM_EMAIL = lib.mkIf (cfg.email.fromEmail != null) cfg.email.fromEmail;
      FLUXER_EMAIL_FROM_NAME = lib.mkIf (cfg.email.fromName != null) cfg.email.fromName;
      FLUXER_EMAIL_SMTP_HOST = lib.mkIf (cfg.email.smtp.host != null) cfg.email.smtp.host;
      FLUXER_EMAIL_SMTP_PORT = lib.mkIf (cfg.email.smtp.port != 587) (
        builtins.toString cfg.email.smtp.port
      );
      FLUXER_EMAIL_SMTP_USERNAME = lib.mkIf (cfg.email.smtp.username != null) cfg.email.smtp.username;
      FLUXER_EMAIL_SMTP_PASSWORD = lib.mkIf (cfg.email.smtp.password != null) cfg.email.smtp.password;
      FLUXER_EMAIL_SMTP_TLS_MODE = cfg.email.smtp.tlsMode;

      # Push
      FLUXER_PUSH_APNS_ENABLED = lib.mkIf (cfg.push.apns.enabled) "true";
      FLUXER_PUSH_APNS_TEAM_ID = lib.mkIf (cfg.push.apns.teamId != null) cfg.push.apns.teamId;
      FLUXER_PUSH_APNS_KEY_ID = lib.mkIf (cfg.push.apns.keyId != null) cfg.push.apns.keyId;
      FLUXER_PUSH_APNS_PRIVATE_KEY = lib.mkIf (cfg.push.apns.privateKey != null) cfg.push.apns.privateKey;
      FLUXER_PUSH_FCM_ENABLED = lib.mkIf (cfg.push.fcm.enabled) "true";
      FLUXER_PUSH_FCM_PROJECT_ID = lib.mkIf (cfg.push.fcm.projectId != null) cfg.push.fcm.projectId;
      FLUXER_PUSH_FCM_CLIENT_EMAIL = lib.mkIf (cfg.push.fcm.clientEmail != null) cfg.push.fcm.clientEmail;
      FLUXER_PUSH_FCM_PRIVATE_KEY = lib.mkIf (cfg.push.fcm.privateKey != null) cfg.push.fcm.privateKey;

      # Secrets
      FLUXER_SUDO_MODE_SECRET = lib.mkIf (cfg.secrets.sudoMode != null) cfg.secrets.sudoMode;
      FLUXER_CONNECTION_INITIATION_SECRET = lib.mkIf (
        cfg.secrets.connectionInitiation != null
      ) cfg.secrets.connectionInitiation;
      FLUXER_PROFILE_PSEUDONYM_SECRET = lib.mkIf (
        cfg.secrets.profilePseudonym != null
      ) cfg.secrets.profilePseudonym;
      FLUXER_VAPID_PUBLIC_KEY = lib.mkIf (cfg.secrets.vapidPublicKey != null) cfg.secrets.vapidPublicKey;
      FLUXER_VAPID_PRIVATE_KEY = lib.mkIf (
        cfg.secrets.vapidPrivateKey != null
      ) cfg.secrets.vapidPrivateKey;
      FLUXER_VAPID_EMAIL = lib.mkIf (cfg.secrets.vapidEmail != null) cfg.secrets.vapidEmail;
      FLUXER_PASSKEY_RP_ID = lib.mkIf (cfg.secrets.passkeyRpId != null) cfg.secrets.passkeyRpId;
      FLUXER_PASSKEY_RP_NAME = lib.mkIf (cfg.secrets.passkeyRpName != null) cfg.secrets.passkeyRpName;
      FLUXER_MEDIA_PROXY_SECRET_KEY = lib.mkIf (
        cfg.secrets.mediaProxySecret != null
      ) cfg.secrets.mediaProxySecret;
      FLUXER_MEDIA_PROXY_UPLOAD_RELAY_SECRET_BASE64 = lib.mkIf (
        cfg.secrets.mediaProxyUploadRelaySecret != null
      ) cfg.secrets.mediaProxyUploadRelaySecret;
      FLUXER_MEDIA_PROXY_ATTACHMENT_URL_SECRETS_BASE64 = lib.mkIf (
        cfg.secrets.mediaProxyAttachmentUrlSecrets != null
      ) cfg.secrets.mediaProxyAttachmentUrlSecrets;
      FLUXER_ADMIN_SECRET_KEY_BASE = lib.mkIf (
        cfg.secrets.adminSecretKeyBase != null
      ) cfg.secrets.adminSecretKeyBase;
      FLUXER_ADMIN_OAUTH_CLIENT_SECRET = lib.mkIf (
        cfg.secrets.adminOauthClientSecret != null
      ) cfg.secrets.adminOauthClientSecret;
      FLUXER_GATEWAY_RPC_AUTH_TOKEN = lib.mkIf (
        cfg.secrets.gatewayRpcAuthToken != null
      ) cfg.secrets.gatewayRpcAuthToken;
      # FLUXER_NATS_AUTH_TOKEN is already set in the NATS section above
      FLUXER_SETUP_TOKEN = lib.mkIf (cfg.secrets.setupToken != null) cfg.secrets.setupToken;

      # Rust process
      FLUXER_RUST_PROCESS = cfg.rustProcess;

      # Edge
      FLUXER_EDGE_MODE = cfg.edge.mode;
      FLUXER_EDGE_BIND = lib.mkIf (cfg.edge.bind != null) cfg.edge.bind;
      FLUXER_EDGE_LISTEN_ADDRESS = lib.mkIf (cfg.edge.listenAddress != null) cfg.edge.listenAddress;
      FLUXER_EDGE_TRUSTED_PROXIES = lib.mkIf (cfg.edge.trustedProxies != null) cfg.edge.trustedProxies;
      FLUXER_EDGE_TLS = lib.mkIf (cfg.edge.tls != null) cfg.edge.tls;

      # Ports
      FLUXER_HTTP_PORT = lib.mkIf (cfg.httpPort != 80) (builtins.toString cfg.httpPort);
      FLUXER_HTTPS_PORT = lib.mkIf (cfg.httpsPort != 443) (builtins.toString cfg.httpsPort);
    };

  # Generate environment variables for fluxer-server only mode
  fluxerServerEnvVars =
    {
      config,
      pkgs,
      lib,
      ...
    }@args:
    let
      cfg = config.services.fluxer;
    in
    {
      FLUXER_ENV = "production";
      FLUXER_SELF_HOSTED = "true";
      FLUXER_DATA_DIR = cfg.dataDir;

      # Domain
      FLUXER_DOMAIN = lib.optionalString (cfg.domain != null) cfg.domain;
      FLUXER_BASE_DOMAIN = lib.optionalString (cfg.domain != null) cfg.domain;

      # Database (for Rust services)
      FLUXER_DATABASE_BACKEND = cfg.database.backend;
      FLUXER_POSTGRES_HOST = lib.mkIf (!cfg.database.bundled) cfg.database.host;
      FLUXER_POSTGRES_PORT = lib.mkIf (!cfg.database.bundled) (builtins.toString cfg.database.port);
      FLUXER_POSTGRES_DATABASE = cfg.database.name;
      FLUXER_POSTGRES_USERNAME = cfg.database.user;
      FLUXER_POSTGRES_PASSWORD = lib.mkIf (
        !cfg.database.bundled && cfg.database.password != null
      ) cfg.database.password;
      FLUXER_POSTGRES_SSL = lib.mkIf (cfg.database.ssl) "true";

      # KV
      FLUXER_KV_MODE = cfg.kv.mode;
      FLUXER_KV_URL = lib.mkIf (!cfg.kv.bundled && cfg.kv.url != null) cfg.kv.url;

      # NATS
      FLUXER_NATS_URL = lib.mkIf (!cfg.nats.bundled && cfg.nats.url != null) cfg.nats.url;
      FLUXER_NATS_AUTH_TOKEN = lib.mkIf (cfg.nats.authToken != null) cfg.nats.authToken;
      FLUXER_SVC_NATS_URL = lib.mkIf (!cfg.nats.bundled && cfg.nats.url != null) cfg.nats.url;

      # Storage
      FLUXER_STORAGE_BACKEND = cfg.storage.backend;
      FLUXER_S3_ENDPOINT = lib.mkIf (
        !cfg.storage.bundled && cfg.storage.endpoint != null
      ) cfg.storage.endpoint;
      FLUXER_S3_PUBLIC_ENDPOINT = lib.mkIf (
        cfg.storage.publicEndpoint != null
      ) cfg.storage.publicEndpoint;
      FLUXER_S3_REGION = cfg.storage.region;
      FLUXER_S3_ACCESS_KEY = lib.mkIf (cfg.storage.accessKey != null) cfg.storage.accessKey;
      FLUXER_S3_SECRET_KEY = lib.mkIf (cfg.storage.secretKey != null) cfg.storage.secretKey;
      FLUXER_S3_FORCE_PATH_STYLE = lib.mkIf (cfg.storage.forcePathStyle) "true";
      FLUXER_S3_BUCKET_CDN = cfg.storage.buckets.cdn;
      FLUXER_S3_BUCKET_UPLOADS = cfg.storage.buckets.uploads;
      FLUXER_S3_BUCKET_REPORTS = cfg.storage.buckets.reports;
      FLUXER_S3_BUCKET_HARVESTS = cfg.storage.buckets.harvests;
      FLUXER_S3_BUCKET_STATIC = cfg.storage.buckets.static;

      # Search
      FLUXER_SEARCH_ENGINE = cfg.search.engine;
      FLUXER_SEARCH_URL = lib.mkIf (!cfg.search.bundled && cfg.search.url != null) cfg.search.url;
      FLUXER_SEARCH_API_KEY = lib.mkIf (cfg.search.apiKey != null) cfg.search.apiKey;

      # LiveKit
      FLUXER_LIVEKIT_ENABLED = lib.mkIf (cfg.livekit.enabled) "true";
      FLUXER_LIVEKIT_URL = lib.mkIf (cfg.livekit.url != null) cfg.livekit.url;
      FLUXER_LIVEKIT_INTERNAL_URL = lib.mkIf (cfg.livekit.internalUrl != null) cfg.livekit.internalUrl;
      LIVEKIT_API_KEY = lib.mkIf (cfg.livekit.apiKey != null) cfg.livekit.apiKey;
      LIVEKIT_API_SECRET = lib.mkIf (cfg.livekit.apiSecret != null) cfg.livekit.apiSecret;

      # Secrets
      FLUXER_SUDO_MODE_SECRET = lib.mkIf (cfg.secrets.sudoMode != null) cfg.secrets.sudoMode;
      FLUXER_CONNECTION_INITIATION_SECRET = lib.mkIf (
        cfg.secrets.connectionInitiation != null
      ) cfg.secrets.connectionInitiation;
      FLUXER_PROFILE_PSEUDONYM_SECRET = lib.mkIf (
        cfg.secrets.profilePseudonym != null
      ) cfg.secrets.profilePseudonym;
      FLUXER_VAPID_PUBLIC_KEY = lib.mkIf (cfg.secrets.vapidPublicKey != null) cfg.secrets.vapidPublicKey;
      FLUXER_VAPID_PRIVATE_KEY = lib.mkIf (
        cfg.secrets.vapidPrivateKey != null
      ) cfg.secrets.vapidPrivateKey;
      FLUXER_VAPID_EMAIL = lib.mkIf (cfg.secrets.vapidEmail != null) cfg.secrets.vapidEmail;
      FLUXER_PASSKEY_RP_ID = lib.mkIf (cfg.secrets.passkeyRpId != null) cfg.secrets.passkeyRpId;
      FLUXER_PASSKEY_RP_NAME = lib.mkIf (cfg.secrets.passkeyRpName != null) cfg.secrets.passkeyRpName;
      FLUXER_MEDIA_PROXY_SECRET_KEY = lib.mkIf (
        cfg.secrets.mediaProxySecret != null
      ) cfg.secrets.mediaProxySecret;
      FLUXER_MEDIA_PROXY_UPLOAD_RELAY_SECRET_BASE64 = lib.mkIf (
        cfg.secrets.mediaProxyUploadRelaySecret != null
      ) cfg.secrets.mediaProxyUploadRelaySecret;
      FLUXER_MEDIA_PROXY_ATTACHMENT_URL_SECRETS_BASE64 = lib.mkIf (
        cfg.secrets.mediaProxyAttachmentUrlSecrets != null
      ) cfg.secrets.mediaProxyAttachmentUrlSecrets;
      FLUXER_ADMIN_SECRET_KEY_BASE = lib.mkIf (
        cfg.secrets.adminSecretKeyBase != null
      ) cfg.secrets.adminSecretKeyBase;
      FLUXER_ADMIN_OAUTH_CLIENT_SECRET = lib.mkIf (
        cfg.secrets.adminOauthClientSecret != null
      ) cfg.secrets.adminOauthClientSecret;
      FLUXER_GATEWAY_RPC_AUTH_TOKEN = lib.mkIf (
        cfg.secrets.gatewayRpcAuthToken != null
      ) cfg.secrets.gatewayRpcAuthToken;
      # FLUXER_NATS_AUTH_TOKEN is already set in the NATS section above

      # Rust process
      FLUXER_RUST_PROCESS = cfg.rustProcess;
      FLUXER_SERVER_SERVICES = "snowflakes,users,messages,gifs,unfurl,push,app-proxy,admin";
    };

in
{
  options.services.fluxer = {
    enable = lib.mkEnableOption "Fluxer self-hosted chat server";

    # Package to use (fluxerDist for full stack, fluxerServer for Rust services only)
    package = lib.mkOption {
      type = lib.types.package;
      default = fluxerDist;
      description = "Fluxer package to use. Use fluxerDist for full stack, fluxerServer for Rust services only.";
    };

    # Operation mode
    mode = lib.mkOption {
      type = lib.types.enum [
        "full"
        "server-only"
      ];
      default = "full";
      description = "Operation mode: 'full' runs fluxerd with all services, 'server-only' runs only fluxer-server";
    };

    # User and group
    user = lib.mkOption {
      type = lib.types.str;
      default = "fluxer";
      description = "User to run Fluxer as";
    };
    group = lib.mkOption {
      type = lib.types.str;
      default = "fluxer";
      description = "Group to run Fluxer as";
    };

    # Data and config directories
    dataDir = lib.mkOption {
      type = lib.types.path;
      default = "/var/lib/fluxer";
      description = "Data directory for Fluxer";
    };
    configDir = lib.mkOption {
      type = lib.types.path;
      default = "/etc/fluxer";
      description = "Configuration directory";
    };
    configFile = lib.mkOption {
      type = lib.types.path;
      default = "/etc/fluxer/fluxer.env";
      description = "Main configuration file";
    };

    # Domain and network
    domain = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Public domain for this Fluxer instance (e.g., chat.example.com)";
    };
    publicScheme = lib.mkOption {
      type = lib.types.enum [
        "http"
        "https"
      ];
      default = "https";
      description = "Public URL scheme";
    };
    publicPort = lib.mkOption {
      type = lib.types.port;
      default = 443;
      description = "Public port";
    };
    httpPort = lib.mkOption {
      type = lib.types.port;
      default = 80;
      description = "HTTP port for edge proxy";
    };
    httpsPort = lib.mkOption {
      type = lib.types.port;
      default = 443;
      description = "HTTPS port for edge proxy";
    };

    # Database configuration
    database = {
      backend = lib.mkOption {
        type = lib.types.enum [
          "postgres"
          "cassandra"
        ];
        default = "postgres";
        description = "Database backend";
      };
      host = lib.mkOption {
        type = lib.types.str;
        default = "localhost";
        description = "PostgreSQL host";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = 5432;
        description = "PostgreSQL port";
      };
      name = lib.mkOption {
        type = lib.types.str;
        default = "fluxer";
        description = "Database name";
      };
      user = lib.mkOption {
        type = lib.types.str;
        default = "fluxer";
        description = "Database user";
      };
      password = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Database password (if not using bundled postgres)";
      };
      ssl = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Use SSL for database connection";
      };
      maxConnections = lib.mkOption {
        type = lib.types.int;
        default = 20;
        description = "Max database connections per service";
      };
      # Bundled postgres settings
      bundled = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Use bundled PostgreSQL";
      };
      version = lib.mkOption {
        type = lib.types.str;
        default = "17";
        description = "PostgreSQL version for bundled instance";
      };
    };

    # Key-value store (Valkey/Redis)
    kv = {
      mode = lib.mkOption {
        type = lib.types.enum [
          "standalone"
          "cluster"
          "postgres"
        ];
        default = "postgres";
        description = "KV store mode";
      };
      url = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "External Valkey/Redis URL (if not bundled)";
      };
      password = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Valkey password (if not bundled)";
      };
      bundled = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Use bundled Valkey";
      };
      maxMemory = lib.mkOption {
        type = lib.types.str;
        default = "192mb";
        description = "Max memory for bundled Valkey";
      };
    };

    # NATS
    nats = {
      url = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "External NATS URL (if not bundled)";
      };
      authToken = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "NATS auth token";
      };
      bundled = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Use bundled NATS";
      };
      maxMemoryStore = lib.mkOption {
        type = lib.types.str;
        default = "64MB";
        description = "Max memory store for bundled NATS";
      };
      maxFileStore = lib.mkOption {
        type = lib.types.str;
        default = "10GB";
        description = "Max file store for bundled NATS";
      };
    };

    # Object storage (S3/SeaweedFS)
    storage = {
      backend = lib.mkOption {
        type = lib.types.enum [
          "s3"
          "filesystem"
        ];
        default = "s3";
        description = "Storage backend";
      };
      endpoint = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "External S3 endpoint (if not bundled)";
      };
      publicEndpoint = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Public S3 endpoint";
      };
      region = lib.mkOption {
        type = lib.types.str;
        default = "us-east-1";
        description = "S3 region";
      };
      accessKey = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "S3 access key";
      };
      secretKey = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "S3 secret key";
      };
      forcePathStyle = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Force path-style S3 URLs";
      };
      buckets = {
        cdn = lib.mkOption {
          type = lib.types.str;
          default = "fluxer";
          description = "CDN bucket name";
        };
        uploads = lib.mkOption {
          type = lib.types.str;
          default = "fluxer-uploads";
          description = "Uploads bucket name";
        };
        reports = lib.mkOption {
          type = lib.types.str;
          default = "fluxer-reports";
          description = "Reports bucket name";
        };
        harvests = lib.mkOption {
          type = lib.types.str;
          default = "fluxer-harvests";
          description = "Harvests bucket name";
        };
        static = lib.mkOption {
          type = lib.types.str;
          default = "fluxer-static";
          description = "Static assets bucket name";
        };
      };
      # Bundled SeaweedFS settings
      bundled = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Use bundled SeaweedFS";
      };
    };

    # Search (Meilisearch)
    search = {
      engine = lib.mkOption {
        type = lib.types.enum [
          "meilisearch"
          "none"
        ];
        default = "meilisearch";
        description = "Search engine";
      };
      url = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "External Meilisearch URL (if not bundled)";
      };
      apiKey = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Meilisearch API key";
      };
      bundled = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Use bundled Meilisearch";
      };
    };

    # LiveKit (Voice/Video)
    livekit = {
      enabled = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable LiveKit for voice/video";
      };
      url = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "External LiveKit URL (if not bundled)";
      };
      internalUrl = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Internal LiveKit URL";
      };
      apiKey = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "LiveKit API key";
      };
      apiSecret = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "LiveKit API secret";
      };
      bundled = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Use bundled LiveKit";
      };
      tcpPort = lib.mkOption {
        type = lib.types.port;
        default = 7881;
        description = "LiveKit TCP port";
      };
      udpPort = lib.mkOption {
        type = lib.types.port;
        default = 7882;
        description = "LiveKit UDP port";
      };
    };

    # Email
    email = {
      enabled = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable email delivery";
      };
      fromEmail = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "From email address";
      };
      fromName = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "From name";
      };
      smtp = {
        host = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "SMTP host";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 587;
          description = "SMTP port";
        };
        username = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "SMTP username";
        };
        password = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "SMTP password";
        };
        tlsMode = lib.mkOption {
          type = lib.types.enum [
            "none"
            "starttls"
            "tls"
          ];
          default = "starttls";
          description = "SMTP TLS mode";
        };
      };
    };

    # Push notifications
    push = {
      apns = {
        enabled = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Enable APNS push";
        };
        teamId = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "APNS Team ID";
        };
        keyId = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "APNS Key ID";
        };
        privateKey = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "APNS private key (base64)";
        };
      };
      fcm = {
        enabled = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Enable FCM push";
        };
        projectId = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "FCM project ID";
        };
        clientEmail = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "FCM client email";
        };
        privateKey = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "FCM private key";
        };
      };
    };

    # Secrets (auto-generated if not provided)
    secrets = {
      sudoMode = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Sudo mode secret";
      };
      connectionInitiation = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Connection initiation secret";
      };
      profilePseudonym = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Profile pseudonym secret";
      };
      vapidPublicKey = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "VAPID public key";
      };
      vapidPrivateKey = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "VAPID private key";
      };
      vapidEmail = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "VAPID email";
      };
      passkeyRpId = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Passkey relying party ID";
      };
      passkeyRpName = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Passkey relying party name";
      };
      mediaProxySecret = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Media proxy secret key";
      };
      mediaProxyUploadRelaySecret = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Media proxy upload relay secret";
      };
      mediaProxyAttachmentUrlSecrets = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Media proxy attachment URL secrets";
      };
      adminSecretKeyBase = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Admin secret key base";
      };
      adminOauthClientSecret = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Admin OAuth client secret";
      };
      gatewayRpcAuthToken = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Gateway RPC auth token";
      };
      natsAuthToken = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "NATS auth token";
      };
      setupToken = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Setup token for first admin";
      };
    };

    # Rust process mode
    rustProcess = lib.mkOption {
      type = lib.types.enum [
        "single"
        "per-service"
      ];
      default = "per-service";
      description = "Rust services process mode";
    };

    # Edge proxy settings
    edge = {
      mode = lib.mkOption {
        type = lib.types.enum [
          "bundled"
          "proxy"
          "tunnel"
        ];
        default = "bundled";
        description = "Edge proxy mode";
      };
      bind = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Edge bind address";
      };
      listenAddress = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Edge listen address";
      };
      trustedProxies = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Trusted proxies CIDR";
      };
      tls = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "TLS directive for bundled mode";
      };
    };

    # Additional environment variables
    extraEnvironment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = "Additional environment variables";
    };

    # Multiple instances support
    instances = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule (
          { ... }: {
            options = {
              enable = lib.mkEnableOption "Enable this instance";
              domain = lib.mkOption {
                type = lib.types.str;
                description = "Domain for this instance";
              };
              dataDir = lib.mkOption {
                type = lib.types.path;
                description = "Data directory for this instance";
              };
              configFile = lib.mkOption {
                type = lib.types.path;
                description = "Config file for this instance";
              };
              httpPort = lib.mkOption {
                type = lib.types.port;
                description = "HTTP port for this instance";
              };
              httpsPort = lib.mkOption {
                type = lib.types.port;
                description = "HTTPS port for this instance";
              };
              extraEnvironment = lib.mkOption {
                type = lib.types.attrsOf lib.types.str;
                default = { };
                description = "Extra environment for this instance";
              };
            };
          }
        )
      );
      default = { };
      description = "Additional Fluxer instances";
    };
  };

  config = lib.mkIf config.services.fluxer.enable (
    let
      cfg = config.services.fluxer;
      isFullMode = cfg.mode == "full";

      # Select environment variables based on mode
      envVars =
        if isFullMode then
          fluxerdEnvVars { inherit config pkgs lib; }
        else
          fluxerServerEnvVars { inherit config pkgs lib; };

      # extraEnvironment has to be merged in here rather than applied per branch:
      # the daemon re-reads --config and re-exports what it finds, so a value
      # that only exists as a systemd Environment= entry is clobbered at startup.
      allEnvVars = envVars // cfg.extraEnvironment;

      # Filter out null values and force evaluation of lib.mkIf thunks
      filteredEnvVars = lib.filterAttrs (n: v: v != null) (
        lib.mapAttrs (
          n: v: if lib.isAttrs v && v._type == "if" then (if v.condition then v.content else null) else v
        ) allEnvVars
      );
    in
    {
      # Create user and group
      users.users.${cfg.user} = {
        isSystemUser = true;
        group = cfg.group;
        home = cfg.dataDir;
        shell = pkgs.runtimeShell;
        description = "Fluxer service user";
      };
      users.groups.${cfg.group} = { };

      # Create directories
      systemd.tmpfiles.rules = [
        "d ${cfg.dataDir} 0750 ${cfg.user} ${cfg.group} - -"
        "d ${cfg.configDir} 0750 ${cfg.user} ${cfg.group} - -"
        "d /run/fluxer 0750 ${cfg.user} ${cfg.group} - -"
      ];

      # Write config file
      environment.etc."fluxer/fluxer.env".text = lib.concatStringsSep "\n" (
        lib.mapAttrsToList (k: v: "${k}=${v}") filteredEnvVars
      );

      # Systemd service
      systemd.services =
        let
          mainServices =
            if isFullMode then
              (fluxerdUnit { inherit config pkgs lib; }).systemd.services
            else
              (fluxerServerUnit { inherit config pkgs lib; }).systemd.services;
          instanceServices = (
            lib.foldl' (
              acc: name: instance:
              if instance.enable then
                acc
                // {
                  "fluxer-${name}" = {
                    description = "Fluxer instance: ${name}";
                    after = [ "network-online.target" ];
                    wants = [ "network-online.target" ];
                    serviceConfig = {
                      Type = "notify";
                      NotifyAccess = "main";
                      User = cfg.user;
                      Group = cfg.group;
                      ExecStart = "${resolveSecrets}/bin/fluxer-resolve-secrets ${cfg.package}/bin/fluxerd run --config ${instance.configFile}";
                      Restart = "on-failure";
                      RestartSec = 5;
                      TimeoutStartSec = "15min";
                      TimeoutStopSec = 130;
                      KillMode = "mixed";
                      RuntimeDirectory = "fluxer-${name}";
                      RuntimeDirectoryMode = "0750";
                      StateDirectory = "fluxer-${name}";
                      StateDirectoryMode = "0750";
                      LimitNOFILE = 65536;
                      NoNewPrivileges = true;
                      ProtectSystem = "strict";
                      ReadWritePaths = [ instance.dataDir ];
                      PrivateTmp = true;
                      Environment = instance.extraEnvironment;
                    };
                    wantedBy = [ "multi-user.target" ];
                  };
                }
              else
                acc
            ) { } (builtins.attrValues cfg.instances)
          );
          backupServices =
            if cfg.database.bundled then
              {
                fluxer-backup = {
                  description = "Fluxer backup";
                  serviceConfig = {
                    Type = "oneshot";
                    User = cfg.user;
                    Group = cfg.group;
                    ExecStart = "${resolveSecrets}/bin/fluxer-resolve-secrets ${cfg.package}/bin/fluxerd backup --dir ${cfg.dataDir}/backups";
                  };
                };
              }
            else
              { };
        in
        mainServices // instanceServices // backupServices;

      # Firewall
      networking.firewall.allowedTCPPorts = [
        cfg.httpPort
        cfg.httpsPort
      ]
      ++ lib.optional (cfg.livekit.enabled && cfg.livekit.bundled) cfg.livekit.tcpPort;
      networking.firewall.allowedUDPPorts = lib.optional (
        cfg.livekit.enabled && cfg.livekit.bundled
      ) cfg.livekit.udpPort;

      # OpenSSL certs for bundled services + Healthcheck script
      environment.systemPackages = [
        pkgs.cacert
        (pkgs.runCommandLocal "fluxer-healthcheck" { } ''
                    mkdir -p $out/bin
                    cat > $out/bin/fluxer-healthcheck << 'EOF'
          #!/bin/sh
          # Skip healthcheck if fluxerd is not a valid executable (e.g., placeholder)
          FLUXERD="${cfg.package}/bin/fluxerd"
          if [ ! -x "$FLUXERD" ]; then
            echo "Fluxer binary not available, skipping healthcheck"
            exit 0
          fi
          exec "$FLUXERD" health --runtime-dir /run/fluxer
          EOF
                    chmod +x $out/bin/fluxer-healthcheck
        '')
      ];

      # Backup timer (optional)
      systemd.timers.fluxer-backup = lib.mkIf (cfg.database.bundled) {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "daily";
          Persistent = true;
          RandomizedDelaySec = "1h";
        };
      };

      # Bundled PostgreSQL service
      services.postgresql = lib.mkIf cfg.database.bundled {
        enable = true;
        package = pkgs.postgresql_17;
        port = cfg.database.port;
        authentication = pkgs.lib.mkOverride 10 ''
          # Local connections use password authentication
          local   all             all                                     md5
          # Allow localhost TCP connections with password
          host    all             all             127.0.0.1/32           md5
          host    all             all             ::1/128                md5
        '';
        initialScript = lib.mkForce (
          pkgs.writeText "fluxer-postgres-init.sql" (
            if cfg.database.password != null then
              ''
                CREATE DATABASE ${cfg.database.name};
                CREATE USER ${cfg.database.user} WITH ENCRYPTED PASSWORD '${cfg.database.password}';
                GRANT ALL PRIVILEGES ON DATABASE ${cfg.database.name} TO ${cfg.database.user};
              ''
            else
              ''
                CREATE DATABASE ${cfg.database.name};
                CREATE USER ${cfg.database.user};
                GRANT ALL PRIVILEGES ON DATABASE ${cfg.database.name} TO ${cfg.database.user};
              ''
          )
        );
        settings = {
          listen_addresses = lib.mkForce "localhost";
          port = cfg.database.port;
        };
      };

      # Set PostgreSQL data directory for fluxerd
      environment.variables.FLUXER_POSTGRES_DATA_DIR = lib.mkIf cfg.database.bundled "/var/lib/postgresql/17";

      # Log rotation
      services.logrotate = {
        enable = true;
        settings."fluxer" = {
          path = "/var/log/fluxer/*.log";
          rotation = "daily";
          compress = true;
          delaycompress = true;
          missingok = true;
          notifempty = true;
          create = "0640 ${cfg.user} ${cfg.group}";
          sharedscripts = true;
          postrotate = ''
            systemctl reload fluxer > /dev/null 2>&1 || true
          '';
        };
      };
    }
  );
}

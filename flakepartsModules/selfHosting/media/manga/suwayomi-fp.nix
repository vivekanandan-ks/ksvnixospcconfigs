{
  inputs,
  lib,
  ...
}: let
  port = 4567;
  # Flame Comics omitted: upstream domain redirects to Discord
  extensionIds = [
    "eu.kanade.tachiyomi.extension.all.mangadex"
    "eu.kanade.tachiyomi.extension.en.mangakakalot"
    "eu.kanade.tachiyomi.extension.en.asurascans"
    "eu.kanade.tachiyomi.extension.all.mangafire"
  ];

  mkPreloadScript = pkgs:
    pkgs.writeShellApplication {
      name = "suwayomi-preload-extensions";
      runtimeInputs = [
        pkgs.curl
        pkgs.jq
      ];
      text = ''
        url="http://127.0.0.1:${toString port}"

        gql() {
          local payload resp
          payload=$(jq -nc --arg q "$1" '{query: $q}')
          resp=$(curl -sf -X POST -H "Content-Type: application/json" -d "$payload" "$url/api/graphql") || return 1
          if ! jq -e '(.errors // []) | length == 0' >/dev/null <<<"$resp"; then
            echo "GraphQL error: $resp" >&2
            return 1
          fi
        }

        # Match 360s systemd TimeoutStartSec while waiting for JVM startup
        curl -sf --retry 360 --retry-delay 1 --retry-all-errors "$url/api/v1/meta" >/dev/null

        # Declaratively enforce Download Ahead (Auto download while reading = OFF / 0)
        gql 'mutation { setGlobalMeta(input: { meta: { key: "webUI_downloadAheadLimit", value: "0" } }) { clientMutationId } }'

        # Refresh store catalog first so updateExtensions detects missing/outdated extensions
        if ! gql 'mutation { fetchExtensions(input: {}) { clientMutationId } }' \
          || ! gql 'mutation { updateExtensions(input: { ids: ${builtins.toJSON extensionIds}, patch: { install: true, update: true } }) { extensions { pkgName } } }'; then
          echo "Warning: Extension sync failed (offline or upstream error); keeping existing extensions." >&2
        fi
      '';
    };
in {
  perSystem = {pkgs, ...}: let
    preload = mkPreloadScript pkgs;
  in {
    checks.suwayomi-preload-extensions =
      pkgs.runCommand "suwayomi-preload-extensions-check" {
        nativeBuildInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.gnugrep
        ];
      } ''
        set -euo pipefail
        mkdir -p "$TMPDIR/bin"
        export LOG="$TMPDIR/curl.log"

        substitute "${lib.getExe preload}" "$TMPDIR/bin/preload" \
          --replace-fail "${lib.getBin pkgs.curl}/bin" "$TMPDIR/bin"
        chmod +x "$TMPDIR/bin/preload"

        cat > "$TMPDIR/bin/curl" << 'EOF'
        #!${pkgs.bash}/bin/bash
        set -euo pipefail
        echo "$*" >> "$LOG"
        [[ "$*" == *"/api/graphql"* ]] || exit 0
        case "''${STUB_MODE:-ok}" in
          meta_err) echo '{"errors":[{"message":"bad query"}]}' ;;
          sync_err) [[ "$*" == *"fetchExtensions"* ]] && echo '{"errors":[{"message":"offline"}]}' || echo '{"data":{}}' ;;
          *) echo '{"data":{}}' ;;
        esac
        EOF
        chmod +x "$TMPDIR/bin/curl"

        "$TMPDIR/bin/preload"
        grep -q '/api/v1/meta' "$LOG"
        grep -q 'setGlobalMeta' "$LOG"
        grep -q 'fetchExtensions' "$LOG"
        grep -q 'updateExtensions' "$LOG"
        grep -q 'eu.kanade.tachiyomi.extension.en.mangakakalot' "$LOG"

        ! STUB_MODE=meta_err "$TMPDIR/bin/preload" 2>/dev/null

        STUB_MODE=sync_err "$TMPDIR/bin/preload" 2>"$TMPDIR/err.log"
        grep -q 'Warning: Extension sync failed' "$TMPDIR/err.log"

        touch "$out"
      '';
  };

  flake.nixosModules.selfHosting = {pkgs, ...}:
    lib.mkIf (inputs ? nixflix) {
      # 1. Automated Manga & Manhwa Scraper / Downloader
      services.suwayomi-server = {
        enable = true;
        # Bump to v2.4.2366 to support Extension API v1.6 and Mihon Extension Stores
        package = pkgs.suwayomi-server.overrideAttrs (_old: rec {
          version = "2.4.2366";
          src = pkgs.fetchurl {
            url = "https://github.com/Suwayomi/Suwayomi-Server/releases/download/v${version}/Suwayomi-Server-v${version}.jar";
            hash = "sha256-r5/rIK+dfr6eMHaebG68f8erHERziNQuAoCx2l/ge/0=";
          };
        });
        group = "media";
        dataDir = "/var/lib/suwayomi-server";
        settings = {
          server = {
            ip = "0.0.0.0";
            port = 4567;
            downloadsPath = "/data/media/manga";
            downloadAsCbz = true;
            autoDownloadNewChapters = true;
            excludeEntryWithUnreadChapters = false;
            systemTrayEnabled = false;
            initialOpenInBrowserEnabled = false;
            extensionStores = [
              "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.json"
            ];
            # Automated Cloudflare bypass via localhost FlareSolverr
            flareSolverrEnabled = true;
            flareSolverrUrl = "http://127.0.0.1:8191";
            flareSolverrTimeout = 60;
            flareSolverrSessionName = "suwayomi";
            flareSolverrSessionTtl = 5;
            flareSolverrAsResponseFallback = true;
          };
        };
      };

      # Ensure suwayomi system user has write access to /data/media/manga
      users.users.suwayomi.extraGroups = ["media"];

      # HotSpot JVM flag to avoid VerifyError on minified / transpiled bytecode
      systemd.services.suwayomi-server.environment = {
        JAVA_TOOL_OPTIONS = "-Xverify:none";
      };

      # Guard suwayomi startup: strictly wait for /data/media/manga filesystem mount
      systemd.services.suwayomi-server.unitConfig = {
        RequiresMountsFor = ["/data/media/manga"];
      };

      # Deprioritize background I/O so mass chapter downloading does not starve desktop responsiveness
      systemd.services.suwayomi-server.serviceConfig = {
        Nice = 10;
        IOSchedulingClass = "best-effort";
        IOSchedulingPriority = 7;
      };

      # Expose friendly mDNS domain
      localServicesPorts.suwayomi = {
        proxyPort = port;
        title = "Suwayomi";
        category = "Manga";
        role = "admin";
      };

      # Allow incoming Web UI connections from LAN & NetBird (trusted)
      networking.firewall.extraCommands = ''
        iptables -A nixos-fw -p tcp --dport ${toString port} -s 192.168.0.0/16 -j nixos-fw-accept
        iptables -A nixos-fw -p tcp --dport ${toString port} -s 10.0.0.0/8 -j nixos-fw-accept
      '';

      # 2. Declarative Extension Provisioner & Settings Service (Native Localhost)
      systemd.services.suwayomi-preload-extensions = {
        description = "Declarative Suwayomi Manga/Manhwa Extension Provisioner";
        wantedBy = ["multi-user.target"];
        after = ["suwayomi-server.service" "network-online.target"];
        requires = ["suwayomi-server.service"];
        wants = ["network-online.target"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = "360s";
          ExecStart = lib.getExe (mkPreloadScript pkgs);
        };
      };
    };
}

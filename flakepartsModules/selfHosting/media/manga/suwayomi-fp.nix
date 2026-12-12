{
  inputs,
  lib,
  ...
}: {
  flake.nixosModules.selfHosting = {pkgs, ...}: let
    port = 4567;
    extensionStoreUrl = "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.json";

    # Declarative extension packages (resolved at service runtime from extensionStoreUrl)
    mangaExtensions = [
      # 1. MangaDex
      {
        name = "MangaDex";
        pkgName = "eu.kanade.tachiyomi.extension.all.mangadex";
      }
      # 2. Mangakakalot
      {
        name = "Mangakakalot";
        pkgName = "eu.kanade.tachiyomi.extension.en.mangakakalot";
      }
      # 3. Asura Scans
      {
        name = "Asura Scans";
        pkgName = "eu.kanade.tachiyomi.extension.en.asurascans";
      }
      # 4. Flame Comics (temporarily disabled: upstream flamecomics.xyz domain migrated/redirects to Discord)
      # {
      #   name = "Flame Comics";
      #   pkgName = "eu.kanade.tachiyomi.extension.en.flamecomics";
      # }
      # 5. MangaFire
      {
        name = "MangaFire";
        pkgName = "eu.kanade.tachiyomi.extension.all.mangafire";
      }
    ];
  in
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
              extensionStoreUrl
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
        wants = ["network-online.target"];
        requires = ["suwayomi-server.service"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = "360s";
          ExecStart = pkgs.writeShellScript "suwayomi-preload-extensions" ''
            set -euo pipefail

            echo "Waiting for Suwayomi-Server API on localhost:${toString port}..."
            SERVER_ONLINE=0
            for i in $(seq 1 300); do
              if ${pkgs.curl}/bin/curl -s -f http://127.0.0.1:${toString port}/api/v1/meta >/dev/null 2>&1; then
                echo "Suwayomi-Server is online."
                SERVER_ONLINE=1
                break
              fi
              sleep 1
            done

            if [ "$SERVER_ONLINE" -eq 0 ]; then
              echo "Suwayomi-Server API did not become ready within 300s. Skipping extension provisioning."
              exit 1
            fi

            # Declaratively enforce Download Ahead (Auto download while reading = OFF / 0)
            ${pkgs.curl}/bin/curl -s -X POST -H "Content-Type: application/json" \
              -d '{"query":"mutation { setGlobalMeta(input: { meta: { key: \"webUI_downloadAheadLimit\", value: \"0\" } }) { clientMutationId } }"}' \
              http://127.0.0.1:${toString port}/api/graphql >/dev/null 2>&1 || true

            STATE_DIR="/var/lib/suwayomi-server"
            TMP_DIR="$(${pkgs.coreutils}/bin/mktemp -d)"
            trap '${pkgs.coreutils}/bin/rm -rf "$TMP_DIR"' EXIT

            INDEX_FILE="$TMP_DIR/index.json"
            if ! ${pkgs.curl}/bin/curl -fsSL --retry 3 --max-time 30 -o "$INDEX_FILE" "${extensionStoreUrl}"; then
              echo "Warning: Could not fetch extension index from ${extensionStoreUrl}. Skipping extension provisioning."
              exit 0
            fi

            provision_extension() {
              local NAME="$1"
              local PKG_NAME="$2"
              local MARKER="$STATE_DIR/.nix-ext-$PKG_NAME"

              local EXT_META EXT_VER EXT_URL
              EXT_META="$(${pkgs.jq}/bin/jq -r --arg pkg "$PKG_NAME" \
                'limit(1; .extensionList.extensions[] | select(.packageName == $pkg)) | "\(.versionName)\t\(.resources.jarUrl)"' \
                "$INDEX_FILE")"
              IFS=$'\t' read -r EXT_VER EXT_URL <<< "$EXT_META"

              if [ -z "$EXT_VER" ] || [ -z "$EXT_URL" ] || [ "$EXT_VER" = "null" ] || [ "$EXT_URL" = "null" ]; then
                echo "Warning: Could not resolve $NAME ($PKG_NAME) from extension index. Skipping."
                return 0
              fi

              if [ -f "$MARKER" ] && [ "$(cat "$MARKER" 2>/dev/null || true)" = "$EXT_VER" ]; then
                echo "Extension $NAME (v$EXT_VER) is up-to-date. Skipping."
                return 0
              fi

              echo "Provisioning extension: $NAME ($PKG_NAME v$EXT_VER)..."
              local JAR_FILE="$TMP_DIR/$PKG_NAME.jar"
              if ! ${pkgs.curl}/bin/curl -fsSL --retry 3 --max-time 120 -o "$JAR_FILE" "$EXT_URL"; then
                echo "Warning: Failed to download $NAME from $EXT_URL."
                return 0
              fi

              # Uninstall any existing/broken version only after new JAR downloads cleanly
              ${pkgs.curl}/bin/curl -s "http://127.0.0.1:${toString port}/api/v1/extension/uninstall/$PKG_NAME" >/dev/null 2>&1 || true
              if ${pkgs.curl}/bin/curl -s -f -X POST -F "file=@$JAR_FILE" http://127.0.0.1:${toString port}/api/v1/extension/install >/dev/null 2>&1; then
                echo "$EXT_VER" > "$MARKER"
                echo "Successfully installed $NAME (v$EXT_VER)."
              else
                echo "Warning: Failed to install $NAME."
              fi
            }

            ${lib.concatMapStringsSep "\n" (ext: "provision_extension ${lib.escapeShellArg ext.name} ${lib.escapeShellArg ext.pkgName}") mangaExtensions}

            echo "All declared Manga/Manhwa extensions provisioned successfully."
          '';
        };
      };
    };
}

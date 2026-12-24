{
  config,
  inputs,
  ...
}: let
  # 1. Shared Nix settings (applied to both /etc/nix/nix.conf and ~/.config/nix/nix.conf)
  # Automatically populated from all distributed flake-file.nixConfig declarations across the codebase
  commonSettings = {
    # Auto-optimise store on new builds
    auto-optimise-store = true;

    # Allow import-from-derivation
    allow-import-from-derivation = true;

    # Inherit CPU limits, parallel evaluation, and experimental features from flake-file
    inherit
      (config.flake-file.nixConfig)
      max-jobs
      cores
      eval-cores
      eval-max-fibers
      extra-experimental-features
      ;

    # Inherit all distributed substituters and trusted keys merged by flake-file
    extra-substituters = config.flake-file.nixConfig.extra-substituters;
    extra-trusted-public-keys = config.flake-file.nixConfig.extra-trusted-public-keys;

    # download buffer size; default size is 16mb (16*1024*1024)
    #download-buffer-size = 6710886400;
  };

  # 2. Shared flake registries (accessible via `nix run nixpkgs#...` and `nix shell nixpkgs#...`)
  commonRegistry = {
    nixpkgs.flake = inputs.nixpkgs;
  };
in {
  # ─── UNIVERSAL STANDALONE CACHES (Owned by base nix-settings) ─────────────
  flake-file.nixConfig = {
    max-jobs = "auto";
    cores = 0;
    eval-cores = 2;
    eval-max-fibers = 4;

    extra-experimental-features = [
      "nix-command"
      "flakes"
      "baked-derivations"
      "pipe-operators"
    ];

    extra-substituters = [
      "https://cache.nixos.org"
      "https://nix-community.cachix.org"
      # "https://hydra.nix-community.org"
    ];
    extra-trusted-public-keys = [
      "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    ];
  };

  # ─── NIXOS MODULE ──────────────────────────────────────────────────────────
  flake.nixosModules.nix-settings = {
    config,
    options,
    lib,
    ...
  }: {
    nix = {
      settings =
        commonSettings
        // {
          trusted-users = ["root" "@wheel"];
        };
      registry = commonRegistry;

      extraOptions = lib.mkIf (options ? sops && config.sops.secrets ? github_token) ''
        !include ${config.sops.templates."nix-access-tokens.conf".path}
      '';

      # Optimize build scheduling for desktop responsiveness
      daemonCPUSchedPolicy = "batch";
      # daemonIOSchedClass = "best-effort";
      # daemonIOSchedPriority = 7;

      # Nix GC
      /*
      gc = {
        automatic = true;
        #persistent = false;
        dates = "daily";
        options = "--delete-older-than 7d";
        #randomizedDelaySec = "30min";
      };
      */
    };

    sops.templates."nix-access-tokens.conf" = lib.mkIf (options ? sops && config.sops.secrets ? github_token) {
      mode = "0444";
      content = ''
        extra-access-tokens = github.com=${config.sops.placeholder.github_token}
      '';
    };

    # Set Nix daemon build priority to nice 19 via systemd
    systemd.services.nix-daemon.serviceConfig.Nice = 19;
  };

  # ─── HOME MANAGER MODULE ───────────────────────────────────────────────────
  flake.homeModules.common.nix-settings = {
    pkgs,
    lib,
    ...
  }: {
    nix = {
      package = lib.mkDefault pkgs.nix;
      nixPath = ["nixpkgs=${pkgs.path}"];
      settings = commonSettings;
      registry = commonRegistry;

      # Commented out: Access tokens are handled declaratively at the NixOS system level
      /*
      extraOptions = lib.mkIf (options ? sops && config.sops.secrets ? github_token) ''
        !include ${config.sops.templates."nix-access-tokens.conf".path}
      '';
      */
    };

    # Commented out: Access tokens are handled declaratively at the NixOS system level
    /*
    sops.templates."nix-access-tokens.conf" = lib.mkIf (options ? sops && config.sops.secrets ? github_token) {
      content = ''
        extra-access-tokens = github.com=${config.sops.placeholder.github_token}
      '';
    };
    */
  };
}

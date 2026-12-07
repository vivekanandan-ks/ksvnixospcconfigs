{self, ...}: {
  perSystem = {pkgs, ...}: let
    inherit (pkgs) lib;
    pname = "scruple";
    version = "0.0.4";

    src = pkgs.fetchFromGitHub {
      owner = "scruple-money";
      repo = "scruple";
      tag = "v${version}";
      hash = "sha256-NYdjCVkT0CoR08vcFp+J9Xs3K5fRWeOPbjvnPpVgVzY=";
    };

    # dlopen'd by eframe/winit/glutin at runtime; kept out of LD_LIBRARY_PATH
    # so spawned xdg-open children keep clean host library resolution.
    guiRuntimeLibs = [
      pkgs.libglvnd
      pkgs.libx11
      pkgs.libxcb
      pkgs.libxcursor
      pkgs.libxi
      pkgs.libxkbcommon
      pkgs.libxrandr
      pkgs.vulkan-loader
      pkgs.wayland
    ];

    desktopItem = pkgs.makeDesktopItem {
      name = "scruple";
      desktopName = "Scruple";
      comment = "Privacy-first peer-to-peer digital cash";
      exec = "scruple-gui";
      icon = "scruple";
      categories = ["Finance" "Network"];
    };
  in {
    packages.scruple = pkgs.rustPlatform.buildRustPackage {
      inherit pname version src;

      cargoLock.lockFile = "${src}/Cargo.lock";

      # GUI-only build; switch to ["--workspace"] if CLI binaries are wanted later.
      cargoBuildFlags = ["-p" "scruple-gui"];

      nativeBuildInputs = [
        pkgs.cmake
        pkgs.copyDesktopItems
        pkgs.makeWrapper
        pkgs.patchelf
        pkgs.pkg-config
      ];

      # cmake is only needed by randomx-rs build.rs, not a top-level CMake project.
      dontUseCmakeConfigure = true;
      doCheck = false;

      desktopItems = [desktopItem];

      postInstall = ''
        install -Dm644 assets/scruple-icon.svg "$out/share/icons/hicolor/scalable/apps/scruple.svg"
      '';

      # Run after fixupPhase patchELF so --shrink-rpath does not strip dlopen libs.
      postFixup = ''
        patchelf --add-rpath "${lib.makeLibraryPath guiRuntimeLibs}" "$out/bin/scruple-gui"
        wrapProgram "$out/bin/scruple-gui" \
          --prefix PATH : "${lib.makeBinPath [pkgs.xdg-utils]}"
      '';

      meta = {
        description = "Privacy-first peer-to-peer digital cash GUI wallet and RandomX miner";
        homepage = "https://github.com/scruple-money/scruple";
        license = lib.licenses.mit;
        mainProgram = "scruple-gui";
        platforms = lib.platforms.linux;
      };
    };
  };

  flake.homeModules.nonDroid.scruple = {pkgs, ...}: {
    home.packages = [
      self.packages.${pkgs.stdenv.hostPlatform.system}.scruple
    ];
  };
}

_: {
  flake.homeModules.nonDroid.dms-plugin-abyss = {pkgs, ...}: {
    programs.dank-material-shell.plugins.abyss = {
      # Vendored from deleted github:lung595/Abyss@c35e0516 (v0.5.2, MIT).
      src = ./dms-abyss;
      enable = true;
    };

    dmsExtraPackages = [
      pkgs.netbird
      pkgs.openssh
      pkgs.zenity
      pkgs.wl-clipboard
      pkgs.iproute2
    ];

    dms.extraRightWidgets = [
      "abyss"
    ];

    dms.extraControlCenterWidgets = [
      {
        col = 4;
        enabled = true;
        h = 1;
        id = "plugin_abyss";
        row = 6;
        w = 4;
      }
    ];
  };
}

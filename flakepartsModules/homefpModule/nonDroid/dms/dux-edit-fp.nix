{inputs, ...}: {
  flake-file.inputs = {
    dux-edit.url = "github:duxlabs-dev/dux-edit";
  };

  flake.homeModules.nonDroid.dux-edit = {
    imports = [
      inputs.dux-edit.homeModules.dux-edit
    ];

    programs.dux-edit.enable = true;
  };
}

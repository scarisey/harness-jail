{
  inputs,
  pkgs,
  ...
}: {
  imports = [
    inputs.harness-flake.devenvModules.harness-jail
  ];
  # Listed for the outer devenv shell; the sandbox gets the package from
  # services.harness-jail.package.
  packages = with pkgs; [
    opencode
  ];
  services.harness-jail = {
    enable = true;
    package = pkgs.opencode;
    command = "opencode";
    enableNetwork = true;
    networkFilter = {
      patterns = ["*"];
      logFile = "/home/sylvain/harness-jail.log";
    };
    clearEnv = true;
    homeDir = ./.home;
  };
}

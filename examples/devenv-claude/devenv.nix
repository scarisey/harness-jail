{
  inputs,
  pkgs,
  ...
}: {
  imports = [
    inputs.harness-jail.devenvModules.harness-jail
  ];
  # Listed for the outer devenv shell; the sandbox gets the package from
  # services.harness-jail.package.
  packages = with pkgs; [
    claude-code
  ];
  services.harness-jail = {
    enable = true;
    package = pkgs.claude-code;
    command = "claude";
    enableNetwork = true;
    clearEnv = true;
    homeDir = ./.home;
  };
}

{
  config,
  lib,
  pkgs,
  ...
}: let
  optionsModule = import ./options.nix {inherit config lib pkgs;};
  defaultsModule = import ./defaults.nix {inherit lib pkgs;};
  sandbox = import ./sandbox.nix {inherit lib pkgs;};
  cfg = config.services.harness-jail;

  effectiveCfg = defaultsModule.withDevenvRuntime cfg;

  bwrapCommand = sandbox.mkBwrapCommand {
    cfg = effectiveCfg;
    extraReadWritePaths = [config.devenv.root];
  };
in {
  options = optionsModule;

  config = lib.mkIf cfg.enable {
    # nix and devenv are also injected into the sandbox PATH by effectiveCfg.
    # Listing them here keeps them available in the outer devenv shell too.
    packages = [pkgs.bubblewrap pkgs.nix pkgs.devenv];

    scripts.${cfg.wrapperName}.exec = ''exec ${bwrapCommand} "$@"'';
  };
}

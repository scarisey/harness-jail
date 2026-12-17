{
  config,
  lib,
  pkgs,
  ...
}: let
  optionsModule = import ./options.nix {inherit config lib pkgs;};
  sandbox = import ./sandbox.nix {inherit lib pkgs;};
  cfg = config.services.harness-jail;

  effectiveCfg =
    cfg
    // {
      extraPackages = lib.unique (cfg.extraPackages ++ [pkgs.nix pkgs.devenv]);
      environment =
        cfg.environment
        // {
          NIX_REMOTE = cfg.environment.NIX_REMOTE or "daemon";
          NIX_CONFIG = cfg.environment.NIX_CONFIG or "experimental-features = nix-command flakes";
        };
    };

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

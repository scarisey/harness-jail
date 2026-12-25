{
  lib,
  pkgs,
}: let
  # Shared defaults for the module, the devenv wiring and the development
  # shell. Keep option defaults here so they do not drift between consumers.
  defaults = {
    wrapperName = "harness";
    extraPackages = with pkgs; [
      bashNonInteractive
      coreutils
      gnugrep
      gnused
      gawk
      findutils
      diffutils
      gnutar
      gzip
      which
      git
      curl
      ripgrep
    ];
    args = [];
    enableNetwork = false;
    networkFilter = {
      patterns = [];
      connectPorts = [443];
      noProxy = ["localhost" "127.0.0.1" "::1"];
      logFile = null;
      logMaxBytes = 1048576;
      logMaxFiles = 5;
    };
    readOnlyPaths = [];
    readWritePaths = [];
    clearEnv = true;
    mountNixConf = true;
    environment = {};
    environmentFile = null;
  };
in {
  inherit defaults;

  # Defaults added by the devenv module on top of the shared configuration.
  withDevenvRuntime = cfg:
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
}

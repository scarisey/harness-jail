{pkgs, ...}: let
  sandbox = import ./modules/harness/sandbox.nix {
    inherit (pkgs) lib;
    inherit pkgs;
  };

  harnessCfg = {
    wrapperName = "harness";
    package = pkgs.opencode;
    command = "opencode";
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
      nix
      devenv
    ];
    args = ["--standalone"];
    enableNetwork = true;
    networkFilter = {
      patterns = [];
      connectPorts = [443];
      noProxy = ["localhost" "127.0.0.1" "::1"];
    };
    readOnlyPaths = [];
    readWritePaths = [];
    clearEnv = true;
    mountNixConf = true;
    environment = {
      NIX_REMOTE = "daemon";
      NIX_CONFIG = "experimental-features = nix-command flakes";
    };
    environmentFile = null;
    homeDir = ".home/";
  };

  bwrapCommand = sandbox.mkBwrapCommand {cfg = harnessCfg;};
in
  {
    updateShell = pkgs.mkShell {
      packages = [
        pkgs.curl
        pkgs.jq
        pkgs.nix
        pkgs.nodejs_latest
        pkgs.python3
        pkgs.uv
      ];
      shellHook = ''
        echo "Launch update commands here."
        find . -name 'update.sh' -print
      '';
      NIX_SHELL_PRESERVE_ENVIRONMENT = ["HOME"];
    };
  }
  // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
    default = pkgs.mkShell {
      packages = [
        pkgs.alejandra
        pkgs.bubblewrap
        pkgs.copier
        pkgs.curl
        pkgs.devenv
        pkgs.git
        pkgs.jq
        pkgs.nix
        pkgs.opencode
        (pkgs.writeShellScriptBin "harness" ''
          export HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS="''${HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS:-$PWD}"
          exec ${bwrapCommand} "$@"
        '')
      ];

      shellHook = ''
        export HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS="$PWD"
        echo "harness-jail dev shell: run 'harness' to start opencode in the sandbox."
      '';
    };
  }

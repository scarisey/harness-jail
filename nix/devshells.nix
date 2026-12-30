{pkgs, ...}: let
  defaultsModule = import ./modules/harness/defaults.nix {
    inherit (pkgs) lib;
    inherit pkgs;
  };
  sandbox = import ./modules/harness/sandbox.nix {
    inherit (pkgs) lib;
    inherit pkgs;
  };

  harnessCfg = defaultsModule.withDevenvRuntime (defaultsModule.defaults
    // {
      package = pkgs.opencode;
      command = "opencode";
      args = ["--standalone"];
      enableNetwork = true;
      homeDir = ".home/";
    });

  bwrapCommand = sandbox.mkBwrapCommand {
    cfg = harnessCfg;
    allowRuntimeReadWritePaths = true;
  };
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
        pkgs.openspec
        (pkgs.python3.withPackages (ps: [ps.mkdocs ps.mkdocs-material]))
        (pkgs.writeShellScriptBin "harness" ''
          HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS="$PWD" exec ${bwrapCommand} "$@"
        '')
      ];

      shellHook = ''
        echo "harness-jail dev shell: run 'harness' to start opencode in the sandbox."
      '';
    };
  }

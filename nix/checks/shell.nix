{pkgs, ...}: let
  sandbox = import ../modules/harness/sandbox.nix {
    inherit (pkgs) lib pkgs;
  };
  networkFilter = import ../modules/harness/network-filter.nix {
    inherit (pkgs) lib pkgs;
  };

  shellCfg = {
    wrapperName = "harness";
    package = pkgs.hello;
    command = "hello";
    extraPackages = [];
    args = [];
    enableNetwork = true;
    networkFilter = {
      patterns = ["example.com"];
      connectPorts = [443];
      noProxy = [];
      logFile = "/tmp/harness-jail-shell-check.log";
      logMaxFiles = 2;
    };
    readOnlyPaths = [];
    readWritePaths = [];
    clearEnv = true;
    mountNixConf = true;
    environment = {};
    environmentFile = null;
    homeDir = "/tmp/harness-home";
  };
  filterImpl = networkFilter.mk {cfg = shellCfg;};
  plan = sandbox.mkBwrapPlan {
    cfg = shellCfg;
    allowRuntimeReadWritePaths = true;
  };
in {
  harness-jail-shell-syntax =
    pkgs.runCommand "harness-jail-shell-syntax" {
      nativeBuildInputs = [pkgs.shellcheck];
    } ''
      shellcheck --shell=bash ${filterImpl.proxyHost}/bin/harness-jail-proxy-host
      shellcheck --shell=bash ${filterImpl.relayScript}
      shellcheck --shell=bash ${plan.innerScript}
      ! grep -Eq '@[A-Z0-9_]+@' \
        ${filterImpl.proxyHost}/bin/harness-jail-proxy-host \
        ${filterImpl.relayScript} \
        ${plan.innerScript}
      touch $out
    '';
}

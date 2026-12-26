{pkgs, ...}: let
  fastChecks = import ./checks {inherit pkgs;};
in
  pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux (fastChecks
    // {
      harness-jail-integration = import ./tests/integration.nix {inherit pkgs;};
      harness-jail-fast-checks = pkgs.linkFarm "harness-jail-fast-checks" (
        map (name: {
          inherit name;
          path = fastChecks.${name};
        })
        (builtins.attrNames fastChecks)
      );
    })

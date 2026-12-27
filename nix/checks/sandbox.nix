{pkgs, ...}: let
  sandbox = import ../modules/harness/sandbox.nix {
    inherit (pkgs) lib pkgs;
  };

  runtimeCfg = {
    wrapperName = "harness";
    package = pkgs.hello;
    command = "hello";
    extraPackages = [];
    args = [];
    enableNetwork = false;
    networkFilter = {
      patterns = [];
      connectPorts = [443];
      noProxy = ["localhost" "127.0.0.1" "::1"];
      logFile = null;
      logMaxFiles = 5;
    };
    readOnlyPaths = [];
    readWritePaths = [];
    clearEnv = true;
    mountNixConf = true;
    environment = {};
    environmentFile = null;
    homeDir = "/tmp/harness-home";
  };
  runtimeBwrapEnabled = sandbox.mkBwrapCommand {
    cfg = runtimeCfg;
    allowRuntimeReadWritePaths = true;
  };
  runtimeBwrapDefault = sandbox.mkBwrapCommand {cfg = runtimeCfg;};
  logMaskCfg =
    runtimeCfg
    // {
      enableNetwork = true;
      networkFilter =
        runtimeCfg.networkFilter
        // {
          patterns = ["example.com"];
          logFile = "/tmp/project/.harness/audit.log";
          logMaxFiles = 2;
        };
      readWritePaths = ["/tmp/project"];
    };
  logOutsideCfg =
    logMaskCfg
    // {
      networkFilter =
        logMaskCfg.networkFilter
        // {
          logFile = "/var/log/harness-jail/audit.log";
        };
    };
  logMaskBwrap = sandbox.mkBwrapCommand {cfg = logMaskCfg;};
  logOutsideBwrap = sandbox.mkBwrapCommand {cfg = logOutsideCfg;};
  runtimeLogMaskCfg = logMaskCfg // {readWritePaths = [];};
  runtimeLogMaskBwrap = sandbox.mkBwrapCommand {
    cfg = runtimeLogMaskCfg;
    allowRuntimeReadWritePaths = true;
  };
in {
  harness-network-filter-audit-log-mask = pkgs.runCommand "harness-network-filter-audit-log-mask" {} ''
    mask_inner=$(grep -oE '/nix/store/[^ ]+bwrap-harness-inner' ${logMaskBwrap} | head -n 1)
    outside_inner=$(grep -oE '/nix/store/[^ ]+bwrap-harness-inner' ${logOutsideBwrap} | head -n 1)
    runtime_inner=$(grep -oE '/nix/store/[^ ]+bwrap-harness-inner' ${runtimeLogMaskBwrap} | head -n 1)
    test -n "$mask_inner"
    test -n "$outside_inner"
    test -n "$runtime_inner"
    for suffix in "" .0 .1; do
      grep -Fq -- "--ro-bind ${pkgs.emptyFile} /tmp/project/.harness/audit.log$suffix" "$mask_inner"
    done
    ! grep -Fq -- '--ro-bind ${pkgs.emptyFile} /var/log/harness-jail/audit.log' "$outside_inner"
    # Runtime masking must be computed in the inner script for active and
    # future rotation paths.
    grep -Fq 'runtime_mask_empty=' "$runtime_inner"
    for suffix in "" .0 .1; do
      grep -Fq "/tmp/project/.harness/audit.log$suffix" "$runtime_inner"
    done
    touch $out
  '';
  harness-network-filter-runtime-mask = pkgs.runCommand "harness-network-filter-runtime-mask" {} ''
    inner=$(grep -oE '/nix/store/[^ ]+bwrap-harness-inner' ${runtimeLogMaskBwrap} | head -n 1)
    test -n "$inner"
    grep -Fq 'runtime_rw_array' "$inner"
    grep -Fq 'runtime_mask_empty=' "$inner"
    grep -Fq 'runtime_root' "$inner"
    touch $out
  '';
  harness-terminal-and-env = pkgs.runCommand "harness-terminal-and-env" {} ''
    inner=$(grep -oE '/nix/store/[^ ]+bwrap-harness-inner' ${runtimeBwrapDefault} | head -n 1)
    test -n "$inner"
    # Interactive commands keep the caller's terminal session; only
    # non-interactive runs get a detached session.
    ! grep -Fq -- '--new-session --dev' "$inner"
    grep -Fq 'if [ ! -t 0 ] || [ ! -t 1 ]; then' "$inner"
    grep -Fq 'bwrap_args+=(--new-session)' "$inner"
    # Terminal metadata survives env -i and is seeded before environmentFile.
    grep -Fq 'printenv TERM' ${runtimeBwrapDefault}
    grep -Fq 'printenv COLORTERM' ${runtimeBwrapDefault}
    grep -Fq 'HARNESS_JAIL_HOST_TERM="$harness_host_term"' ${runtimeBwrapDefault}
    grep -Fq 'HARNESS_JAIL_HOST_COLORTERM="$harness_host_colorterm"' ${runtimeBwrapDefault}
    grep -Fq 'export TERM="$HARNESS_JAIL_HOST_TERM"' "$inner"
    grep -Fq 'export COLORTERM="$HARNESS_JAIL_HOST_COLORTERM"' "$inner"
    touch $out
  '';
  harness-runtime-read-write-paths = pkgs.runCommand "harness-runtime-read-write-paths" {} ''
    # Only opt-in wrappers receive the runtime read-write path variable and
    # emit the mount loop. Default wrappers ignore an inherited value.
    grep -q 'HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS' ${runtimeBwrapEnabled}
    ! grep -q 'HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS' ${runtimeBwrapDefault}
    enabled_inner=$(grep -oE '/nix/store/[^ ]+bwrap-harness-inner' ${runtimeBwrapEnabled} | head -n 1)
    default_inner=$(grep -oE '/nix/store/[^ ]+bwrap-harness-inner' ${runtimeBwrapDefault} | head -n 1)
    test -n "$enabled_inner"
    test -n "$default_inner"
    grep -q 'runtime_rw_paths' "$enabled_inner"
    ! grep -q 'runtime_rw_paths' "$default_inner"
    grep -q 'unset HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS' "$enabled_inner"
    grep -q 'unset HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS' "$default_inner"
    touch $out
  '';
}

{
  lib,
  pkgs,
}: let
  inherit (lib) escapeShellArg optionalString;

  patternsLib = import ./network-filter/patterns.nix {inherit lib;};
  configLib = import ./network-filter/config.nix {inherit lib;};
  squidConfigLib = import ./network-filter/squid-config.nix {inherit lib;};
  scripts = import ./scripts {inherit lib pkgs;};
  # Filtering flow:
  #   sandboxed client -> 127.0.0.1:<dynamic port> (in-sandbox socat relay)
  #     -> /run/harness-jail/proxy.sock (read-only bind mount)
  #     -> host socat bridge -> Squid on a private 127/8 address and port
  #     -> host network, filtered by the configured hostname allowlist.
  #
  # The sandbox keeps its isolated network namespace; the bind-mounted Unix
  # socket is the only path out.
in {
  mk = {cfg}: let
    resolved = configLib.resolve {inherit cfg;};
    proxyHostBin = "${scripts.proxyHost}/bin/harness-jail-proxy-host";

    filterFile = pkgs.writeText "harness-jail-network-filter" (patternsLib.renderRegexFile resolved.patterns);

    squidTemplate = pkgs.writeText "harness-jail-squid-conf-template" (
      squidConfigLib.renderSquidConfig {
        inherit resolved filterFile;
      }
    );

    hostSetup = optionalString resolved.enabled ''
      ${optionalString resolved.loggingEnabled ''
        ${proxyHostBin} preflight \
          --log-file ${escapeShellArg resolved.audit.logFile} \
          --max-files ${toString resolved.audit.maxFiles}
      ''}
      proxy_base="''${XDG_RUNTIME_DIR:-/tmp}"
      if [ ! -d "$proxy_base" ] || [ ! -w "$proxy_base" ]; then
        proxy_base=/tmp
      fi
      HARNESS_JAIL_PROXY_DIR="$(${pkgs.coreutils}/bin/mktemp -d "$proxy_base/harness-jail-proxy.XXXXXX")"

      if ! HARNESS_JAIL_PROXY_PORT="$(${proxyHostBin} start \
        --state-dir "$HARNESS_JAIL_PROXY_DIR" \
        --config-template ${squidTemplate})"; then
        echo "harness-jail: failed to start the network filter proxy" >&2
        ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/cache.log" >&2 || true
        ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/squid.log" >&2 || true
        ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/bridge.log" >&2 || true
        exit 1
      fi

      ${optionalString resolved.loggingEnabled ''
        if ! ${proxyHostBin} rotate \
          --state-dir "$HARNESS_JAIL_PROXY_DIR" \
          --log-file ${escapeShellArg resolved.audit.logFile} \
          --max-files ${toString resolved.audit.maxFiles}; then
          exit 1
        fi
      ''}
      HARNESS_JAIL_PROXY_PID="$(${proxyHostBin} pid --state-dir "$HARNESS_JAIL_PROXY_DIR")"
    '';

    cleanupDefinition = optionalString resolved.enabled ''
      proxy_cleanup() {
        status=$?
        trap - EXIT INT TERM
        cleanup_failed=0
        if [ -n "''${HARNESS_JAIL_PROXY_DIR:-}" ]; then
          if ! ${proxyHostBin} stop --state-dir "$HARNESS_JAIL_PROXY_DIR" ${optionalString resolved.loggingEnabled "--graceful"}; then
            cleanup_failed=1
          fi
          ${pkgs.coreutils}/bin/rm -rf "$HARNESS_JAIL_PROXY_DIR" || cleanup_failed=1
        fi
        if [ "$status" -eq 0 ] && [ "$cleanup_failed" -ne 0 ]; then
          status=1
        fi
        exit "$status"
      }
    '';
  in {
    inherit
      resolved
      filterFile
      squidTemplate
      hostSetup
      cleanupDefinition
      ;
    inherit (scripts) proxyHost proxyRelay;
    inherit (resolved) enabled loggingEnabled logPaths noProxyEnv proxyEnvNames;
    relayScript = scripts.proxyRelay;
  };
}

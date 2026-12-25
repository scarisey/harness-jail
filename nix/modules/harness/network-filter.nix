{
  lib,
  pkgs,
}: let
  inherit
    (lib)
    any
    concatMapStringsSep
    concatStringsSep
    elem
    genList
    makeBinPath
    optionalString
    stringToCharacters
    stringLength
    unique
    ;

  # Filtering flow:
  #   sandboxed client -> 127.0.0.1:<dynamic port> (in-sandbox socat relay)
  #     -> /run/harness-jail/proxy.sock (read-only bind mount)
  #     -> host socat bridge -> tinyproxy on a private 127/8 address and port
  #     -> host network, filtered by the hostname allowlist.
  #
  # The sandbox keeps its isolated network namespace; the bind-mounted Unix
  # socket is the only path out.
  #
  # Patterns are passed to tinyproxy verbatim and matched with libc
  # fnmatch(3) (FilterType fnmatch): `*`, `?`, `[abc]`, and `[!abc]`, against
  # the whole hostname. fnmatch is case-sensitive, so patterns should be
  # lowercase. A malformed pattern simply never matches, and FilterDefaultDeny
  # keeps that fail-closed.

  # tinyproxy reads filter lines into a fixed buffer, so an overlong pattern
  # would be silently truncated. Hostnames are at most 253 bytes; globs do not
  # need more than 255.
  maxPatternLength = 255;

  isPatternChar = c:
    (c >= "a" && c <= "z")
    || (c >= "A" && c <= "Z")
    || (c >= "0" && c <= "9")
    || elem c ["-" "." "_" "*" "?" "[" "]" "!"];

  validatePattern = pattern:
    if pattern == ""
    then throw "services.harness-jail.networkFilter.patterns must not contain empty strings"
    else if stringLength pattern > maxPatternLength
    then throw "services.harness-jail.networkFilter.patterns entry '${pattern}' exceeds ${toString maxPatternLength} bytes"
    else if any (c: !(isPatternChar c)) (stringToCharacters pattern)
    then throw "services.harness-jail.networkFilter.patterns entry '${pattern}' contains characters outside A-Za-z0-9._-*?[]! (use punycode for internationalized names)"
    else pattern;

  validateNoProxyEntry = entry:
    if entry == ""
    then throw "services.harness-jail.networkFilter.noProxy must not contain empty strings"
    else if any (c: elem c ["," " " "\t" "\n" "\r" "\v" "\f"]) (stringToCharacters entry)
    then throw "services.harness-jail.networkFilter.noProxy entry '${entry}' contains a comma or whitespace"
    else entry;

  validateLogFile = path:
    if path == "" || path == "/" || builtins.substring 0 1 path != "/"
    then throw "services.harness-jail.networkFilter.logFile must be an absolute file path"
    else path;

  validateLogMaxBytes = bytes:
    if !(builtins.isInt bytes) || bytes <= 0
    then throw "services.harness-jail.networkFilter.logMaxBytes must be a positive integer"
    else bytes;

  validateLogMaxFiles = files:
    if !(builtins.isInt files) || files < 0
    then throw "services.harness-jail.networkFilter.logMaxFiles must be a non-negative integer"
    else files;
in {
  mk = {cfg}: let
    connectPorts = unique cfg.networkFilter.connectPorts;
    rawLogFile = cfg.networkFilter.logFile or null;
    rawLogMaxBytes = cfg.networkFilter.logMaxBytes or 1048576;
    rawLogMaxFiles = cfg.networkFilter.logMaxFiles or 5;
    loggingEnabled = rawLogFile != null;

    enabled =
      if loggingEnabled && cfg.networkFilter.patterns == []
      then throw "services.harness-jail.networkFilter.logFile requires non-empty networkFilter.patterns"
      else if cfg.networkFilter.patterns != [] && !cfg.enableNetwork
      then throw "services.harness-jail.networkFilter.patterns requires services.harness-jail.enableNetwork = true"
      else if cfg.networkFilter.patterns != [] && connectPorts == []
      then throw "services.harness-jail.networkFilter.connectPorts must not be empty: tinyproxy treats an empty list as allowing every CONNECT port"
      else cfg.networkFilter.patterns != [];

    patterns = map validatePattern cfg.networkFilter.patterns;
    logFile =
      if loggingEnabled
      then validateLogFile rawLogFile
      else null;
    logMaxBytes =
      if loggingEnabled
      then validateLogMaxBytes rawLogMaxBytes
      else rawLogMaxBytes;
    logMaxFiles =
      if loggingEnabled
      then validateLogMaxFiles rawLogMaxFiles
      else rawLogMaxFiles;
    logPaths =
      if loggingEnabled
      then [logFile] ++ genList (index: "${logFile}.${toString (index + 1)}") logMaxFiles
      else [];
    auditConfig =
      if loggingEnabled
      then
        pkgs.writeText "harness-jail-audit-config" (builtins.toJSON {
          inherit
            logFile
            patterns
            connectPorts
            ;
          maxBytes = logMaxBytes;
          maxFiles = logMaxFiles;
        })
      else null;
    logHelper =
      if loggingEnabled
      then
        pkgs.writeScript "harness-jail-audit-log" ''
          #!${pkgs.python3}/bin/python3
          ${builtins.readFile ./audit-log.py}
        ''
      else null;
    noProxy =
      if enabled
      then map validateNoProxyEntry cfg.networkFilter.noProxy
      else cfg.networkFilter.noProxy;

    filterFile =
      pkgs.writeText "harness-jail-network-filter"
      (concatStringsSep "\n" patterns
        + optionalString enabled "\n");

    # NO_PROXY is static. The proxy URLs are built at runtime once a free port
    # has been selected; keeping them out of the Nix string avoids baking a
    # fixed local port into the sandbox.
    noProxyEnv = {
      NO_PROXY = concatStringsSep "," noProxy;
      no_proxy = concatStringsSep "," noProxy;
    };
    proxyEnvNames = [
      "HTTP_PROXY"
      "HTTPS_PROXY"
      "ALL_PROXY"
      "http_proxy"
      "https_proxy"
      "all_proxy"
    ];

    logFileLine = optionalString (!loggingEnabled) ''
      LogFile "$HARNESS_JAIL_PROXY_DIR/tinyproxy.log"
    '';
    tinyproxyOutputRedirection =
      if loggingEnabled
      then ''>"$HARNESS_JAIL_PROXY_DIR/tinyproxy.fifo" 2>>"$HARNESS_JAIL_PROXY_DIR/tinyproxy.log"''
      else ''>>"$HARNESS_JAIL_PROXY_DIR/tinyproxy.log" 2>&1'';

    # Starts a private tinyproxy in the host network namespace and exposes it
    # through a Unix socket. The sandbox cannot reach the host network
    # directly; it can only reach the bind-mounted socket.
    hostSetup = optionalString enabled ''
      proxy_base="''${XDG_RUNTIME_DIR:-/tmp}"
      if [ ! -d "$proxy_base" ] || [ ! -w "$proxy_base" ]; then
        proxy_base=/tmp
      fi
      ${optionalString loggingEnabled ''
        # Validate and prepare the audit log before starting the sandbox.
        # A preflight failure aborts the wrapper while the EXIT trap still
        # removes any temporary proxy state.
        ${logHelper} --preflight --config ${auditConfig}
      ''}
      HARNESS_JAIL_PROXY_DIR="$(${pkgs.coreutils}/bin/mktemp -d "$proxy_base/harness-jail-proxy.XXXXXX")"

      proxy_ready=0
      for attempt in {1..10}; do
        proxy_ready=0
        HARNESS_JAIL_PROXY_ADDR="127.$((RANDOM % 254 + 1)).$((RANDOM % 254 + 1)).$((RANDOM % 254 + 2))"
        HARNESS_JAIL_PROXY_PORT="$((20000 + RANDOM % 40000))"

        ${pkgs.coreutils}/bin/rm -f \
          "$HARNESS_JAIL_PROXY_DIR/proxy.sock" \
          "$HARNESS_JAIL_PROXY_DIR/tinyproxy.pid"

        ${pkgs.coreutils}/bin/cat >"$HARNESS_JAIL_PROXY_DIR/tinyproxy.conf" <<EOF
      Port $HARNESS_JAIL_PROXY_PORT
      Listen $HARNESS_JAIL_PROXY_ADDR
      ${concatMapStringsSep "\n      " (port: "ConnectPort ${toString port}") connectPorts}
      Timeout 3600
      MaxClients 100
      Allow 127.0.0.1
      ${logFileLine}      PidFile "$HARNESS_JAIL_PROXY_DIR/tinyproxy.pid"
      # When audit logging is enabled, Info includes request lines; the
      # helper drops internal noise and rotates the persistent JSON Lines log.
      # Otherwise Warning keeps startup and real errors while dropping
      # per-request denials.
      LogLevel ${
        if loggingEnabled
        then "Info"
        else "Warning"
      }
      DisableViaHeader Yes
      Filter "${filterFile}"
      FilterType fnmatch
      FilterURLs Off
      FilterDefaultDeny Yes
      EOF

        ${optionalString loggingEnabled ''
        # Stream tinyproxy's log through the audit helper instead of
        # letting an unbounded temporary log accumulate.
        ${pkgs.coreutils}/bin/rm -f "$HARNESS_JAIL_PROXY_DIR/tinyproxy.fifo"
        ${pkgs.coreutils}/bin/mkfifo -m 0600 "$HARNESS_JAIL_PROXY_DIR/tinyproxy.fifo"
        ${pkgs.util-linux}/bin/setsid ${pkgs.coreutils}/bin/env -i \
          PATH=${makeBinPath [pkgs.coreutils]} \
          TMPDIR="$HARNESS_JAIL_PROXY_DIR" \
          ${logHelper} --config ${auditConfig} \
          <"$HARNESS_JAIL_PROXY_DIR/tinyproxy.fifo" \
          >>"$HARNESS_JAIL_PROXY_DIR/audit-helper.log" 2>&1 &
        HARNESS_JAIL_LOG_HELPER_PID=$!
      ''}

        ${pkgs.util-linux}/bin/setsid ${pkgs.coreutils}/bin/env -i \
          PATH=${makeBinPath [pkgs.coreutils pkgs.tinyproxy pkgs.socat]} \
          TMPDIR="$HARNESS_JAIL_PROXY_DIR" \
          ${pkgs.tinyproxy}/bin/tinyproxy -d -c "$HARNESS_JAIL_PROXY_DIR/tinyproxy.conf" \
          ${tinyproxyOutputRedirection} &
        HARNESS_JAIL_PROXY_PID=$!

        ${pkgs.util-linux}/bin/setsid ${pkgs.coreutils}/bin/env -i \
          PATH=${makeBinPath [pkgs.coreutils pkgs.socat]} \
          TMPDIR="$HARNESS_JAIL_PROXY_DIR" \
          ${pkgs.socat}/bin/socat \
          UNIX-LISTEN:"$HARNESS_JAIL_PROXY_DIR/proxy.sock",fork,mode=0600 \
          TCP:"$HARNESS_JAIL_PROXY_ADDR:$HARNESS_JAIL_PROXY_PORT" \
          </dev/null >>"$HARNESS_JAIL_PROXY_DIR/bridge.log" 2>&1 &
        HARNESS_JAIL_PROXY_BRIDGE_PID=$!

        # Readiness checks must exercise the whole path (Unix socket -> bridge ->
        # tinyproxy), not just a listening socket: a bind mount or bridge that is
        # broken would otherwise pass startup and fail later with a generic
        # connection error. A request to a reserved name is expected to be denied,
        # but any HTTP response proves tinyproxy handled it end to end.
        readiness_host=harness-jail-readiness.invalid
        for probe in {1..100}; do
          if [ -S "$HARNESS_JAIL_PROXY_DIR/proxy.sock" ]; then
            response=$(
              ${pkgs.coreutils}/bin/printf \
                'GET http://%s/ HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n' \
                "$readiness_host" "$readiness_host" \
                | ${pkgs.coreutils}/bin/timeout 1 \
                  ${pkgs.socat}/bin/socat - UNIX-CONNECT:"$HARNESS_JAIL_PROXY_DIR/proxy.sock" \
                  2>/dev/null || true
            )
            case "$response" in
              *"HTTP/1."*)
                proxy_ready=1
                break
                ;;
            esac
          fi
          if ! kill -0 "$HARNESS_JAIL_PROXY_PID" 2>/dev/null; then
            break
          fi
          if ! kill -0 "$HARNESS_JAIL_PROXY_BRIDGE_PID" 2>/dev/null; then
            break
          fi
          ${pkgs.coreutils}/bin/sleep 0.05
        done

        if [ "$proxy_ready" = 1 ]; then
          ${optionalString loggingEnabled ''
        if ! ${pkgs.coreutils}/bin/kill -0 "$HARNESS_JAIL_LOG_HELPER_PID" 2>/dev/null; then
          echo "harness-jail: audit log helper failed during startup" >&2
          ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/audit-helper.log" >&2 || true
          stop_proxy_process "$HARNESS_JAIL_PROXY_BRIDGE_PID"
          stop_proxy_process "$HARNESS_JAIL_PROXY_PID"
          stop_log_helper
          exit 1
        fi
      ''}
          break
        fi

        # A random port on the private loopback address can still collide with
        # an existing listener. Stop the partial attempt and pick a new
        # address/port pair.
        stop_proxy_process "$HARNESS_JAIL_PROXY_BRIDGE_PID"
        stop_proxy_process "$HARNESS_JAIL_PROXY_PID"
        ${optionalString loggingEnabled ''
        # Closing tinyproxy writes EOF to the FIFO; let the helper drain
        # before starting another attempt.
        stop_log_helper
        ${pkgs.coreutils}/bin/rm -f "$HARNESS_JAIL_PROXY_DIR/tinyproxy.fifo"
      ''}
        unset HARNESS_JAIL_PROXY_BRIDGE_PID HARNESS_JAIL_PROXY_PID
      done

      if [ "$proxy_ready" != 1 ]; then
        echo "harness-jail: failed to start the network filter proxy" >&2
        ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/tinyproxy.log" >&2 || true
        ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/bridge.log" >&2 || true
        ${optionalString loggingEnabled ''
        ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/audit-helper.log" >&2 || true
      ''}
        exit 1
      fi
    '';

    cleanupDefinition = optionalString enabled ''
      stop_proxy_process() {
        pid="$1"
        [ -n "$pid" ] || return 0

        # The processes were started with setsid, so the PID is also the
        # process-group ID and this also reaches forked children.
        ${pkgs.coreutils}/bin/kill -TERM -- "-$pid" 2>/dev/null \
          || ${pkgs.coreutils}/bin/kill -TERM "$pid" 2>/dev/null || true
        ${pkgs.coreutils}/bin/sleep 0.2
        ${pkgs.coreutils}/bin/kill -KILL -- "-$pid" 2>/dev/null \
          || ${pkgs.coreutils}/bin/kill -KILL "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
      }

      ${optionalString loggingEnabled ''
        stop_log_helper() {
          pid="''${HARNESS_JAIL_LOG_HELPER_PID:-}"
          [ -n "$pid" ] || return 0

          # Closing tinyproxy should give the helper EOF; give it a moment to
          # drain queued lines before forcing termination.
          for i in {1..20}; do
            if ! ${pkgs.coreutils}/bin/kill -0 "$pid" 2>/dev/null; then
              break
            fi
            ${pkgs.coreutils}/bin/sleep 0.1
          done
          if ${pkgs.coreutils}/bin/kill -0 "$pid" 2>/dev/null; then
            stop_proxy_process "$pid"
          else
            wait "$pid" 2>/dev/null || true
          fi
          unset HARNESS_JAIL_LOG_HELPER_PID
        }
      ''}

      proxy_cleanup() {
        status=$?
        trap - EXIT INT TERM

        stop_proxy_process "''${HARNESS_JAIL_PROXY_BRIDGE_PID:-}"
        stop_proxy_process "''${HARNESS_JAIL_PROXY_PID:-}"
        ${optionalString loggingEnabled "stop_log_helper"}
        if [ -n "''${HARNESS_JAIL_PROXY_DIR:-}" ]; then
          ${pkgs.coreutils}/bin/rm -rf "$HARNESS_JAIL_PROXY_DIR"
        fi

        exit "$status"
      }
    '';

    # Runs inside the sandbox. It exposes a normal TCP proxy endpoint on
    # loopback and relays it over the bind-mounted Unix socket.
    #
    # This is a supervisor rather than an `exec` wrapper: the relay must not be
    # a child of the wrapped harness, otherwise a harness that calls bare
    # `wait` would block until the relay exits (which is never, for a live
    # proxy).
    relayScript = pkgs.writeShellScript "harness-jail-proxy-relay" ''
      set -eo pipefail

      proxy_port="$1"
      shift
      case "$proxy_port" in
        ""|*[!0-9]*)
          echo "harness-jail: invalid proxy relay port" >&2
          exit 2
          ;;
      esac

      ${pkgs.socat}/bin/socat \
        TCP-LISTEN:"$proxy_port",fork,bind=127.0.0.1,reuseaddr \
        UNIX-CONNECT:/run/harness-jail/proxy.sock \
        </dev/null >/dev/null 2>&1 &
      relay_pid=$!

      stop_relay() {
        ${pkgs.coreutils}/bin/kill -TERM "$relay_pid" 2>/dev/null || true
        ${pkgs.coreutils}/bin/sleep 0.2
        ${pkgs.coreutils}/bin/kill -KILL "$relay_pid" 2>/dev/null || true
        wait "$relay_pid" 2>/dev/null || true
      }

      relay_cleanup() {
        status=$?
        trap - EXIT
        stop_relay
        exit "$status"
      }
      trap relay_cleanup EXIT

      # As on the host side, verify the whole relay chain rather than just a
      # listening TCP socket. Any HTTP response from tinyproxy (normally 403 for
      # this reserved name) proves the relay reached the host proxy.
      readiness_host=harness-jail-readiness.invalid
      ready=0
      for probe in {1..100}; do
        response=$(
          ${pkgs.coreutils}/bin/printf \
            'GET http://%s/ HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n' \
            "$readiness_host" "$readiness_host" \
            | ${pkgs.coreutils}/bin/timeout 1 \
              ${pkgs.socat}/bin/socat - TCP:127.0.0.1:"$proxy_port" \
              2>/dev/null || true
        )
        case "$response" in
          *"HTTP/1."*)
            ready=1
            break
            ;;
        esac
        if ! kill -0 "$relay_pid" 2>/dev/null; then
          echo "harness-jail: proxy relay exited before becoming ready" >&2
          exit 1
        fi
        ${pkgs.coreutils}/bin/sleep 0.05
      done

      if [ "$ready" != 1 ]; then
        echo "harness-jail: proxy relay did not become ready" >&2
        exit 1
      fi

      "$@" &
      harness_pid=$!

      # Forward termination to the harness, then keep waiting until it has
      # actually exited so its exit status is preserved.
      trap 'kill -TERM "$harness_pid" 2>/dev/null || true' TERM
      trap 'kill -INT "$harness_pid" 2>/dev/null || true' INT

      status=0
      set +e
      while :; do
        wait "$harness_pid"
        status=$?
        kill -0 "$harness_pid" 2>/dev/null || break
      done
      set -e

      exit "$status"
    '';
  in {
    inherit
      auditConfig
      cleanupDefinition
      enabled
      filterFile
      hostSetup
      logHelper
      logPaths
      loggingEnabled
      noProxyEnv
      proxyEnvNames
      relayScript
      ;
  };
}

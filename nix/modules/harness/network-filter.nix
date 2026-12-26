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
  #     -> host socat bridge -> Squid on a private 127/8 address and port
  #     -> host network, filtered by the configured hostname allowlist.
  #
  # The sandbox keeps its isolated network namespace; the bind-mounted Unix
  # socket is the only path out.

  # Patterns are validated as a small fnmatch-like subset and translated to
  # anchored POSIX-style regular expressions for Squid's dstdom_regex ACL.
  # Squid normalizes destination hostnames to lowercase, so patterns should be
  # written in lowercase. Matching is otherwise anchored to the whole host.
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

  # Translate the supported fnmatch subset to a regex anchored at both ends.
  # Outside a bracket expression: * -> .*, ? -> ., . -> \., ] -> \].
  # Inside brackets: leading ! becomes ^ (negation); the rest is copied.
  # Patterns are ASCII-only after validation, so byte offsets equal characters.
  globToRegex = pattern: let
    len = stringLength pattern;
    at = index: builtins.substring index 1 pattern;
    findClose = start: index:
      if index >= len
      then null
      else if at index == "]"
      then index
      else findClose start (index + 1);
    go = index:
      if index >= len
      then ""
      else let
        c = at index;
      in
        if c == "["
        then let
          close = findClose (index + 1) (index + 1);
        in
          if close == null
          then "\\[" + go (index + 1)
          else if close == index + 1
          then "\\[\\]" + go (close + 1)
          else let
            first = at (index + 1);
            body = builtins.substring (index + 1) (close - index - 1) pattern;
            klass =
              if first == "!"
              then
                if close == index + 2
                then "\\[!\\]"
                else "[^" + builtins.substring (index + 2) (close - index - 2) pattern + "]"
              else "[" + body + "]";
          in
            klass + go (close + 1)
        else if c == "*"
        then ".*" + go (index + 1)
        else if c == "?"
        then "." + go (index + 1)
        else if c == "."
        then "\\." + go (index + 1)
        else if c == "]"
        then "\\]" + go (index + 1)
        else c + go (index + 1);
  in
    "^" + go 0 + "$";

  validateNoProxyEntry = entry:
    if entry == ""
    then throw "services.harness-jail.networkFilter.noProxy must not contain empty strings"
    else if any (c: elem c ["," " " "\t" "\n" "\r" "\v" "\f"]) (stringToCharacters entry)
    then throw "services.harness-jail.networkFilter.noProxy entry '${entry}' contains a comma or whitespace"
    else entry;

  validateLogFile = path:
    if path == "" || path == "/" || builtins.substring 0 1 path != "/"
    then throw "services.harness-jail.networkFilter.logFile must be an absolute file path"
    else if any (c: elem c [" " "\t" "\n" "\r"]) (stringToCharacters path)
    then throw "services.harness-jail.networkFilter.logFile must not contain whitespace"
    else path;

  validateLogMaxFiles = files:
    if !(builtins.isInt files) || files < 0
    then throw "services.harness-jail.networkFilter.logMaxFiles must be a non-negative integer"
    else files;
in {
  mk = {cfg}: let
    connectPorts = unique cfg.networkFilter.connectPorts;
    rawLogFile = cfg.networkFilter.logFile or null;
    rawLogMaxFiles = cfg.networkFilter.logMaxFiles or 5;
    loggingEnabled = rawLogFile != null;

    enabled =
      if loggingEnabled && cfg.networkFilter.patterns == []
      then throw "services.harness-jail.networkFilter.logFile requires non-empty networkFilter.patterns"
      else if cfg.networkFilter.patterns != [] && !cfg.enableNetwork
      then throw "services.harness-jail.networkFilter.patterns requires services.harness-jail.enableNetwork = true"
      else if cfg.networkFilter.patterns != [] && connectPorts == []
      then throw "services.harness-jail.networkFilter.connectPorts must not be empty: an empty list would allow every CONNECT port"
      else cfg.networkFilter.patterns != [];

    patterns = map validatePattern cfg.networkFilter.patterns;
    logFile =
      if loggingEnabled
      then validateLogFile rawLogFile
      else null;
    logMaxFiles =
      if loggingEnabled
      then validateLogMaxFiles rawLogMaxFiles
      else rawLogMaxFiles;
    # Squid names rotated logs .0 through .(N-1).
    logPaths =
      if loggingEnabled
      then [logFile] ++ genList (index: "${logFile}.${toString index}") logMaxFiles
      else [];
    patternsRegex = map globToRegex patterns;

    filterFile =
      pkgs.writeText "harness-jail-network-filter" (concatStringsSep "\n" patternsRegex
        + optionalString (patternsRegex != []) "\n");

    noProxy =
      if enabled
      then map validateNoProxyEntry cfg.networkFilter.noProxy
      else cfg.networkFilter.noProxy;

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

    logPreflight = optionalString loggingEnabled ''
      audit_log=${lib.escapeShellArg logFile}
      audit_max_files=${toString logMaxFiles}
      rotate_on_start=0
      case "$audit_log" in
        /*) ;;
        *)
          echo "harness-jail: audit log path must be absolute" >&2
          exit 1
          ;;
      esac
      if [ "$audit_log" = "/" ]; then
        echo "harness-jail: audit log path must not be the root directory" >&2
        exit 1
      fi
      audit_parent="$(${pkgs.coreutils}/bin/dirname "$audit_log")"
      if [ ! -d "$audit_parent" ] || [ ! -w "$audit_parent" ] || [ ! -x "$audit_parent" ]; then
        echo "harness-jail: audit log directory does not exist or is not writable: $audit_parent" >&2
        exit 1
      fi
      if [ -L "$audit_log" ] || { [ -e "$audit_log" ] && [ ! -f "$audit_log" ]; }; then
        echo "harness-jail: audit log path is not a regular file: $audit_log" >&2
        exit 1
      fi
      umask 077
      if [ ! -e "$audit_log" ]; then
        if ! : >>"$audit_log"; then
          echo "harness-jail: cannot create audit log: $audit_log" >&2
          exit 1
        fi
      fi
      if ! ${pkgs.coreutils}/bin/chmod 0600 "$audit_log"; then
        echo "harness-jail: cannot set permissions on audit log: $audit_log" >&2
        exit 1
      fi
      audit_base="$(${pkgs.coreutils}/bin/basename "$audit_log")"
      for candidate in "$audit_parent/$audit_base".[0-9]*; do
        if [ ! -e "$candidate" ] && [ ! -L "$candidate" ]; then
          continue
        fi
        suffix="''${candidate##*.}"
        case "$suffix" in
          ""|*[!0-9]*) continue ;;
        esac
        if [ -L "$candidate" ] || [ ! -f "$candidate" ]; then
          echo "harness-jail: audit log generation is not a regular file: $candidate" >&2
          exit 1
        fi
        if (( 10#$suffix >= audit_max_files )); then
          if ! ${pkgs.coreutils}/bin/rm -f -- "$candidate"; then
            echo "harness-jail: cannot remove obsolete audit log generation: $candidate" >&2
            exit 1
          fi
        else
          if ! ${pkgs.coreutils}/bin/chmod 0600 "$candidate"; then
            echo "harness-jail: cannot set permissions on audit log generation: $candidate" >&2
            exit 1
          fi
        fi
      done
      if [ "$audit_max_files" -gt 0 ] && [ -s "$audit_log" ]; then
        rotate_on_start=1
      fi
    '';

    # Starts a private Squid in the host network namespace and exposes it
    # through a Unix socket. The sandbox cannot reach the host network
    # directly; it can only reach the bind-mounted socket.
    hostSetup = optionalString enabled ''
      ${logPreflight}
      proxy_base="''${XDG_RUNTIME_DIR:-/tmp}"
      if [ ! -d "$proxy_base" ] || [ ! -w "$proxy_base" ]; then
        proxy_base=/tmp
      fi
      HARNESS_JAIL_PROXY_DIR="$(${pkgs.coreutils}/bin/mktemp -d "$proxy_base/harness-jail-proxy.XXXXXX")"

      proxy_ready=0
      for attempt in {1..10}; do
        proxy_ready=0
        HARNESS_JAIL_PROXY_ADDR="127.$((RANDOM % 254 + 1)).$((RANDOM % 254 + 1)).$((RANDOM % 254 + 2))"
        HARNESS_JAIL_PROXY_PORT="$((20000 + RANDOM % 40000))"

        ${pkgs.coreutils}/bin/rm -f \
          "$HARNESS_JAIL_PROXY_DIR/proxy.sock" \
          "$HARNESS_JAIL_PROXY_DIR/squid.pid"

        ${pkgs.coreutils}/bin/cat >"$HARNESS_JAIL_PROXY_DIR/squid.conf" <<EOF
      http_port $HARNESS_JAIL_PROXY_ADDR:$HARNESS_JAIL_PROXY_PORT
      visible_hostname harness-jail
      pid_filename $HARNESS_JAIL_PROXY_DIR/squid.pid
      cache_log $HARNESS_JAIL_PROXY_DIR/cache.log
      cache_store_log none
      coredump_dir $HARNESS_JAIL_PROXY_DIR/cache
      shutdown_lifetime 0 seconds
      cache deny all
      acl readiness dstdomain harness-jail-readiness.invalid
      acl CONNECT method CONNECT
      acl allowed_connect_ports port ${concatStringsSep " " (map toString connectPorts)}
      acl allowed_hosts dstdom_regex -n "${toString filterFile}"
      acl mark_denied_connect_port annotate_transaction decision=denied reason=connect_port_not_allowed scheme=https
      acl mark_denied_host_https annotate_transaction decision=denied reason=host_not_allowlisted scheme=https
      acl mark_allowed_https annotate_transaction decision=allowed scheme=https
      acl mark_denied_host_http annotate_transaction decision=denied reason=host_not_allowlisted scheme=http
      acl mark_allowed_http annotate_transaction decision=allowed scheme=http
      http_access deny readiness
      http_access deny CONNECT !allowed_connect_ports mark_denied_connect_port
      http_access deny CONNECT !allowed_hosts mark_denied_host_https
      http_access allow CONNECT allowed_hosts mark_allowed_https
      http_access deny !allowed_hosts mark_denied_host_http
      http_access allow allowed_hosts mark_allowed_http
      http_access deny all
      ${optionalString loggingEnabled ''
        acl has_request has request
        acl audited note decision
        logformat audit {"timestamp":"%{%Y-%m-%dT%H:%M:%S}tg.%03tuZ","decision":"%"{decision}note","reason":"%"{reason}note","scheme":"%"{scheme}note","host":"%">rd","port":%>rP}
        access_log stdio:$audit_log logformat=audit rotate=${toString logMaxFiles} on-error=die has_request audited
      ''}
      ${optionalString (!loggingEnabled) "access_log none"}
      EOF
        ${pkgs.coreutils}/bin/mkdir -p "$HARNESS_JAIL_PROXY_DIR/cache"

        ${pkgs.util-linux}/bin/setsid ${pkgs.coreutils}/bin/env -i \
          PATH=${makeBinPath [pkgs.coreutils pkgs.squid pkgs.socat]} \
          HOME="$HARNESS_JAIL_PROXY_DIR" \
          TMPDIR="$HARNESS_JAIL_PROXY_DIR" \
          ${pkgs.squid}/bin/squid -N -f "$HARNESS_JAIL_PROXY_DIR/squid.conf" \
          >>"$HARNESS_JAIL_PROXY_DIR/squid.log" 2>&1 &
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
        # proxy), not just a listening socket: a bind mount or bridge that is
        # broken would otherwise pass startup and fail later with a generic
        # connection error. A request to a reserved name is expected to be denied,
        # but any HTTP response proves the proxy handled it end to end.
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
        if [ "$rotate_on_start" = 1 ]; then
          if ! ${pkgs.coreutils}/bin/env -i \
            PATH=${makeBinPath [pkgs.coreutils pkgs.squid]} \
            HOME="$HARNESS_JAIL_PROXY_DIR" \
            TMPDIR="$HARNESS_JAIL_PROXY_DIR" \
            ${pkgs.squid}/bin/squid -f "$HARNESS_JAIL_PROXY_DIR/squid.conf" -k rotate \
            >"$HARNESS_JAIL_PROXY_DIR/rotate.log" 2>&1; then
            echo "harness-jail: failed to rotate audit log" >&2
            exit 1
          fi
          rotated=0
          for probe in {1..100}; do
            if [ -f "$audit_log" ] && [ ! -s "$audit_log" ]; then
              rotated=1
              break
            fi
            if ! kill -0 "$HARNESS_JAIL_PROXY_PID" 2>/dev/null; then
              break
            fi
            ${pkgs.coreutils}/bin/sleep 0.05
          done
          if [ "$rotated" != 1 ]; then
            echo "harness-jail: audit log rotation did not complete during startup" >&2
            exit 1
          fi
          rotate_on_start=0
        fi
      ''}
          break
        fi

        # A random port on the private loopback address can still collide with
        # an existing listener. Stop the partial attempt and pick a new
        # address/port pair.
        stop_proxy_process "$HARNESS_JAIL_PROXY_BRIDGE_PID"
        stop_proxy_process "$HARNESS_JAIL_PROXY_PID"
        unset HARNESS_JAIL_PROXY_BRIDGE_PID HARNESS_JAIL_PROXY_PID
      done

      if [ "$proxy_ready" != 1 ]; then
        echo "harness-jail: failed to start the network filter proxy" >&2
        ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/cache.log" >&2 || true
        ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/squid.log" >&2 || true
        ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/bridge.log" >&2 || true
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

      stop_squid_process() {
        pid="''${1:-}"
        [ -n "$pid" ] || return 0
        conf="$HARNESS_JAIL_PROXY_DIR/squid.conf"

        if [ -f "$conf" ] && ${pkgs.coreutils}/bin/kill -0 "$pid" 2>/dev/null; then
          ${pkgs.coreutils}/bin/env -i \
            PATH=${makeBinPath [pkgs.coreutils pkgs.squid]} \
            HOME="$HARNESS_JAIL_PROXY_DIR" \
            TMPDIR="$HARNESS_JAIL_PROXY_DIR" \
            ${pkgs.squid}/bin/squid -f "$conf" -k shutdown >/dev/null 2>&1 \
            || ${pkgs.coreutils}/bin/kill -TERM "$pid" 2>/dev/null || true
        fi

        for i in {1..100}; do
          if ! ${pkgs.coreutils}/bin/kill -0 "$pid" 2>/dev/null; then
            break
          fi
          ${pkgs.coreutils}/bin/sleep 0.05
        done
        if ${pkgs.coreutils}/bin/kill -0 "$pid" 2>/dev/null; then
          ${pkgs.coreutils}/bin/kill -TERM -- "-$pid" 2>/dev/null \
            || ${pkgs.coreutils}/bin/kill -TERM "$pid" 2>/dev/null || true
          ${pkgs.coreutils}/bin/sleep 0.2
          ${pkgs.coreutils}/bin/kill -KILL -- "-$pid" 2>/dev/null \
            || ${pkgs.coreutils}/bin/kill -KILL "$pid" 2>/dev/null || true
          wait "$pid" 2>/dev/null || true
          return 1
        fi
        wait "$pid" 2>/dev/null || return 1
      }

      proxy_cleanup() {
        status=$?
        trap - EXIT INT TERM
        cleanup_failed=0

        stop_proxy_process "''${HARNESS_JAIL_PROXY_BRIDGE_PID:-}"
        ${
        if loggingEnabled
        then ''
          stop_squid_process "''${HARNESS_JAIL_PROXY_PID:-}" || cleanup_failed=1
        ''
        else ''
          stop_proxy_process "''${HARNESS_JAIL_PROXY_PID:-}"
        ''
      }
        if [ -n "''${HARNESS_JAIL_PROXY_DIR:-}" ]; then
          ${pkgs.coreutils}/bin/rm -rf "$HARNESS_JAIL_PROXY_DIR" || cleanup_failed=1
        fi
        if [ "$status" -eq 0 ] && [ "$cleanup_failed" -ne 0 ]; then
          status=1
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
      # listening TCP socket. Any HTTP response from the host proxy (normally
      # 403 for this reserved name) proves the relay reached the proxy.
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
      enabled
      filterFile
      hostSetup
      logPaths
      loggingEnabled
      noProxyEnv
      proxyEnvNames
      relayScript
      cleanupDefinition
      ;
  };
}

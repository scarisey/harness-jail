{
  lib,
  pkgs,
}: let
  inherit (lib) any concatMap escapeShellArg escapeShellArgs filter hasPrefix makeBinPath;
  inherit (lib) optional optionalAttrs optionalString optionals removeSuffix unique;

  # ["--setenv" NAME VALUE, ...] for every attribute in the set.
  setenvArgs = attrs:
    concatMap (name: ["--setenv" name attrs.${name}]) (builtins.attrNames attrs);

  # ["FLAG" VALUE]
  flagValue = flag: value: [flag value];

  # ["FLAG" SOURCE DESTINATION]
  bind = flag: source: destination: [flag source destination];

  # ["FLAG" PATH PATH]
  bindSame = flag: path: bind flag path path;

  bindAll = flag: paths: concatMap (bindSame flag) paths;

  networkFilter = import ./network-filter.nix {inherit lib pkgs;};
in {
  # Build the command that runs cfg.command inside bubblewrap.
  #
  # `extraReadWritePaths` lets the module wiring add paths that are not part
  # of the public option set (for example devenv's project root).
  mkBwrapCommand = {
    cfg,
    extraReadWritePaths ? [],
    allowRuntimeReadWritePaths ? false,
  }: let
    proxy = networkFilter.mk {inherit cfg;};

    readOnlyPaths = unique (map toString cfg.readOnlyPaths);
    readWritePaths = unique (map toString (
      cfg.readWritePaths
      ++ extraReadWritePaths
      ++ [cfg.homeDir]
    ));

    basePath = makeBinPath (cfg.extraPackages ++ [cfg.package]);

    # The wrapped CLI gets the sandbox PATH; the wrapper only needs to locate
    # the executable.
    wrapper = pkgs.writeShellScriptBin cfg.wrapperName ''
      export PATH="${makeBinPath ([cfg.package] ++ cfg.extraPackages)}''${PATH:+:$PATH}"
      exec ${escapeShellArg cfg.command} "$@"
    '';
    wrappedCommand = "${wrapper}/bin/${cfg.wrapperName}";
    wrappedArgs = [wrappedCommand] ++ cfg.args;

    prefixArgs =
      [
        "--unshare-all"
        "--die-with-parent"
        "--new-session"
      ]
      ++ flagValue "--dev" "/dev"
      ++ flagValue "--proc" "/proc"
      ++ flagValue "--tmpfs" "/tmp"
      ++ flagValue "--cap-drop" "ALL"
      ++ bindSame "--ro-bind" "/nix/store"
      # Lets nested `devenv shell` talk to the host Nix daemon. The socket
      # directory is read-only; the client only connects to the socket.
      ++ bindSame "--ro-bind-try" "/nix/var/nix/daemon-socket"
      ++ optionals cfg.mountNixConf (bindSame "--ro-bind-try" "/etc/nix/nix.conf")
      ++ bindSame "--ro-bind-try" "/etc/resolv.conf"
      ++ bindSame "--ro-bind-try" "/etc/hosts"
      ++ bindSame "--ro-bind-try" "/etc/nsswitch.conf"
      ++ bindSame "--ro-bind-try" "/etc/os-release"
      ++ bind "--ro-bind" "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt" "/etc/ssl/certs/ca-certificates.crt"
      ++ bind "--symlink" "${pkgs.bashNonInteractive}/bin/sh" "/bin/sh"
      ++ bind "--symlink" "${pkgs.coreutils}/bin/env" "/usr/bin/env"
      ++ optional cfg.clearEnv "--clearenv";

    # HOME is intentionally absent: it is emitted separately so the env file
    # can override it, while cfg.environment still takes precedence.
    defaultEnv = optionalAttrs cfg.clearEnv {
      PATH = basePath;
      SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
      REQUESTS_CA_BUNDLE = "/etc/ssl/certs/ca-certificates.crt";
      CURL_CA_BUNDLE = "/etc/ssl/certs/ca-certificates.crt";
    };

    suffixArgs =
      bindAll "--ro-bind" readOnlyPaths
      ++ bindAll "--bind" readWritePaths
      ++ optional (cfg.enableNetwork && !proxy.enabled) "--share-net";

    # Mask the audit log and its rotation generations so the sandbox cannot
    # read, tamper with, or delete them. These paths only need masking when
    # they fall under a host directory visible inside the sandbox.
    normalizeRoot = root:
      if root == "/" || root == ""
      then "/"
      else let
        stripped = lib.removeSuffix "/" root;
      in
        if stripped == root
        then root
        else normalizeRoot stripped;
    isUnderRoot = root: path: let
      normalized = normalizeRoot root;
    in
      normalized == "/" || path == normalized || hasPrefix "${normalized}/" path;
    visibleRoots =
      readOnlyPaths
      ++ readWritePaths
      ++ [
        "/nix/store"
        "/nix/var/nix/daemon-socket"
        "/etc/resolv.conf"
        "/etc/hosts"
        "/etc/nsswitch.conf"
        "/etc/os-release"
        "/etc/ssl/certs/ca-certificates.crt"
      ]
      ++ optional cfg.mountNixConf "/etc/nix/nix.conf";
    logMaskPaths = unique (filter (path: any (root: isUnderRoot root path) visibleRoots) proxy.logPaths);

    # The wrapper sources the file outside the sandbox. Mask it afterwards so
    # a process inside cannot read the secrets from a mounted directory.
    maskArgs =
      optionals (cfg.environmentFile != null)
      (bind "--ro-bind" (toString pkgs.emptyFile) cfg.environmentFile)
      ++ concatMap (bind "--ro-bind" (toString pkgs.emptyFile)) logMaskPaths;

    homeDirSetup = ''
      umask 077
      mkdir -p ${escapeShellArg (toString cfg.homeDir)}
    '';

    # With clearEnv the inner script starts from an empty environment;
    # otherwise it inherits the host environment.
    envFlags =
      optionalString cfg.clearEnv " -i"
      + optionalString allowRuntimeReadWritePaths " HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS=\"\${HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS:-}\""
      + optionalString proxy.enabled " HARNESS_JAIL_PROXY_DIR=\"$HARNESS_JAIL_PROXY_DIR\" HARNESS_JAIL_PROXY_PORT=\"$HARNESS_JAIL_PROXY_PORT\"";

    # Sourcing the env file here (rather than in the outer script) lets the
    # same inner script handle both clearEnv modes.
    innerScript = pkgs.writeShellScript "bwrap-harness-inner" ''
      set -eo pipefail

      sandbox_home=${escapeShellArg (toString cfg.homeDir)}
      ${optionalString allowRuntimeReadWritePaths ''
        runtime_rw_paths="''${HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS:-}"
      ''}
      unset HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS
      ${optionalString proxy.enabled ''
        proxy_dir=$HARNESS_JAIL_PROXY_DIR
        proxy_port=$HARNESS_JAIL_PROXY_PORT
        unset HARNESS_JAIL_PROXY_DIR HARNESS_JAIL_PROXY_PORT
      ''}
      # Keep internal paths out of reach of environmentFile.
      readonly sandbox_home${optionalString proxy.enabled " proxy_dir proxy_port"}${optionalString allowRuntimeReadWritePaths " runtime_rw_paths"}

      ${optionalString cfg.clearEnv ''
        # environmentFile is sourced as a normal shell file: expose the
        # sandbox home and base PATH instead of leaving both empty. The file
        # may override them; cfg.environment still takes precedence below.
        export HOME="$sandbox_home"
        export PATH=${escapeShellArg basePath}
      ''}

      ${optionalString (cfg.environmentFile != null) ''
        set -a
        . ${escapeShellArg cfg.environmentFile}
        set +a
      ''}

      ${optionalString cfg.clearEnv "unset PWD SHLVL _"}

      bwrap_args=(${escapeShellArgs prefixArgs})
      ${optionalString proxy.enabled ''
        bwrap_args+=(--tmpfs /run --dir /run/harness-jail --ro-bind "$proxy_dir/proxy.sock" /run/harness-jail/proxy.sock)
      ''}
      ${optionalString allowRuntimeReadWritePaths ''
        # Opt-in runtime read-write paths, colon-separated. The development
        # shell uses this to mount the checkout without baking an absolute path
        # into the flake. Regular wrappers ignore it and unset it above so an
        # inherited value cannot change their mounts.
        if [ -n "$runtime_rw_paths" ]; then
          IFS=: read -r -a runtime_rw_array <<< "$runtime_rw_paths"
          for runtime_rw_path in "''${runtime_rw_array[@]}"; do
            if [ -d "$runtime_rw_path" ]; then
              bwrap_args+=(--bind "$runtime_rw_path" "$runtime_rw_path")
            fi
          done
        fi
      ''}
      ${optionalString cfg.clearEnv ''
        # HOME comes after the prefix but before defaults and the env file.
        bwrap_args+=(--setenv HOME "$sandbox_home")
      ''}
      bwrap_args+=(${escapeShellArgs (setenvArgs defaultEnv)})
      ${optionalString cfg.clearEnv ''
        # Inherited/file environment comes after defaults so it can override
        # them, while cfg.environment below still wins.
        while IFS= read -r -d "" entry; do
          bwrap_args+=(--setenv "''${entry%%=*}" "''${entry#*=}")
        done < <(${pkgs.coreutils}/bin/env -0)
      ''}
      bwrap_args+=(${escapeShellArgs (setenvArgs cfg.environment)})
      ${optionalString proxy.enabled ''
        # Proxy variables come last so inherited, file, and explicit values
        # cannot accidentally point the sandbox at a different proxy. Their
        # URL uses the dynamically selected relay port.
        proxy_url="http://127.0.0.1:$proxy_port"
        for proxy_var in ${escapeShellArgs proxy.proxyEnvNames}; do
          bwrap_args+=(--setenv "$proxy_var" "$proxy_url")
        done
        bwrap_args+=(${escapeShellArgs (setenvArgs proxy.noProxyEnv)})
      ''}
      bwrap_args+=(${escapeShellArgs suffixArgs})
      bwrap_args+=(${escapeShellArgs maskArgs})
      ${optionalString (proxy.loggingEnabled && allowRuntimeReadWritePaths) ''
        # Runtime read-write roots are only known at invocation time. Mask the
        # audit log paths that fall under any of them after the runtime binds
        # and static masks have been added, avoiding duplicate bind mounts for
        # paths already masked statically.
        runtime_mask_empty=${escapeShellArg (toString pkgs.emptyFile)}
        static_mask_paths=(${escapeShellArgs logMaskPaths})
        for runtime_root in "''${runtime_rw_array[@]}"; do
          [ -n "$runtime_root" ] || continue
          if [ "$runtime_root" != "/" ]; then
            while [ "''${runtime_root%/}" != "$runtime_root" ]; do
              runtime_root="''${runtime_root%/}"
            done
          fi
          [ -n "$runtime_root" ] || runtime_root="/"
          for log_path in ${escapeShellArgs proxy.logPaths}; do
            if [ "$runtime_root" = "/" ] || [ "$log_path" = "$runtime_root" ] || [ "''${log_path#"$runtime_root"/}" != "$log_path" ]; then
              masked_static=0
              for static_path in "''${static_mask_paths[@]}"; do
                if [ "$static_path" = "$log_path" ]; then
                  masked_static=1
                  break
                fi
              done
              if [ "$masked_static" = 0 ]; then
                bwrap_args+=(--ro-bind "$runtime_mask_empty" "$log_path")
              fi
            fi
          done
        done
      ''}
      ${
        if proxy.enabled
        then ''
          bwrap_args+=(-- ${escapeShellArg (toString proxy.relayScript)} "$proxy_port" ${escapeShellArgs wrappedArgs} "$@")
        ''
        else ''
          bwrap_args+=(-- ${escapeShellArgs wrappedArgs} "$@")
        ''
      }

      exec ${pkgs.bubblewrap}/bin/bwrap "''${bwrap_args[@]}"
    '';
  in
    pkgs.writeShellScript "bwrap-harness" ''
      set -eo pipefail
      ${homeDirSetup}
      ${optionalString proxy.enabled proxy.cleanupDefinition}
      ${optionalString proxy.enabled "trap proxy_cleanup EXIT INT TERM"}
      ${optionalString proxy.enabled proxy.hostSetup}
      ${optionalString proxy.enabled ''
        ${pkgs.coreutils}/bin/env${envFlags} \
          ${pkgs.bash}/bin/bash --noprofile --norc ${innerScript} "$@" &
        harness_pid=$!
        # Forward termination to the harness; its exit interrupts wait and the
        # EXIT trap cleans up the host-side proxy processes.
        trap 'kill -TERM "$harness_pid" 2>/dev/null || true' TERM INT
        ${
          if proxy.loggingEnabled
          then ''
            # Also watch the filtering proxy. If it exits while the harness is
            # still running, audit entries would be lost silently, so stop the
            # harness and fail instead.
            set +e
            wait -n "$harness_pid" "$HARNESS_JAIL_PROXY_PID"
            if ! ${pkgs.coreutils}/bin/kill -0 "$HARNESS_JAIL_PROXY_PID" 2>/dev/null \
              && ${pkgs.coreutils}/bin/kill -0 "$harness_pid" 2>/dev/null; then
              echo "harness-jail: audit proxy exited unexpectedly" >&2
              ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/cache.log" >&2 || true
              ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/squid.log" >&2 || true
              ${pkgs.coreutils}/bin/kill -TERM "$harness_pid" 2>/dev/null || true
              wait "$harness_pid" 2>/dev/null || true
              exit 1
            fi
            wait "$harness_pid"
            status=$?
            set -e
            exit "$status"
          ''
          else ''
            wait "$harness_pid"
          ''
        }
      ''}
      ${optionalString (!proxy.enabled) ''
        exec ${pkgs.coreutils}/bin/env${envFlags} \
          ${pkgs.bash}/bin/bash --noprofile --norc ${innerScript} "$@"
      ''}
    '';
}

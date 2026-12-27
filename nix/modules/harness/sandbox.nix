{
  lib,
  pkgs,
}: let
  inherit (lib) concatMap escapeShellArg escapeShellArgs makeBinPath;
  inherit (lib) optional optionalAttrs optionalString optionals unique;

  mountsLib = import ./network-filter/mounts.nix {inherit lib;};
  pathsLib = import ./network-filter/paths.nix {inherit lib;};
  scripts = import ./scripts {inherit lib pkgs;};

  # ["--setenv" NAME VALUE, ...] for every attribute in the set.
  setenvArgs = attrs:
    concatMap (name: ["--setenv" name attrs.${name}]) (builtins.attrNames attrs);

  # ["FLAG" VALUE]
  flagValue = flag: value: [flag value];

  # ["FLAG" SOURCE DESTINATION]
  bind = flag: source: destination: [flag source destination];

  bindAll = flag: paths: concatMap (bind flag) paths;

  networkFilter = import ./network-filter.nix {inherit lib pkgs;};
in rec {
  # Build the command that runs cfg.command inside bubblewrap.
  #
  # `extraReadWritePaths` lets the module wiring add paths that are not part
  # of the public option set (for example devenv's project root).
  mkBwrapPlan = {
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

    defaultMounts =
      [
        (mountsLib.mkBind {
          flag = "--ro-bind";
          src = "/nix/store";
        })
        (mountsLib.mkBindTry {
          flag = "--ro-bind-try";
          path = "/nix/var/nix/daemon-socket";
        })
      ]
      ++ optional cfg.mountNixConf (mountsLib.mkBindTry {
        flag = "--ro-bind-try";
        path = "/etc/nix/nix.conf";
      })
      ++ [
        (mountsLib.mkBindTry {
          flag = "--ro-bind-try";
          path = "/etc/resolv.conf";
        })
        (mountsLib.mkBindTry {
          flag = "--ro-bind-try";
          path = "/etc/hosts";
        })
        (mountsLib.mkBindTry {
          flag = "--ro-bind-try";
          path = "/etc/nsswitch.conf";
        })
        (mountsLib.mkBindTry {
          flag = "--ro-bind-try";
          path = "/etc/os-release";
        })
        (mountsLib.mkBind {
          flag = "--ro-bind";
          src = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
          dst = "/etc/ssl/certs/ca-certificates.crt";
        })
        (mountsLib.mkSymlink {
          src = "${pkgs.bashNonInteractive}/bin/sh";
          dst = "/bin/sh";
        })
        (mountsLib.mkSymlink {
          src = "${pkgs.coreutils}/bin/env";
          dst = "/usr/bin/env";
        })
      ];

    userMounts =
      map (path:
        mountsLib.mkBind {
          flag = "--ro-bind";
          src = path;
        })
      readOnlyPaths
      ++ map (path:
        mountsLib.mkBind {
          flag = "--bind";
          src = path;
        })
      readWritePaths;

    prefixArgs =
      [
        "--unshare-all"
        "--die-with-parent"
      ]
      ++ flagValue "--dev" "/dev"
      ++ flagValue "--proc" "/proc"
      ++ flagValue "--tmpfs" "/tmp"
      ++ flagValue "--cap-drop" "ALL"
      ++ mountsLib.renderMounts defaultMounts
      # Lets nested `devenv shell` talk to the host Nix daemon. The socket
      # directory is read-only; the client only connects to the socket.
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
      mountsLib.renderMounts userMounts
      ++ optional (cfg.enableNetwork && !proxy.enabled) "--share-net";

    # Mask the audit log and its rotation generations so the sandbox cannot
    # read, tamper with, or delete them. These paths only need masking when
    # they fall under a host directory visible inside the sandbox.
    visibleRoots = mountsLib.visibleRoots (defaultMounts ++ userMounts);
    logMaskPaths = pathsLib.maskPathsForRoots {
      roots = visibleRoots;
      paths = proxy.logPaths;
    };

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

    # Bash defaults an unexported shell variable TERM=dumb when TERM is
    # absent, so only forward values actually exported by the caller.
    hostTerminalCapture = optionalString cfg.clearEnv ''
      harness_host_term="$(${pkgs.coreutils}/bin/printenv TERM || true)"
      harness_host_colorterm="$(${pkgs.coreutils}/bin/printenv COLORTERM || true)"
    '';

    # With clearEnv the inner script starts from an empty environment;
    # otherwise it inherits the host environment. Terminal metadata is needed
    # by TUIs and would otherwise be lost to `env -i`; pass it separately so
    # the inner script can seed it before environmentFile and explicit
    # `environment` values take precedence.
    envFlags =
      optionalString cfg.clearEnv " -i"
      + optionalString cfg.clearEnv " HARNESS_JAIL_HOST_TERM=\"$harness_host_term\" HARNESS_JAIL_HOST_COLORTERM=\"$harness_host_colorterm\""
      + optionalString allowRuntimeReadWritePaths " HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS=\"\${HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS:-}\""
      + optionalString proxy.enabled " HARNESS_JAIL_PROXY_DIR=\"$HARNESS_JAIL_PROXY_DIR\" HARNESS_JAIL_PROXY_PORT=\"$HARNESS_JAIL_PROXY_PORT\"";

    readonlyVars = lib.concatStringsSep " " (
      ["sandbox_home"]
      ++ optionals proxy.enabled ["proxy_dir" "proxy_port"]
      ++ optional allowRuntimeReadWritePaths "runtime_rw_paths"
    );

    runtimePathsDecl = optionalString allowRuntimeReadWritePaths ''
      runtime_rw_paths="''${HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS:-}"
    '';
    proxyEnvDecl = optionalString proxy.enabled ''
      proxy_dir=$HARNESS_JAIL_PROXY_DIR
      proxy_port=$HARNESS_JAIL_PROXY_PORT
    '';
    clearEnvHome = optionalString cfg.clearEnv ''
      # environmentFile is sourced as a normal shell file: expose the
      # sandbox home and base PATH instead of leaving both empty. The file
      # may override them; cfg.environment still takes precedence below.
      export HOME="$sandbox_home"
      export PATH=${escapeShellArg basePath}
    '';
    hostTerminalEnv = optionalString cfg.clearEnv ''
      # Seed terminal metadata from the caller before environmentFile, which
      # may override it; cfg.environment still takes precedence below.
      if [ -n "''${HARNESS_JAIL_HOST_TERM:-}" ]; then
        export TERM="$HARNESS_JAIL_HOST_TERM"
      fi
      if [ -n "''${HARNESS_JAIL_HOST_COLORTERM:-}" ]; then
        export COLORTERM="$HARNESS_JAIL_HOST_COLORTERM"
      fi
      unset HARNESS_JAIL_HOST_TERM HARNESS_JAIL_HOST_COLORTERM
    '';
    envFileSource = optionalString (cfg.environmentFile != null) ''
      set -a
      . ${escapeShellArg cfg.environmentFile}
      set +a
    '';
    unsetClearEnv = optionalString cfg.clearEnv "unset PWD SHLVL _";
    proxyRunArgs = optionalString proxy.enabled ''
      bwrap_args+=(--tmpfs /run --dir /run/harness-jail --ro-bind "$proxy_dir/proxy.sock" /run/harness-jail/proxy.sock)
    '';
    runtimeBindLoop = optionalString allowRuntimeReadWritePaths ''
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
    '';
    homeSetenv = optionalString cfg.clearEnv ''
      bwrap_args+=(--setenv HOME "$sandbox_home")
    '';
    inheritedEnv = optionalString cfg.clearEnv ''
      while IFS= read -r -d "" entry; do
        bwrap_args+=(--setenv "''${entry%%=*}" "''${entry#*=}")
      done < <(${pkgs.coreutils}/bin/env -0)
    '';
    proxyEnvArgs = optionalString proxy.enabled ''
      # Proxy variables come last so inherited, file, and explicit values
      # cannot accidentally point the sandbox at a different proxy. Their
      # URL uses the dynamically selected relay port.
      proxy_url="http://127.0.0.1:$proxy_port"
      for proxy_var in ${escapeShellArgs proxy.proxyEnvNames}; do
        bwrap_args+=(--setenv "$proxy_var" "$proxy_url")
      done
      bwrap_args+=(${escapeShellArgs (setenvArgs proxy.noProxyEnv)})
    '';
    runtimeMaskLoop = optionalString (proxy.loggingEnabled && allowRuntimeReadWritePaths) ''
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
    '';

    commandArgs =
      if proxy.enabled
      then ''-- ${escapeShellArg (toString proxy.relayScript)} "$proxy_port" ${escapeShellArgs wrappedArgs} "$@"''
      else ''-- ${escapeShellArgs wrappedArgs} "$@"'';

    # Sourcing the env file here (rather than in the outer script) lets the
    # same inner script handle both clearEnv modes.
    innerScript = scripts.renderInner {
      SANDBOX_HOME = escapeShellArg (toString cfg.homeDir);
      RUNTIME_PATHS_DECL = runtimePathsDecl;
      PROXY_ENV_DECL = proxyEnvDecl;
      READONLY_VARS = readonlyVars;
      CLEAR_ENV_HOME = clearEnvHome;
      HOST_TERMINAL_ENV = hostTerminalEnv;
      ENV_FILE_SOURCE = envFileSource;
      UNSET_CLEAR_ENV = unsetClearEnv;
      PREFIX_ARGS = escapeShellArgs prefixArgs;
      PROXY_RUN_ARGS = proxyRunArgs;
      RUNTIME_BIND_LOOP = runtimeBindLoop;
      HOME_SETENV = homeSetenv;
      DEFAULT_ENV_ARGS = escapeShellArgs (setenvArgs defaultEnv);
      INHERITED_ENV = inheritedEnv;
      CONFIG_ENV_ARGS = escapeShellArgs (setenvArgs cfg.environment);
      PROXY_ENV_ARGS = proxyEnvArgs;
      SUFFIX_ARGS = escapeShellArgs suffixArgs;
      MASK_ARGS = escapeShellArgs maskArgs;
      RUNTIME_MASK_LOOP = runtimeMaskLoop;
      COMMAND_ARGS = commandArgs;
      BWRAP = escapeShellArg "${pkgs.bubblewrap}/bin/bwrap";
    };
  in {
    inherit innerScript;
    wrapper = pkgs.writeShellScript "bwrap-harness" ''
      set -eo pipefail
      ${homeDirSetup}
      ${hostTerminalCapture}
      ${optionalString proxy.enabled proxy.cleanupDefinition}
      ${optionalString proxy.enabled "trap proxy_cleanup EXIT INT TERM"}
      ${optionalString proxy.enabled proxy.hostSetup}
      ${optionalString proxy.enabled ''
        # Keep the wrapper's stdin and default signals for the async inner
        # script; otherwise non-interactive Bash connects it to /dev/null and
        # ignores SIGINT/SIGQUIT, breaking interactive TUI commands.
        exec 3<&0
        ( trap - INT QUIT; exec ${pkgs.coreutils}/bin/env${envFlags} \
          ${pkgs.bash}/bin/bash --noprofile --norc ${innerScript} "$@" ) <&3 &
        harness_pid=$!
        exec 3<&-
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
            while ${pkgs.coreutils}/bin/kill -0 "$harness_pid" 2>/dev/null; do
              if [ -n "''${HARNESS_JAIL_PROXY_PID:-}" ] \
                && ! ${pkgs.coreutils}/bin/kill -0 "$HARNESS_JAIL_PROXY_PID" 2>/dev/null; then
                echo "harness-jail: audit proxy exited unexpectedly" >&2
                ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/cache.log" >&2 || true
                ${pkgs.coreutils}/bin/cat "$HARNESS_JAIL_PROXY_DIR/squid.log" >&2 || true
                ${pkgs.coreutils}/bin/kill -TERM "$harness_pid" 2>/dev/null || true
                wait "$harness_pid" 2>/dev/null || true
                exit 1
              fi
              ${pkgs.coreutils}/bin/sleep 0.05
            done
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
  };

  mkBwrapCommand = args: (mkBwrapPlan args).wrapper;
}

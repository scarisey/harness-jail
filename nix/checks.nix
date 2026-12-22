{pkgs, ...}: let
  networkFilter = import ./modules/harness/network-filter.nix {
    inherit (pkgs) lib pkgs;
  };
  sandbox = import ./modules/harness/sandbox.nix {
    inherit (pkgs) lib pkgs;
  };
  filterFile =
    (networkFilter.mk {
      cfg = {
        enableNetwork = true;
        networkFilter = {
          patterns = [
            "example.com"
            "*.example.com"
            "q?.example.com"
            "[ab]c.example.com"
            "[!ab]c.example.com"
          ];
          connectPorts = [443];
          noProxy = ["localhost" "127.0.0.1" "::1"];
        };
      };
    })
    .filterFile;
  expectedFilter = pkgs.writeText "harness-jail-network-filter-expected" ''
    example.com
    *.example.com
    q?.example.com
    [ab]c.example.com
    [!ab]c.example.com
  '';
  filterImpl = networkFilter.mk {
    cfg = {
      enableNetwork = true;
      networkFilter = {
        patterns = ["example.com"];
        connectPorts = [443];
        noProxy = [];
      };
    };
  };
  hostSetupFile = pkgs.writeText "harness-jail-host-setup" filterImpl.hostSetup;
  patternRejected = pattern: let
    result = builtins.tryEval ((networkFilter.mk {
      cfg = {
        enableNetwork = true;
        networkFilter = {
          patterns = [pattern];
          connectPorts = [443];
          noProxy = [];
        };
      };
    }).filterFile);
  in
    !result.success;
  verticalTab = builtins.fromJSON ''"\u000b"'';
  formFeed = builtins.fromJSON ''"\u000c"'';
  longPattern = pkgs.lib.concatStrings (pkgs.lib.genList (_: "a") 256);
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

  fastChecks = {
    harness-network-filter-glob = pkgs.runCommand "harness-network-filter-glob" {} ''
      diff -u ${expectedFilter} ${filterFile}
      touch $out
    '';
    harness-network-filter-no-proxy = pkgs.runCommand "harness-network-filter-no-proxy" {} ''
      test ${
        pkgs.lib.escapeShellArg
        (networkFilter.mk {
          cfg = {
            enableNetwork = true;
            networkFilter = {
              patterns = ["example.com"];
              connectPorts = [443];
              noProxy = ["localhost" "127.0.0.1" "::1"];
            };
          };
        }).noProxyEnv.NO_PROXY
      } = "localhost,127.0.0.1,::1"
      test ${
        pkgs.lib.escapeShellArg
        (networkFilter.mk {
          cfg = {
            enableNetwork = true;
            networkFilter = {
              patterns = ["example.com"];
              connectPorts = [443];
              noProxy = [];
            };
          };
        }).noProxyEnv.NO_PROXY
      } = ""
      # Entries are only used and validated when filtering is enabled.
      test ${
        pkgs.lib.escapeShellArg
        (networkFilter.mk {
          cfg = {
            enableNetwork = false;
            networkFilter = {
              patterns = [];
              connectPorts = [];
              noProxy = ["bad,host" "has space"];
            };
          };
        }).noProxyEnv.NO_PROXY
      } = "bad,host,has space"
      touch $out
    '';
    harness-network-filter-host-env = pkgs.runCommand "harness-network-filter-host-env" {} ''
      tr '\n' ' ' < ${hostSetupFile} | grep -Eq 'env -i.*tinyproxy.*env -i.*socat'
      touch $out
    '';
    harness-network-filter-readiness = pkgs.runCommand "harness-network-filter-readiness" {} ''
      # Both readiness loops must probe the full chain with an HTTP request,
      # not merely wait for a listening socket.
      grep -q 'GET http://%s/ HTTP/1.1' ${hostSetupFile}
      grep -q 'UNIX-CONNECT' ${hostSetupFile}
      grep -q 'GET http://%s/ HTTP/1.1' ${filterImpl.relayScript}
      grep -q 'TCP:127.0.0.1' ${filterImpl.relayScript}
      grep -q 'HTTP/1\.' ${hostSetupFile}
      grep -q 'HTTP/1\.' ${filterImpl.relayScript}
      touch $out
    '';
    harness-network-filter-loglevel = pkgs.runCommand "harness-network-filter-loglevel" {} ''
      # Denied requests are logged at Notice; keep the log bounded by not
      # logging them.
      grep -q 'LogLevel Warning' ${hostSetupFile}
      ! grep -q 'LogLevel Notice' ${hostSetupFile}
      touch $out
    '';
    harness-network-filter-pattern-validation =
      if
        patternRejected ""
        && patternRejected "bad host"
        && patternRejected "bad#host"
        && patternRejected "bad:443"
        && patternRejected verticalTab
        && patternRejected formFeed
        && patternRejected longPattern
        && !(patternRejected "*.example.com")
        && !(patternRejected "API.example.com")
      then
        pkgs.runCommand "harness-network-filter-pattern-validation" {} ''
          touch $out
        ''
      else throw "network filter pattern validation did not reject invalid patterns";
    harness-network-filter-loopback-only = pkgs.runCommand "harness-network-filter-loopback-only" {} ''
      # The backend proxy must only bind a private loopback address and
      # only accept local clients.
      grep -q 'HARNESS_JAIL_PROXY_ADDR="127\.' ${hostSetupFile}
      grep -q 'Listen $HARNESS_JAIL_PROXY_ADDR' ${hostSetupFile}
      grep -q 'Allow 127\.0\.0\.1' ${hostSetupFile}
      touch $out
    '';
    harness-network-filter-dynamic-port = pkgs.runCommand "harness-network-filter-dynamic-port" {} ''
      # The relay port must be selected at runtime, not baked into the script.
      ! grep -q '8888' ${hostSetupFile} ${filterImpl.relayScript}
      grep -q 'HARNESS_JAIL_PROXY_PORT=' ${hostSetupFile}
      grep -q 'TCP:"$HARNESS_JAIL_PROXY_ADDR:$HARNESS_JAIL_PROXY_PORT"' ${hostSetupFile}
      grep -q 'TCP-LISTEN:"$proxy_port"' ${filterImpl.relayScript}
      grep -q 'TCP:127.0.0.1:"$proxy_port"' ${filterImpl.relayScript}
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
  };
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

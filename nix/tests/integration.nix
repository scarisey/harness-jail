{pkgs}:
pkgs.testers.nixosTest {
  name = "harness-jail-integration";

  nodes.machine = {pkgs, ...}: let
    sandbox = import ../modules/harness/sandbox.nix {
      inherit (pkgs) lib;
      inherit pkgs;
    };

    targetRoot = pkgs.writeTextDir "index.html" "allowed\n";

    baseCfg = {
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
      homeDir = "/home/alice/.harness-home";
    };

    mkWrapper = name: cfg:
      pkgs.writeShellScriptBin name ''
        exec ${sandbox.mkBwrapCommand {inherit cfg;}} "$@"
      '';

    runtimeAllowedCheck = pkgs.writeShellScriptBin "harness-jail-runtime-allowed-check" ''
      set -eu
      test -f /home/alice/runtime-rw/marker
      test "$(cat /home/alice/runtime-rw/marker)" = "runtime"
      touch /home/alice/runtime-rw/written-inside
      test -z "''${HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS:-}"
    '';
    runtimeIgnoredCheck = pkgs.writeShellScriptBin "harness-jail-runtime-ignored-check" ''
      set -eu
      test ! -e /home/alice/runtime-rw/marker
      test -z "''${HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS:-}"
    '';

    filteredCheck = pkgs.writeShellScriptBin "harness-jail-filtered-check" ''
      set -eu

      # environmentFile is sourced with HOME and the base sandbox PATH, and
      # may override them; explicit environment values still win.
      test "$FROM_FILE_HOME" = "/home/alice/.harness-home"
      test "$HOME" = "/home/alice/.harness-home/from-file"
      case "$FROM_FILE_PATH" in
        *${pkgs.curl}/bin*) ;;
        *)
          echo "environmentFile did not see curl on the base PATH" >&2
          exit 1
          ;;
      esac
      case "$PATH" in
        *:/file-bin) ;;
        *)
          echo "environmentFile PATH override was lost" >&2
          exit 1
          ;;
      esac
      command -v curl >/dev/null
      test "$OVERRIDDEN" = "explicit"
      test "$NO_PROXY" = "localhost,127.0.0.1,::1"
      test ! -s /etc/harness-jail-test.env

      # The proxy endpoint uses a dynamic port, and all proxy variables agree.
      test "$HTTP_PROXY" = "$HTTPS_PROXY"
      test "$HTTP_PROXY" = "$ALL_PROXY"
      test "$HTTP_PROXY" = "$http_proxy"
      test "$HTTP_PROXY" = "$https_proxy"
      test "$HTTP_PROXY" = "$all_proxy"
      case "$HTTP_PROXY" in
        http://127.0.0.1:*) ;;
        *)
          echo "unexpected proxy URL: $HTTP_PROXY" >&2
          exit 1
          ;;
      esac
      proxy_port="''${HTTP_PROXY##*:}"
      case "$proxy_port" in
        ""|*[!0-9]*)
          echo "unexpected proxy port: $proxy_port" >&2
          exit 1
          ;;
      esac
      test "$proxy_port" != "8888"

      # A local service on the old hardcoded port must coexist with the relay.
      ${pkgs.python3}/bin/python3 -m http.server 8888 \
        --bind 127.0.0.1 --directory ${targetRoot} >/dev/null 2>&1 &
      local_http_pid=$!
      cleanup() {
        kill "$local_http_pid" 2>/dev/null || true
        wait "$local_http_pid" 2>/dev/null || true
      }
      trap cleanup EXIT

      local_ready=0
      for probe in {1..100}; do
        if ${pkgs.curl}/bin/curl --noproxy '*' -fsS --max-time 1 \
          http://127.0.0.1:8888/ >/dev/null 2>&1; then
          local_ready=1
          break
        fi
        if ! kill -0 "$local_http_pid" 2>/dev/null; then
          echo "local service on port 8888 exited early" >&2
          exit 1
        fi
        ${pkgs.coreutils}/bin/sleep 0.05
      done
      if [ "$local_ready" != 1 ]; then
        echo "local service on port 8888 did not become ready" >&2
        exit 1
      fi
      test "$(${pkgs.curl}/bin/curl -fsS http://127.0.0.1:8888/)" = "allowed"

      # Allowlisted hosts work through the proxy.
      test "$(${pkgs.curl}/bin/curl -fsS http://allowed.test:8000/)" = "allowed"
      test "$(${pkgs.curl}/bin/curl -fsS http://sub.allowed.test:8000/)" = "allowed"

      # Denied hosts and case mismatches are refused by tinyproxy.
      test "$(${pkgs.curl}/bin/curl -sS -o /dev/null -w '%{http_code}' http://denied.test:8000/)" = "403"
      test "$(${pkgs.curl}/bin/curl -sS -o /dev/null -w '%{http_code}' http://ALLOWED.test:8000/)" = "403"

      # CONNECT is restricted to connectPorts (default 443).
      test "$(${pkgs.curl}/bin/curl --proxytunnel -fsS http://allowed.test:443/)" = "allowed"
      if ${pkgs.curl}/bin/curl --proxytunnel -fsS http://allowed.test:8000/ \
        >/dev/null 2>/tmp/connect-denied.err; then
        echo "CONNECT to a port outside connectPorts unexpectedly succeeded" >&2
        exit 1
      fi
      ${pkgs.gnugrep}/bin/grep -q '403' /tmp/connect-denied.err

      # Without the proxy there is no route out of the sandbox, even to the
      # host-local target's address.
      if ${pkgs.curl}/bin/curl --noproxy '*' -fsS --max-time 5 \
        http://allowed.test:8000/ >/dev/null 2>&1; then
        echo "direct network access unexpectedly succeeded" >&2
        exit 1
      fi

      # NO_PROXY loopback bypasses the proxy but stays in the sandbox
      # namespace, so host loopback is not reachable.
      if ${pkgs.curl}/bin/curl -fsS --max-time 2 \
        http://127.0.0.1:8000/ >/dev/null 2>&1; then
        echo "host loopback unexpectedly reachable through NO_PROXY" >&2
        exit 1
      fi

      # Default mountNixConf = true keeps the host nix.conf available.
      test -e /etc/nix/nix.conf

      kill "$local_http_pid"
      wait "$local_http_pid" 2>/dev/null || true
      trap - EXIT
    '';

    noNixConfCheck = pkgs.writeShellScriptBin "harness-jail-no-nix-conf-check" ''
      set -eu
      test ! -e /etc/nix/nix.conf
      test -e /etc/hosts
    '';

    filteredCfg =
      baseCfg
      // {
        package = filteredCheck;
        command = "harness-jail-filtered-check";
        extraPackages = [pkgs.bashNonInteractive pkgs.coreutils pkgs.curl pkgs.gnugrep];
        enableNetwork = true;
        networkFilter = baseCfg.networkFilter // {patterns = ["allowed.test" "*.allowed.test"];};
        environment = {OVERRIDDEN = "explicit";};
        environmentFile = "/etc/harness-jail-test.env";
      };

    noNixConfCfg =
      baseCfg
      // {
        package = noNixConfCheck;
        command = "harness-jail-no-nix-conf-check";
        extraPackages = [pkgs.coreutils];
        mountNixConf = false;
      };

    filteredWrapper = mkWrapper "harness-jail-filtered" filteredCfg;
    noNixConfWrapper = mkWrapper "harness-jail-no-nix-conf" noNixConfCfg;

    runtimeAllowedCfg =
      baseCfg
      // {
        package = runtimeAllowedCheck;
        command = "harness-jail-runtime-allowed-check";
        extraPackages = [pkgs.bashNonInteractive pkgs.coreutils];
      };
    runtimeIgnoredCfg =
      baseCfg
      // {
        package = runtimeIgnoredCheck;
        command = "harness-jail-runtime-ignored-check";
        extraPackages = [pkgs.bashNonInteractive pkgs.coreutils];
        clearEnv = false;
      };
    runtimeAllowedWrapper = pkgs.writeShellScriptBin "harness-jail-runtime-allowed" ''
      HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS="/home/alice/runtime-rw" \
        exec ${sandbox.mkBwrapCommand {
        cfg = runtimeAllowedCfg;
        allowRuntimeReadWritePaths = true;
      }} "$@"
    '';
    runtimeIgnoredWrapper = pkgs.writeShellScriptBin "harness-jail-runtime-ignored" ''
      HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS="/home/alice/runtime-rw" \
        exec ${sandbox.mkBwrapCommand {cfg = runtimeIgnoredCfg;}} "$@"
    '';
  in {
    virtualisation = {
      memorySize = 2048;
      cores = 2;
    };

    environment.systemPackages = [
      filteredWrapper
      noNixConfWrapper
      runtimeAllowedWrapper
      runtimeIgnoredWrapper
      pkgs.findutils
      pkgs.procps
    ];

    environment.etc."harness-jail-test.env".text = ''
      export FROM_FILE_HOME="$HOME"
      export FROM_FILE_PATH="$PATH"
      export PATH="$PATH:/file-bin"
      export HOME="$HOME/from-file"
      export OVERRIDDEN="from-file"
      export HTTP_PROXY="http://127.0.0.1:1"
      export http_proxy="http://127.0.0.1:1"
      export NO_PROXY="bad"
    '';

    users.users.alice = {
      isNormalUser = true;
      home = "/home/alice";
    };

    # All names resolve to the same local servers. The filter must distinguish
    # them by hostname even though the port is identical.
    networking.hosts."127.0.0.1" = ["allowed.test" "denied.test" "sub.allowed.test"];

    systemd.services.http-target = {
      wantedBy = ["multi-user.target"];
      script = ''
        exec ${pkgs.python3}/bin/python3 -m http.server 8000 \
          --bind 127.0.0.1 --directory ${targetRoot}
      '';
    };

    systemd.services.http-target-443 = {
      wantedBy = ["multi-user.target"];
      script = ''
        exec ${pkgs.python3}/bin/python3 -m http.server 443 \
          --bind 127.0.0.1 --directory ${targetRoot}
      '';
    };
  };

  testScript = ''
    machine.start()
    machine.wait_for_unit("http-target.service")
    machine.wait_for_unit("http-target-443.service")
    machine.wait_for_open_port(8000)
    machine.wait_for_open_port(443)

    machine.succeed("su - alice -c 'harness-jail-filtered'")
    machine.succeed("su - alice -c 'harness-jail-no-nix-conf'")

    # The runtime read-write path variable only works for opt-in wrappers and
    # is always removed from the sandbox environment.
    machine.succeed("install -d -o alice /home/alice/runtime-rw")
    machine.succeed("echo runtime > /home/alice/runtime-rw/marker && chown alice /home/alice/runtime-rw/marker")
    machine.succeed("su - alice -c 'harness-jail-runtime-allowed'")
    machine.succeed("test -f /home/alice/runtime-rw/written-inside")
    machine.succeed("su - alice -c 'harness-jail-runtime-ignored'")

    # Cleanup must remove the host-side proxy processes and their runtime
    # directory once the harness exits.
    machine.succeed("! pgrep -u alice -x tinyproxy")
    machine.succeed("! pgrep -u alice -x socat")
    machine.succeed("test -z \"$(find /tmp /run/user -maxdepth 2 -name 'harness-jail-proxy.*' 2>/dev/null)\"")
  '';
}

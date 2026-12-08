{
  self,
  pkgs,
  ...
}:
pkgs.testers.nixosTest {
  name = "nixos-harness-network-filter";

  nodes.machine = {pkgs, ...}: let
    targetRoot = pkgs.writeTextDir "index.html" "allowed\n";
  in {
    imports = [
      self.nixosModules.harness-jail
    ];

    virtualisation = {
      memorySize = 2048;
      cores = 2;
    };

    environment.systemPackages = [pkgs.findutils pkgs.procps];

    users.users.alice = {
      isNormalUser = true;
      home = "/home/alice";
    };

    # All names resolve to the same local HTTP server. The filter must
    # distinguish them by hostname even though the port is identical.
    networking.hosts."127.0.0.1" = ["allowed.test" "denied.test" "sub.allowed.test"];

    systemd.services.http-target = {
      wantedBy = ["multi-user.target"];
      script = ''
        exec ${pkgs.python3}/bin/python3 -m http.server 8000 \
          --bind 127.0.0.1 --directory ${targetRoot}
      '';
    };

    # Used to verify that CONNECT is limited to networkFilter.connectPorts.
    # Plain HTTP inside the tunnel is enough; no TLS is needed here.
    systemd.services.http-target-443 = {
      wantedBy = ["multi-user.target"];
      script = ''
        exec ${pkgs.python3}/bin/python3 -m http.server 443 \
          --bind 127.0.0.1 --directory ${targetRoot}
      '';
    };

    services.harness-jail = {
      enable = true;
      daemon = false;
      package = pkgs.writeShellScriptBin "network-filter-check" ''
        set -eu

        test "$(curl -fsS http://allowed.test:8000/)" = "allowed"
        test "$(curl -fsS http://sub.allowed.test:8000/)" = "allowed"
        test "$(curl -sS -o /dev/null -w '%{http_code}' http://denied.test:8000/)" = "403"

        # Matching is case-sensitive: the same host with different case is
        # not covered by the lowercase pattern.
        test "$(curl -sS -o /dev/null -w '%{http_code}' http://ALLOWED.test:8000/)" = "403"

        # CONNECT is restricted to networkFilter.connectPorts (default 443).
        test "$(curl --proxytunnel -fsS http://allowed.test:443/)" = "allowed"

        if curl --proxytunnel -fsS http://allowed.test:8000/ >/dev/null 2>/tmp/connect-denied.err; then
          echo "CONNECT to a port outside connectPorts unexpectedly succeeded" >&2
          exit 1
        fi
        grep -q '403' /tmp/connect-denied.err

        # Without the proxy there is no route out of the sandbox, even to the
        # local server's address.
        if curl --noproxy '*' -fsS --max-time 5 http://allowed.test:8000/ >/dev/null 2>&1; then
          echo "direct network access unexpectedly succeeded" >&2
          exit 1
        fi

        # NO_PROXY defaults to loopback. A service started inside the sandbox
        # must be reachable directly, without going through the host proxy.
        ${pkgs.python3}/bin/python3 -m http.server 9000 \
          --bind 127.0.0.1 --directory ${targetRoot} >/dev/null 2>&1 &
        local_http_pid=$!
        trap 'kill "$local_http_pid" 2>/dev/null || true' EXIT
        for _ in {1..100}; do
          if curl -fsS --max-time 1 http://127.0.0.1:9000/ >/dev/null 2>&1; then
            break
          fi
          sleep 0.05
        done
        test "$(curl -fsS http://127.0.0.1:9000/)" = "allowed"
        kill "$local_http_pid"
        wait "$local_http_pid" 2>/dev/null || true
        trap - EXIT

        # Bypassing loopback must reach the sandbox namespace, not the host's
        # 127.0.0.1:8000 server.
        if curl -fsS --max-time 2 http://127.0.0.1:8000/ >/dev/null 2>&1; then
          echo "host loopback unexpectedly reachable through NO_PROXY" >&2
          exit 1
        fi

        # Only the proxy socket is mounted into the sandbox; the proxy
        # configuration and logs stay on the host.
        test "$(ls -A /run/harness-jail)" = "proxy.sock"
        test ! -e /run/harness-jail/tinyproxy.conf
        test ! -e /run/harness-jail/tinyproxy.log
        test ! -e /run/harness-jail/bridge.log

        # The proxy relay must be a supervisor, not a background child of this
        # process: a bare `wait` here would otherwise block forever on socat.
        wait
      '';
      command = "network-filter-check";
      enableNetwork = true;
      networkFilter.patterns = ["allowed.test" "*.allowed.test"];
    };
  };

  testScript = ''
    machine.start()
    machine.wait_for_unit("http-target.service")
    machine.wait_for_unit("http-target-443.service")
    machine.wait_for_open_port(8000)
    machine.wait_for_open_port(443)
    machine.succeed("su - alice -c 'harness'")

    # Cleanup must remove the host-side proxy processes and their runtime
    # directory once the harness exits.
    machine.succeed("! pgrep -u alice -x tinyproxy")
    machine.succeed("! pgrep -u alice -x socat")
    machine.succeed("test -z \"$(find /tmp /run/user -maxdepth 2 -name 'harness-jail-proxy.*' 2>/dev/null)\"")
  '';
}

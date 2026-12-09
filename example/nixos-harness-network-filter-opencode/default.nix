{
  self,
  pkgs,
  ...
}:
pkgs.testers.nixosTest {
  name = "nixos-harness-network-filter-opencode";

  nodes.machine = {pkgs, ...}: let
    # The provider URL uses a name resolved by the host-side proxy, exactly
    # like a real host-local LiteLLM instance. The sandbox never resolves it
    # itself: it only sends the name to the proxy.
    opencodeConfig = pkgs.writeText "opencode.jsonc" ''
      {
        "$schema": "https://opencode.ai/config.json",
        "provider": {
          "stub": {
            "npm": "@ai-sdk/openai-compatible",
            "name": "Stub LiteLLM",
            "options": {
              "baseURL": "http://litellm.test:4000/v1",
              "apiKey": "sk-test",
              "timeout": 15000,
              "headerTimeout": 5000
            },
            "models": {
              "integration-model": { "name": "integration-model" }
            }
          }
        },
        "model": "stub/integration-model"
      }
    '';

    # Wrap the real opencode binary so the test also checks that the backend
    # is unreachable directly and reachable through the proxy before running
    # the actual client.
    opencodeFiltered = pkgs.writeShellScriptBin "opencode-filter-check" ''
      set -eu

      if ${pkgs.curl}/bin/curl -fsS --max-time 2 --noproxy '*' \
          http://litellm.test:4000/v1/models >/dev/null 2>&1; then
        echo "direct access to the host-local backend unexpectedly succeeded" >&2
        exit 1
      fi

      ${pkgs.curl}/bin/curl -fsS --max-time 10 \
        http://litellm.test:4000/v1/models >/dev/null

      exec ${pkgs.opencode}/bin/opencode "$@"
    '';
  in {
    imports = [
      self.nixosModules.harness-jail
    ];

    virtualisation = {
      memorySize = 2048;
      cores = 2;
    };

    environment.systemPackages = [pkgs.curl pkgs.coreutils];

    users.users.alice = {
      isNormalUser = true;
      home = "/home/alice";
    };

    networking.hosts."127.0.0.1" = ["litellm.test"];

    # Host-local service that stands in for LiteLLM. Keeping it a minimal
    # OpenAI-compatible stub makes the check hermetic while still exercising
    # the real opencode HTTP client through the real proxy chain.
    systemd.services.fake-litellm = {
      wantedBy = ["multi-user.target"];
      after = ["network.target"];
      serviceConfig = {
        ExecStart = "${pkgs.python3}/bin/python3 ${./fake-litellm.py} --host 127.0.0.1 --port 4000";
        Restart = "on-failure";
      };
    };

    systemd.tmpfiles.rules = [
      "d /home/alice/.config 0700 alice users -"
      "d /home/alice/.config/opencode 0700 alice users -"
      "C /home/alice/.config/opencode/opencode.jsonc 0600 alice users - ${opencodeConfig}"
    ];

    services.harness-jail = {
      enable = true;
      daemon = false;
      package = opencodeFiltered;
      command = "opencode-filter-check";
      args = [
        "--standalone"
        "run"
        "--format"
        "json"
        "-m"
        "stub/integration-model"
        "ping"
      ];
      enableNetwork = true;
      networkFilter.patterns = ["litellm.test"];
      clearEnv = true;
      homeDir = "/home/alice";
    };
  };

  testScript = ''
    machine.start()
    machine.wait_for_unit("fake-litellm.service")
    machine.wait_for_open_port(4000)

    # The sandbox resolver is not consulted for proxied requests, but the
    # host-side proxy resolves this name to the local backend. The wrapper
    # also proves the backend is unreachable directly and reachable through
    # the proxy before opencode runs.
    #
    # The default NO_PROXY loopback entries must keep opencode's own local
    # server usable: with --standalone, a missing loopback exclusion would
    # route that connection through the proxy and fail.
    output = machine.succeed("timeout 120 su - alice -c 'harness'")
    assert "integration-ok" in output, output
  '';
}

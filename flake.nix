{
  description = ''
    Harness jail modules. For NixOS / Home manager / Devenv.
    Opinionated way to run a harness on Nix, with utilities.
  '';

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    pyproject-nix = {
      url = "github:pyproject-nix/pyproject.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    uv2nix = {
      url = "github:pyproject-nix/uv2nix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.pyproject-nix.follows = "pyproject-nix";
    };
    pyproject-build-systems = {
      url = "github:pyproject-nix/build-system-pkgs";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.pyproject-nix.follows = "pyproject-nix";
      inputs.uv2nix.follows = "uv2nix";
    };
  };

  outputs = {
    self,
    nixpkgs,
    home-manager,
    pyproject-nix,
    uv2nix,
    pyproject-build-systems,
    ...
  }: let
    supportedSystems = ["x86_64-linux" "aarch64-linux" "aarch64-darwin"];
    forAllSystems = f:
      nixpkgs.lib.genAttrs supportedSystems (system:
        f {
          inherit system;
          pkgs = import nixpkgs {inherit system;};
        });
  in {
    devShells = forAllSystems ({pkgs, ...}: {
      updateShell = pkgs.mkShell {
        packages = [
          pkgs.curl
          pkgs.jq
          pkgs.nix
          pkgs.nodejs_latest
          pkgs.python3
          pkgs.uv
        ];
        shellHook = ''
          echo "Launch update commands here."
          find . -name 'update.sh' -print
        '';
        NIX_SHELL_PRESERVE_ENVIRONMENT = ["HOME"];
      };
    });

    packages = forAllSystems ({pkgs, ...}:
      {
        copilot = pkgs.callPackage ./packages/copilot {};
        headroom = pkgs.callPackage ./packages/headroom {};
      }
      // nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
        litellm = pkgs.callPackage ./packages/litellm {
          inherit uv2nix pyproject-nix pyproject-build-systems;
        };
      });

    checks = forAllSystems ({pkgs, ...}: let
      networkFilter = import ./modules/harness/network-filter.nix {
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
    in
      nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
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
            }).proxyEnv.NO_PROXY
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
            }).proxyEnv.NO_PROXY
          } = ""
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
        nixos-harness-network-filter = pkgs.callPackage ./example/nixos-harness-network-filter {inherit self;};
        nixos-harness-network-filter-opencode = pkgs.callPackage ./example/nixos-harness-network-filter-opencode {inherit self;};
        nixos-harness-one-shot = pkgs.callPackage ./example/nixos-harness-one-shot {inherit self;};
        nixos-headroom = pkgs.callPackage ./example/nixos-headroom {inherit self;};
        nixos-opencode-litellm = pkgs.callPackage ./example/nixos-opencode-litellm {inherit self;};
        home-manager-opencode-litellm = pkgs.callPackage ./example/home-manager-opencode-litellm {
          inherit self home-manager;
        };
      });

    overlays.default = final: prev:
      nixpkgs.lib.optionalAttrs (builtins.elem prev.stdenv.hostPlatform.system supportedSystems) {
        copilot = final.callPackage ./packages/copilot {};
        headroom = final.callPackage ./packages/headroom {};
      }
      // nixpkgs.lib.optionalAttrs (prev.stdenv.hostPlatform.isLinux
        && builtins.elem prev.stdenv.hostPlatform.system supportedSystems) {
        litellm = final.callPackage ./packages/litellm {
          inherit uv2nix pyproject-nix pyproject-build-systems;
        };
      };

    nixosModules = {
      harness-jail = ./modules/harness/nixos.nix;
      headroom = ./modules/headroom/nixos.nix;
      litellm = ./modules/litellm/nixos.nix;
    };

    homeManagerModules = {
      harness-jail = ./modules/harness/home-manager.nix;
      headroom = ./modules/headroom/home-manager.nix;
      litellm = ./modules/litellm/home-manager.nix;
    };

    devenvModules = {
      harness-jail = ./modules/harness/devenv.nix;
      headroom = ./modules/headroom/devenv.nix;
      litellm = ./modules/litellm/devenv.nix;
    };

    formatter = forAllSystems ({pkgs, ...}: pkgs.alejandra);
  };
  nixConfig = {
    extra-substituters = [
      "https://nix-community.cachix.org?priority=31"
      "https://scarisey-public.cachix.org?priority=32"
    ];
    extra-trusted-public-keys = [
      "scarisey-public.cachix.org-1:kabqlCM0Wwd3iOh+C62WQg7vUO7vX3JbKKraSmxr2n8="
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    ];
  };
}

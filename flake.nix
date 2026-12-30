{
  description = ''
    Harness jail module for devenv.
    Opinionated way to run an LLM harness on Nix, inside a Bubblewrap sandbox.
  '';

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = {nixpkgs, ...}: let
    supportedSystems = ["x86_64-linux" "aarch64-linux" "aarch64-darwin"];
    forAllSystems = f:
      nixpkgs.lib.genAttrs supportedSystems (system:
        f {
          inherit system;
          pkgs = import nixpkgs {inherit system;};
        });
  in {
    devShells = forAllSystems (args: import ./nix/devshells.nix args);

    packages = forAllSystems ({pkgs, ...}: {
      copilot = pkgs.callPackage ./nix/packages/copilot {};
      docs = pkgs.callPackage ./nix/packages/docs {};
      template-init = pkgs.callPackage ./nix/packages/template-init {};
    });

    checks = forAllSystems (args: import ./nix/checks.nix args);

    overlays.default = final: prev:
      nixpkgs.lib.optionalAttrs (builtins.elem prev.stdenv.hostPlatform.system supportedSystems) {
        copilot = final.callPackage ./nix/packages/copilot {};
      };

    devenvModules = {
      harness-jail = ./nix/modules/harness/devenv.nix;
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

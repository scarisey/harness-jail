{pkgs, ...}: let
  modules = [
    (import ./network-filter.nix {inherit pkgs;})
    (import ./sandbox.nix {inherit pkgs;})
    (import ./shell.nix {inherit pkgs;})
  ];
in
  builtins.foldl' (acc: module: acc // module) {} modules

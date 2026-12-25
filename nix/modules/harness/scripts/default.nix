{
  lib,
  pkgs,
}: let
  inherit (lib) concatStringsSep replaceStrings;

  renderTemplate = {
    file,
    values ? {},
  }: let
    keys = builtins.attrNames values;
    replacements = map (key: values.${key}) keys;
    patterns = map (key: "@${key}@") keys;
    template = builtins.readFile file;
    rendered = replaceStrings patterns replacements template;
    hasLeftover = (builtins.length (builtins.split "@[A-Z0-9_]+@" rendered)) > 1;
  in
    if hasLeftover
    then throw "unresolved template placeholder in ${toString file}"
    else rendered;

  renderScript = {
    name,
    file,
    values ? {},
  }:
    pkgs.writeShellScript name (renderTemplate {inherit file values;});

  proxyHost = pkgs.writeShellApplication {
    name = "harness-jail-proxy-host";
    runtimeInputs = [pkgs.coreutils pkgs.squid pkgs.socat pkgs.util-linux];
    text = builtins.readFile ./proxy-host.sh;
  };

  proxyRelay = renderScript {
    name = "harness-jail-proxy-relay";
    file = ./proxy-relay.sh;
    values = {
      COREUTILS = "${pkgs.coreutils}/bin";
      SOCAT = "${pkgs.socat}/bin/socat";
    };
  };

  renderInner = values:
    renderScript {
      name = "bwrap-harness-inner";
      file = ./bwrap-inner.sh;
      inherit values;
    };
in {
  inherit
    renderTemplate
    renderScript
    proxyHost
    proxyRelay
    renderInner
    ;
}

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

  # Squid retries only RCODE 2 (SERVFAIL) on another nameserver. Treat
  # other server-side failures (notably REFUSED) as retryable too: a
  # resolver can refuse a query while another configured resolver answers
  # it, and Squid otherwise turns the rejection into a 503 for the client.
  squid = pkgs.squid.overrideAttrs (old: {
    patches =
      (old.patches or [])
      ++ [
        (pkgs.writeText "squid-dns-retry.patch" ''
          --- a/src/dns_internal.cc
          +++ b/src/dns_internal.cc
          @@ -1246,13 +1246,11 @@
                   q->rcode = -n;
                   debugs(78, 3, "idnsGrokReply: error " << rfc1035ErrorMessage(n) << " (" << q->rcode << ")");

          -        if (q->rcode == 2 && (++ q->attempt) < MAX_ATTEMPT) {
          -            /*
          -             * RCODE 2 is "Server failure - The name server was
          -             * unable to process this query due to a problem with
          -             * the name server."
          -             */
          -            debugs(78, 3, "idnsGrokReply: Query result: SERV_FAIL");
          +        // Retry another nameserver on server-side failures. RCODE 3
          +        // (NXDOMAIN) is authoritative; all other error rcodes (e.g. 2
          +        // SERVFAIL and 5 REFUSED) only reflect the answering server.
          +        if (q->rcode != 3 && (++ q->attempt) < MAX_ATTEMPT) {
          +            debugs(78, 3, "idnsGrokReply: Retrying with next nameserver after error " << q->rcode);
                       rfc1035MessageDestroy(&message);
                       idnsSendQuery(q);
                       return;
                   }
        '')
      ];
  });

  proxyHost = pkgs.writeShellApplication {
    name = "harness-jail-proxy-host";
    runtimeInputs = [pkgs.coreutils squid pkgs.socat pkgs.util-linux];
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

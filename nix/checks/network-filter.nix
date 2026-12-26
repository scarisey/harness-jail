{pkgs, ...}: let
  lib = pkgs.lib;
  patternsLib = import ../modules/harness/network-filter/patterns.nix {inherit lib;};
  pathsLib = import ../modules/harness/network-filter/paths.nix {inherit lib;};
  configLib = import ../modules/harness/network-filter/config.nix {inherit lib;};
  mountsLib = import ../modules/harness/network-filter/mounts.nix {inherit lib;};
  squidConfigLib = import ../modules/harness/network-filter/squid-config.nix {inherit lib;};
  networkFilter = import ../modules/harness/network-filter.nix {inherit lib pkgs;};

  filterCfg = {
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

  filterImpl = networkFilter.mk {cfg = filterCfg;};
  filterFile = filterImpl.filterFile;
  expectedFilter = pkgs.writeText "harness-jail-network-filter-expected" ''
    ^example\.com$
    ^.*\.example\.com$
    ^q.\.example\.com$
    ^[ab]c\.example\.com$
    ^[^ab]c\.example\.com$
  '';

  logFilterCfg = {
    enableNetwork = true;
    networkFilter = {
      patterns = ["example.com" "*.example.com"];
      connectPorts = [443 8443];
      noProxy = [];
      logFile = "/var/log/harness-jail/audit.log";
      logMaxFiles = 2;
    };
  };
  logFilterImpl = networkFilter.mk {cfg = logFilterCfg;};
  templateFilter = filterImpl.squidTemplate;
  templateLog = logFilterImpl.squidTemplate;
  hostSetupFile = pkgs.writeText "harness-jail-host-setup" filterImpl.hostSetup;
  hostSetupFileLog = pkgs.writeText "harness-jail-host-setup-log" logFilterImpl.hostSetup;
  proxyHostScript = "${filterImpl.proxyHost}/bin/harness-jail-proxy-host";
  proxyHostScriptLog = "${logFilterImpl.proxyHost}/bin/harness-jail-proxy-host";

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

  logConfigRejected = networkFilterCfg: let
    result = builtins.tryEval ((networkFilter.mk {
      cfg = {
        enableNetwork = true;
        networkFilter = networkFilterCfg;
      };
    }).hostSetup);
  in
    !result.success;

  patternPure = let
    expected = {
      "example.com" = "^example\\.com$";
      "*.example.com" = "^.*\\.example\\.com$";
      "q?.example.com" = "^q.\\.example\\.com$";
      "[ab]c.example.com" = "^[ab]c\\.example\\.com$";
      "[!ab]c.example.com" = "^[^ab]c\\.example\\.com$";
      "[a-z].example" = "^[a-z]\\.example$";
      "a[b" = "^a\\[b$";
      "a]b" = "^a\\]b$";
    };
    matches = builtins.all (name: patternsLib.globToRegex name == expected.${name}) (builtins.attrNames expected);
    invalidRejected =
      (builtins.tryEval (patternsLib.validatePattern "")).success
      == false
      && (builtins.tryEval (patternsLib.validatePattern "bad host")).success == false
      && (builtins.tryEval (patternsLib.validatePattern "bad:443")).success == false
      && (builtins.tryEval (patternsLib.validatePattern longPattern)).success == false;
    validAccepted =
      patternsLib.validatePattern "*.example.com" == "*.example.com";
  in
    matches && invalidRejected && validAccepted;

  pathsPure = let
    masked = pathsLib.maskPathsForRoots {
      roots = ["/tmp/foo" "/"];
      paths = ["/tmp/foo/a" "/tmp/foo/b" "/tmp/bar/c" "/tmp/foo/a"];
      alreadyMasked = ["/tmp/foo/b"];
    };
  in
    pathsLib.normalize "/"
    == "/"
    && pathsLib.normalize "" == "/"
    && pathsLib.normalize "/tmp/foo//" == "/tmp/foo"
    && pathsLib.isWithin "/" "/anything"
    && pathsLib.isWithin "/tmp/foo" "/tmp/foo"
    && pathsLib.isWithin "/tmp/foo/" "/tmp/foo/bar"
    && !(pathsLib.isWithin "/tmp/foo" "/tmp/foo2")
    && masked == ["/tmp/foo/a" "/tmp/bar/c"];

  mountsPure = let
    mounts = [
      (mountsLib.mkBind {
        flag = "--ro-bind";
        src = "/a";
      })
      (mountsLib.mkBind {
        flag = "--ro-bind";
        src = "/b";
        visible = false;
      })
      (mountsLib.mkBind {
        flag = "--bind";
        src = "/c";
      })
    ];
  in
    mountsLib.renderMounts mounts
    == ["--ro-bind" "/a" "/a" "--ro-bind" "/b" "/b" "--bind" "/c" "/c"]
    && mountsLib.visibleRoots mounts == ["/a" "/c"];

  goldenResolved = configLib.resolve {
    cfg = {
      enableNetwork = true;
      networkFilter = {
        patterns = ["example.com" "*.example.com"];
        connectPorts = [443 8443];
        noProxy = [];
        logFile = "/var/log/audit.log";
        logMaxFiles = 2;
      };
    };
  };
  goldenRendered = squidConfigLib.renderSquidConfig {
    resolved = goldenResolved;
    filterFile = "/nix/store/patterns.regex";
    runtime = {
      dir = "/tmp/proxy";
      addr = "127.0.0.1";
      port = "8888";
    };
  };
  goldenActual = pkgs.writeText "harness-jail-squid-config-golden-actual" goldenRendered;
  goldenExpected = pkgs.writeText "harness-jail-squid-config-golden-expected" ''
    http_port 127.0.0.1:8888
    visible_hostname harness-jail
    pid_filename /tmp/proxy/squid.pid
    cache_log /tmp/proxy/cache.log
    cache_store_log none
    coredump_dir /tmp/proxy/cache
    shutdown_lifetime 0 seconds
    cache deny all
    acl readiness dstdomain harness-jail-readiness.invalid
    acl CONNECT method CONNECT
    acl allowed_connect_ports port 443 8443
    acl allowed_hosts dstdom_regex -n "/nix/store/patterns.regex"
    acl mark_denied_connect_port annotate_transaction decision=denied reason=connect_port_not_allowed scheme=https
    acl mark_denied_host_https annotate_transaction decision=denied reason=host_not_allowlisted scheme=https
    acl mark_allowed_https annotate_transaction decision=allowed scheme=https
    acl mark_denied_host_http annotate_transaction decision=denied reason=host_not_allowlisted scheme=http
    acl mark_allowed_http annotate_transaction decision=allowed scheme=http
    http_access deny readiness
    http_access deny CONNECT !allowed_connect_ports mark_denied_connect_port
    http_access deny CONNECT !allowed_hosts mark_denied_host_https
    http_access allow CONNECT allowed_hosts mark_allowed_https
    http_access deny !allowed_hosts mark_denied_host_http
    http_access allow allowed_hosts mark_allowed_http
    http_access deny all
    acl has_request has request
    acl audited note decision
    logformat audit {"timestamp":"%{%Y-%m-%dT%H:%M:%S}tg.%03tuZ","decision":"%"{decision}note","reason":"%"{reason}note","scheme":"%"{scheme}note","host":"%">rd","port":%>rP}
    access_log stdio:/var/log/audit.log logformat=audit rotate=2 on-error=die has_request audited
  '';
in {
  harness-patterns-pure =
    if patternPure
    then
      pkgs.runCommand "harness-patterns-pure" {} ''
        touch $out
      ''
    else throw "pattern pure checks failed";
  harness-paths-pure =
    if pathsPure
    then
      pkgs.runCommand "harness-paths-pure" {} ''
        touch $out
      ''
    else throw "path pure checks failed";
  harness-mounts-pure =
    if mountsPure
    then
      pkgs.runCommand "harness-mounts-pure" {} ''
        touch $out
      ''
    else throw "mount pure checks failed";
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
    grep -Fq 'squid -N -f' ${proxyHostScript}
    grep -Fq 'env -i' ${proxyHostScript}
    grep -Fq 'socat' ${proxyHostScript}
    grep -Fq 'harness-jail-proxy-host start' ${hostSetupFile}
    touch $out
  '';
  harness-network-filter-readiness = pkgs.runCommand "harness-network-filter-readiness" {} ''
    # Both readiness loops must probe the full chain with an HTTP request,
    # not merely wait for a listening socket.
    grep -q 'GET http://%s/ HTTP/1.1' ${proxyHostScript}
    grep -q 'UNIX-CONNECT' ${proxyHostScript}
    grep -q 'GET http://%s/ HTTP/1.1' ${filterImpl.relayScript}
    grep -q 'TCP:127.0.0.1' ${filterImpl.relayScript}
    grep -q 'HTTP/1\.' ${proxyHostScript}
    grep -q 'HTTP/1\.' ${filterImpl.relayScript}
    touch $out
  '';
  harness-network-filter-log-disabled = pkgs.runCommand "harness-network-filter-log-disabled" {} ''
    # Without an audit log Squid must not write an access log; filtering
    # stays active and no audit helper/FIFO is involved.
    grep -Fq 'access_log none' ${templateFilter}
    ! grep -Fq 'logformat audit' ${templateFilter}
    ! grep -Fq 'stdio:' ${templateFilter}
    ! grep -Fq 'audit-helper' ${hostSetupFile}
    ! grep -Fq 'tinyproxy' ${hostSetupFile}
    ! grep -Fq 'tinyproxy' ${proxyHostScript}
    touch $out
  '';
  harness-network-filter-audit-log-config = pkgs.runCommand "harness-network-filter-audit-log-config" {} ''
    grep -Fq 'logformat audit' ${templateLog}
    grep -Fq 'access_log stdio:/var/log/harness-jail/audit.log logformat=audit rotate=2 on-error=die has_request audited' ${templateLog}
    grep -Fq 'acl allowed_connect_ports port 443 8443' ${templateLog}
    grep -Fq 'acl allowed_hosts dstdom_regex -n' ${templateLog}
    grep -Fq 'http_access deny CONNECT !allowed_connect_ports' ${templateLog}
    grep -Fq 'http_access deny all' ${templateLog}
    grep -Fq 'harness-jail-proxy-host preflight' ${hostSetupFileLog}
    grep -Fq 'harness-jail-proxy-host rotate' ${hostSetupFileLog}
    ! grep -Fq 'tinyproxy' ${templateLog}
    ! grep -Fq 'audit-helper' ${hostSetupFileLog}
    ! grep -Fq 'tinyproxy' ${proxyHostScriptLog}
    test ${
      pkgs.lib.escapeShellArg (builtins.concatStringsSep "," logFilterImpl.logPaths)
    } = "/var/log/harness-jail/audit.log,/var/log/harness-jail/audit.log.0,/var/log/harness-jail/audit.log.1"
    touch $out
  '';
  harness-network-filter-audit-log-validation =
    if
      logConfigRejected {
        patterns = [];
        connectPorts = [443];
        noProxy = [];
        logFile = "/tmp/audit.log";
      }
      && logConfigRejected {
        patterns = ["example.com"];
        connectPorts = [443];
        noProxy = [];
        logFile = "audit.log";
      }
      && logConfigRejected {
        patterns = ["example.com"];
        connectPorts = [443];
        noProxy = [];
        logFile = "/";
      }
      && logConfigRejected {
        patterns = ["example.com"];
        connectPorts = [443];
        noProxy = [];
        logFile = "/tmp/audit with space.log";
      }
      && logConfigRejected {
        patterns = ["example.com"];
        connectPorts = [443];
        noProxy = [];
        logFile = "/tmp/audit.log";
        logMaxFiles = -1;
      }
      && !(logConfigRejected {
        patterns = ["example.com"];
        connectPorts = [443];
        noProxy = [];
        logFile = null;
        logMaxFiles = -1;
      })
      && !(logConfigRejected {
        patterns = ["example.com"];
        connectPorts = [443];
        noProxy = [];
        logFile = "/tmp/audit.log";
        logMaxFiles = 2;
      })
      && !(logConfigRejected {
        patterns = ["example.com"];
        connectPorts = [443];
        noProxy = [];
        logFile = "/tmp/audit.log";
        logMaxFiles = 0;
      })
    then
      pkgs.runCommand "harness-network-filter-audit-log-validation" {} ''
        touch $out
      ''
    else throw "network filter audit log validation did not behave as expected";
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
    # The backend proxy must only bind a private loopback address.
    grep -Fq 'addr="127.$((RANDOM % 254 + 1))' ${proxyHostScript}
    grep -Fq 'TCP:"$addr:$port"' ${proxyHostScript}
    grep -Fq 'http_port @PROXY_ADDR@:@PROXY_PORT@' ${templateFilter}
    touch $out
  '';
  harness-network-filter-dynamic-port = pkgs.runCommand "harness-network-filter-dynamic-port" {} ''
    # The relay port must be selected at runtime, not baked into the script.
    ! grep -q '8888' ${proxyHostScript} ${filterImpl.relayScript}
    grep -Fq 'HARNESS_JAIL_PROXY_PORT=' ${hostSetupFile}
    grep -Fq 'port="$((20000 + RANDOM % 40000))"' ${proxyHostScript}
    grep -Fq 'http_port @PROXY_ADDR@:@PROXY_PORT@' ${templateFilter}
    grep -Fq 'TCP-LISTEN:"$proxy_port"' ${filterImpl.relayScript}
    grep -Fq 'TCP:127.0.0.1:"$proxy_port"' ${filterImpl.relayScript}
    touch $out
  '';
  harness-network-filter-squid-config-golden = pkgs.runCommand "harness-network-filter-squid-config-golden" {} ''
    diff -u ${goldenExpected} ${goldenActual}
    touch $out
  '';
}

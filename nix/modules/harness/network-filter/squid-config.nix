{lib}: let
  inherit (lib) concatMapStringsSep concatStringsSep;

  reasons = {
    hostNotAllowlisted = "host_not_allowlisted";
    connectPortNotAllowed = "connect_port_not_allowed";
  };

  # Ordered ACL annotations keep decision/reason/scheme in a stable order.
  annotationRules = [
    {
      name = "mark_denied_connect_port";
      annotations = [
        {
          name = "decision";
          value = "denied";
        }
        {
          name = "reason";
          value = reasons.connectPortNotAllowed;
        }
        {
          name = "scheme";
          value = "https";
        }
      ];
    }
    {
      name = "mark_denied_host_https";
      annotations = [
        {
          name = "decision";
          value = "denied";
        }
        {
          name = "reason";
          value = reasons.hostNotAllowlisted;
        }
        {
          name = "scheme";
          value = "https";
        }
      ];
    }
    {
      name = "mark_allowed_https";
      annotations = [
        {
          name = "decision";
          value = "allowed";
        }
        {
          name = "scheme";
          value = "https";
        }
      ];
    }
    {
      name = "mark_denied_host_http";
      annotations = [
        {
          name = "decision";
          value = "denied";
        }
        {
          name = "reason";
          value = reasons.hostNotAllowlisted;
        }
        {
          name = "scheme";
          value = "http";
        }
      ];
    }
    {
      name = "mark_allowed_http";
      annotations = [
        {
          name = "decision";
          value = "allowed";
        }
        {
          name = "scheme";
          value = "http";
        }
      ];
    }
  ];

  httpAccessRules = [
    {
      action = "deny";
      conditions = ["readiness"];
      annotate = null;
    }
    {
      action = "deny";
      conditions = ["CONNECT" "!allowed_connect_ports"];
      annotate = "mark_denied_connect_port";
    }
    {
      action = "deny";
      conditions = ["CONNECT" "!allowed_hosts"];
      annotate = "mark_denied_host_https";
    }
    {
      action = "allow";
      conditions = ["CONNECT" "allowed_hosts"];
      annotate = "mark_allowed_https";
    }
    {
      action = "deny";
      conditions = ["!allowed_hosts"];
      annotate = "mark_denied_host_http";
    }
    {
      action = "allow";
      conditions = ["allowed_hosts"];
      annotate = "mark_allowed_http";
    }
    {
      action = "deny";
      conditions = ["all"];
      annotate = null;
    }
  ];

  logFormatName = "audit";
  logFormat = ''{"timestamp":"%{%Y-%m-%dT%H:%M:%S}tg.%03tuZ","decision":"%"{decision}note","reason":"%"{reason}note","scheme":"%"{scheme}note","host":"%">rd","port":%>rP}'';

  renderAnnotationRule = rule:
    "acl ${rule.name} annotate_transaction "
    + concatMapStringsSep " " (a: "${a.name}=${a.value}") rule.annotations;

  renderHttpAccessRule = rule:
    "http_access "
    + concatStringsSep " " (
      [rule.action]
      ++ rule.conditions
      ++ lib.optional (rule.annotate != null) rule.annotate
    );

  renderSquidConfig = {
    resolved,
    filterFile,
    runtime ? {},
  }: let
    dir = runtime.dir or "@PROXY_DIR@";
    addr = runtime.addr or "@PROXY_ADDR@";
    port = runtime.port or "@PROXY_PORT@";
    audit = resolved.audit;
    staticLines =
      [
        "http_port ${addr}:${port}"
        "visible_hostname harness-jail"
        "pid_filename ${dir}/squid.pid"
        "cache_log ${dir}/cache.log"
        "cache_store_log none"
        "coredump_dir ${dir}/cache"
        "shutdown_lifetime 0 seconds"
        "cache deny all"
        "acl readiness dstdomain harness-jail-readiness.invalid"
        "acl CONNECT method CONNECT"
      ]
      ++ ["acl allowed_connect_ports port ${concatStringsSep " " (map toString resolved.connectPorts)}"]
      ++ ["acl allowed_hosts dstdom_regex -n \"${toString filterFile}\""]
      ++ map renderAnnotationRule annotationRules
      ++ map renderHttpAccessRule httpAccessRules
      ++ (
        if audit != null
        then [
          "acl has_request has request"
          "acl audited note decision"
          "logformat ${logFormatName} ${logFormat}"
          "access_log stdio:${audit.logFile} logformat=${logFormatName} rotate=${toString audit.maxFiles} on-error=die has_request audited"
        ]
        else ["access_log none"]
      );
  in
    concatStringsSep "\n" staticLines + "\n";
in {
  inherit
    reasons
    annotationRules
    httpAccessRules
    logFormatName
    logFormat
    renderAnnotationRule
    renderHttpAccessRule
    renderSquidConfig
    ;
}

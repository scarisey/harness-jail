{lib}: let
  inherit (lib) any concatStringsSep elem genList optionalString stringToCharacters unique;

  patternsLib = import ./patterns.nix {inherit lib;};

  validateNoProxyEntry = entry:
    if entry == ""
    then throw "services.harness-jail.networkFilter.noProxy must not contain empty strings"
    else if any (c: elem c ["," " " "\t" "\n" "\r" "\v" "\f"]) (stringToCharacters entry)
    then throw "services.harness-jail.networkFilter.noProxy entry '${entry}' contains a comma or whitespace"
    else entry;

  validateLogFile = path:
    if path == "" || path == "/" || builtins.substring 0 1 path != "/"
    then throw "services.harness-jail.networkFilter.logFile must be an absolute file path"
    else if any (c: elem c [" " "\t" "\n" "\r"]) (stringToCharacters path)
    then throw "services.harness-jail.networkFilter.logFile must not contain whitespace"
    else path;

  validateLogMaxFiles = files:
    if !(builtins.isInt files) || files < 0
    then throw "services.harness-jail.networkFilter.logMaxFiles must be a non-negative integer"
    else files;

  resolve = {cfg}: let
    connectPorts = unique cfg.networkFilter.connectPorts;
    rawLogFile = cfg.networkFilter.logFile or null;
    rawLogMaxFiles = cfg.networkFilter.logMaxFiles or 5;
    loggingEnabled = rawLogFile != null;

    enabled =
      if loggingEnabled && cfg.networkFilter.patterns == []
      then throw "services.harness-jail.networkFilter.logFile requires non-empty networkFilter.patterns"
      else if cfg.networkFilter.patterns != [] && !cfg.enableNetwork
      then throw "services.harness-jail.networkFilter.patterns requires services.harness-jail.enableNetwork = true"
      else if cfg.networkFilter.patterns != [] && connectPorts == []
      then throw "services.harness-jail.networkFilter.connectPorts must not be empty: an empty list would allow every CONNECT port"
      else cfg.networkFilter.patterns != [];

    patterns = map patternsLib.validatePattern cfg.networkFilter.patterns;
    regexPatterns = patternsLib.renderRegexLines patterns;
    logFile =
      if loggingEnabled
      then validateLogFile rawLogFile
      else null;
    logMaxFiles =
      if loggingEnabled
      then validateLogMaxFiles rawLogMaxFiles
      else rawLogMaxFiles;
    generationPaths =
      if loggingEnabled
      then genList (index: "${logFile}.${toString index}") logMaxFiles
      else [];
    logPaths =
      if loggingEnabled
      then [logFile] ++ generationPaths
      else [];
    audit =
      if loggingEnabled
      then {
        inherit logFile logMaxFiles generationPaths logPaths;
        paths = logPaths;
        maxFiles = logMaxFiles;
      }
      else null;

    noProxy =
      if enabled
      then map validateNoProxyEntry cfg.networkFilter.noProxy
      else cfg.networkFilter.noProxy;

    noProxyEnv = {
      NO_PROXY = concatStringsSep "," noProxy;
      no_proxy = concatStringsSep "," noProxy;
    };

    proxyEnvNames = [
      "HTTP_PROXY"
      "HTTPS_PROXY"
      "ALL_PROXY"
      "http_proxy"
      "https_proxy"
      "all_proxy"
    ];
  in {
    inherit
      enabled
      loggingEnabled
      connectPorts
      patterns
      regexPatterns
      logFile
      logMaxFiles
      logPaths
      generationPaths
      audit
      noProxy
      noProxyEnv
      proxyEnvNames
      ;
  };
in {
  inherit resolve;
  inherit (patternsLib) validatePattern;
  inherit validateNoProxyEntry validateLogFile validateLogMaxFiles;
}

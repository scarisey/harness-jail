{lib}: let
  inherit (lib) any elem stringLength stringToCharacters;

  maxPatternLength = 255;

  isPatternChar = c:
    (c >= "a" && c <= "z")
    || (c >= "A" && c <= "Z")
    || (c >= "0" && c <= "9")
    || elem c ["-" "." "_" "*" "?" "[" "]" "!"];

  validatePattern = pattern:
    if pattern == ""
    then throw "services.harness-jail.networkFilter.patterns must not contain empty strings"
    else if stringLength pattern > maxPatternLength
    then throw "services.harness-jail.networkFilter.patterns entry '${pattern}' exceeds ${toString maxPatternLength} bytes"
    else if any (c: !(isPatternChar c)) (stringToCharacters pattern)
    then throw "services.harness-jail.networkFilter.patterns entry '${pattern}' contains characters outside A-Za-z0-9._-*?[]! (use punycode for internationalized names)"
    else pattern;

  # Translate the supported fnmatch subset to a regex anchored at both ends.
  # Outside a bracket expression: * -> .*, ? -> ., . -> \., ] -> \].
  # Inside brackets: leading ! becomes ^ (negation); the rest is copied.
  # Patterns are ASCII-only after validation, so byte offsets equal characters.
  globToRegex = pattern: let
    len = stringLength pattern;
    at = index: builtins.substring index 1 pattern;
    findClose = index:
      if index >= len
      then null
      else if at index == "]"
      then index
      else findClose (index + 1);
    go = index:
      if index >= len
      then ""
      else let
        c = at index;
      in
        if c == "["
        then let
          close = findClose (index + 1);
        in
          if close == null
          then "\\[" + go (index + 1)
          else if close == index + 1
          then "\\[\\]" + go (close + 1)
          else let
            first = at (index + 1);
            body = builtins.substring (index + 1) (close - index - 1) pattern;
            klass =
              if first == "!"
              then
                if close == index + 2
                then "\\[!\\]"
                else "[^" + builtins.substring (index + 2) (close - index - 2) pattern + "]"
              else "[" + body + "]";
          in
            klass + go (close + 1)
        else if c == "*"
        then ".*" + go (index + 1)
        else if c == "?"
        then "." + go (index + 1)
        else if c == "."
        then "\\." + go (index + 1)
        else if c == "]"
        then "\\]" + go (index + 1)
        else c + go (index + 1);
  in
    "^" + go 0 + "$";

  renderRegexLines = patterns: map globToRegex patterns;

  renderRegexFile = patterns: let
    lines = renderRegexLines patterns;
  in
    lib.concatStringsSep "\n" lines
    + lib.optionalString (lines != []) "\n";
in {
  inherit
    maxPatternLength
    isPatternChar
    validatePattern
    globToRegex
    renderRegexLines
    renderRegexFile
    ;
}

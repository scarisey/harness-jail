{lib}: let
  inherit (lib) any elem filter removeSuffix unique;

  normalize = path:
    if path == "/" || path == ""
    then "/"
    else let
      stripped = removeSuffix "/" path;
    in
      if stripped == path
      then path
      else normalize stripped;

  isWithin = root: path: let
    normalized = normalize root;
  in
    normalized == "/" || path == normalized || lib.hasPrefix "${normalized}/" path;

  maskPathsForRoots = {
    roots,
    paths,
    alreadyMasked ? [],
  }:
    unique (filter (
        path: any (root: isWithin root path) roots && !(elem path alreadyMasked)
      )
      paths);
in {
  inherit normalize isWithin maskPathsForRoots;
}

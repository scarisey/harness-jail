{lib}: let
  inherit (lib) concatMap filter optionalString;

  mkMount = {
    flag,
    src,
    dst ? src,
    visible ? true,
    name ? null,
    comment ? null,
  }: {
    inherit flag src dst visible name comment;
  };

  renderMount = m: [m.flag m.src m.dst];

  renderMounts = mounts: concatMap renderMount mounts;

  visibleRoots = mounts: map (m: m.dst) (filter (m: m.visible) mounts);

  # Convenience builders for common flag forms while keeping the record model.
  mkBind = {
    flag,
    src,
    dst ? src,
    visible ? true,
  }:
    mkMount {inherit flag src dst visible;};

  mkBindTry = {
    flag,
    path,
    visible ? true,
  }:
    mkMount {
      inherit flag visible;
      src = path;
      dst = path;
    };

  mkSymlink = {
    src,
    dst,
  }:
    mkMount {
      flag = "--symlink";
      inherit src dst;
      visible = false;
    };
in {
  inherit
    mkMount
    renderMount
    renderMounts
    visibleRoots
    mkBind
    mkBindTry
    mkSymlink
    ;
}

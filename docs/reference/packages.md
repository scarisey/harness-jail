# Packages and overlay

The flake exposes `packages.<system>.copilot` and an overlay adding `copilot`:

```nix
{
  overlays = [ inputs.harness-jail.overlays.default ];
  packages = [ pkgs.copilot ];
}
```

`copilot` is unfree. Enable it with `nixpkgs.config.allowUnfree = true`, or set
`NIXPKGS_ALLOW_UNFREE=1` when building it directly.

Build it with:

```sh
NIXPKGS_ALLOW_UNFREE=1 nix build --impure .#copilot
```

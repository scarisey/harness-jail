# Design

## Context

See proposal.md - Why. The repository already contains an 847-line `README.md` whose `##` sections map cleanly onto manual chapters, and a flake that pins every project tool (`nix/devshells.nix` exposes `devenv`, `openspec`, `opencode`, etc.). CI lives in `.github/workflows/` (`build.yml`, `update.yml`, `report-status.yml`). The repository is Apache-2.0 licensed and public at `github.com/scarisey/harness-jail`.

Constraints:
- Toolchain versions must be pinned through Nix, not installed ad hoc by CI.
- The docs build must fail on broken internal links to prevent content rot.
- There is no existing `docs/` directory or site generator configuration.

## Goals / Non-Goals

**Goals:**
- Publish a browsable, searchable multi-page manual at `https://scarisey.github.io/harness-jail/`.
- Make the docs site the single source of truth for detailed content; README becomes a short funnel.
- Keep docs build reproducible via a flake output and deployable from GitHub Actions.

**Non-Goals:**
- Versioned documentation (e.g. per release) or a custom domain.
- Auto-generating the module options reference from `nix/modules/harness/options.nix` (deferred).
- Translating the manual to French or adding the internal `REVIEW.fr.md` to the site.
- Any change to the sandbox module, wrapper, network filter, or packages.

## Decisions

### Generator: MkDocs Material

Use `mkdocs-material` with `mkdocs`. Alternatives considered:
- **mdBook**: single binary and Nix-native, but plainer theme and a stricter `SUMMARY.md` workflow; README markdown would need more restructuring.
- **Docusaurus / Starlight / VitePress**: richer UI and versioning, but bring a Node toolchain and heavier build for a WIP project that does not need versioned docs.
- **Jekyll / Just the Docs**: native GitHub Pages build, less control over rendering and no Nix-pinned build.

MkDocs Material uses standard Markdown, has built-in search, light/dark palette, admonitions, and is available in nixpkgs as `pkgs.python3Packages.mkdocs-material` alongside `pkgs.mkdocs`.

### Site source layout and navigation

`mkdocs.yml` at repo root, `docs_dir: docs`, `site_name: harness-jail`, `site_url: https://scarisey.github.io/harness-jail/`, `repo_url: https://github.com/scarisey/harness-jail`, `strict: true`.

Page mapping from README sections:

| Nav entry | File | README source |
| --- | --- | --- |
| Home | `docs/index.md` | `What it does`, `Requirements` (condensed) |
| Getting started -> Installation | `docs/getting-started/installation.md` | `Quick start` |
| Getting started -> Copier template | `docs/getting-started/copier.md` | `Copier template` |
| Getting started -> Examples | `docs/getting-started/examples.md` | `Examples` |
| Concepts -> Sandbox | `docs/concepts/sandbox.md` | `How the sandbox works` (wrapper, runtime paths, home/state, mounts, env, default tools) |
| Concepts -> Network filtering | `docs/concepts/network-filter.md` | `Network and certificates`, `Network URL audit log` |
| Concepts -> Devshell inside the sandbox | `docs/concepts/devenv-shell.md` | `Using devenv shell inside the sandbox` |
| Guides -> Recipes | `docs/guides/recipes.md` | `Recipes` (one page with anchored sections for now) |
| Reference -> Module options | `docs/reference/options.md` | `Module reference` |
| Reference -> Packages and overlay | `docs/reference/packages.md` | `Packages and overlay` |
| Troubleshooting | `docs/troubleshooting.md` | `Troubleshooting` |
| Development | `docs/development.md` | `Development` |

Explicit `nav` keeps ordering stable. Material features enabled: search highlight/suggest, light/dark palette, `navigation.sections`, `navigation.top`, `toc.follow`, `content.code.copy`, `content.action.edit`, `content.action.view`. Markdown extensions: admonition, `pymdownx.details`, `pymdownx.superfences`, tables, attr_list, toc permalink.

No `plugins` beyond the bundled search. `REVIEW.fr.md` is outside `docs_dir` and therefore never published.

### README becomes a funnel

Keep a ~100-line `README.md`: project pitch, what the sandbox default-does table, requirements, minimal quick-start snippet, links to the published manual sections and examples. Detailed prose moves to `docs/`. This trades existing GitHub README anchor links for site pages; acceptable for a WIP project.

### Nix packaging

- Add `mkdocs` + `python3Packages.mkdocs-material` to the default devShell packages so `mkdocs serve` works locally.
- Add a `docs` package output in `flake.nix` (per supported system) that runs `mkdocs build --strict` in a derivation and emits the `site/` directory. Implementation can use `pkgs.runCommand`/`stdenv.mkDerivation` with `PATH` containing `mkdocs` and the Material package, copying `docs/` and `mkdocs.yml` into a temp source and writing to `$out`.
- CI builds this output with Nix so the pinned toolchain is the only one used.

### GitHub Pages deployment

New `.github/workflows/docs.yml`:
- Triggers: `push` to `main` (paths: `docs/**`, `mkdocs.yml`, `flake.nix`, `flake.lock`) and `workflow_dispatch`.
- Permissions: `contents: read`, `pages: write`, `id-token: write`; `environment: github-pages`.
- Steps: checkout, install Nix (same pattern as `build.yml`), `nix build --impure --accept-flake-config .#docs`, `actions/configure-pages`, `actions/upload-pages-artifact` with `path` set to the built site, `actions/deploy-pages`.
- Concurrency group for `pages` with `cancel-in-progress: false` so deployments do not race.

Also run the docs build on pull requests (in `docs.yml` or as a step in `build.yml`) so broken links fail before merge. Repository Pages source must be set to "GitHub Actions" once (manual repo setting, not code).

### Options reference

Write `docs/reference/options.md` by hand for now, sourced from `nix/modules/harness/options.nix` descriptions and defaults. Auto-generation with `nixosOptionsDoc` requires evaluating a devenv module outside devenv, which is a separate spike.

## Risks / Trade-offs

- **Docs drift from module behavior** -> `mkdocs build --strict` catches broken links, and PR CI runs the docs build; options reference changes are reviewed with module changes.
- **`mkdocs-material` theme files and search index need network-free assets** -> Material ships all JS/CSS locally in the Python package; verify no external CDN fetches by building offline.
- **Python package set bloat in the flake** -> only the docs output and devShell pull Material; runtime packages are unaffected.
- **Broken README anchor links elsewhere (templates, docs, issues)** -> Quick-start compatibility: keep README `#quick-start` and `#copier-template` sections with their headings, and add a short migration note only if needed.
- **GitHub Pages setup is manual** -> document the one-time repo setting in `docs/development.md`; deployment workflow fails clearly if Pages is not configured.
- **Recipes page grows long** -> each recipe is a heading with a stable anchor; split into separate files later if it becomes unwieldy.

## Migration Plan

1. Add `docs/` content by moving README sections and rewriting cross-links to site-relative paths.
2. Shrink `README.md` to the funnel and link to the published site.
3. Add `mkdocs.yml`, flake docs output, and devShell tools; verify `nix build .#docs`.
4. Add `docs.yml` workflow and a PR docs build check; enable Pages source "GitHub Actions" in repo settings.
5. Rollback: revert the change; the README remains in git history at its full length and no runtime artifacts are affected.

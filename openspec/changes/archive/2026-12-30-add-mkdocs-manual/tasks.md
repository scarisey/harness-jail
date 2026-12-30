# Tasks

## 1. Scaffold the MkDocs site and Nix tooling

- [x] 1.1 Create `mkdocs.yml` at the repository root with `site_name: harness-jail`, `site_url: https://scarisey.github.io/harness-jail/`, `repo_url`, `docs_dir: docs`, `strict: true`, explicit `nav`, Material palette/features, and the planned Markdown extensions; verify `mkdocs build --strict` accepts the config once `docs/index.md` exists.
- [x] 1.2 Add `mkdocs` and `pkgs.python3Packages.mkdocs-material` to the default devShell in `nix/devshells.nix`; verify `nix develop --command mkdocs --version` succeeds.
- [x] 1.3 Add a `.#docs` package output in `flake.nix` that copies `docs/` and `mkdocs.yml` into a build directory and runs `mkdocs build --strict`, outputting the built site; verify `nix build .#docs` succeeds and `result/index.html` exists.

## 2. Migrate manual content

- [x] 2.1 Write `docs/index.md` (pitch, what the sandbox does by default, requirements, install teaser, links to manual sections) and verify it renders under `nix build .#docs` with no broken links.
- [x] 2.2 Write the Getting started pages (`docs/getting-started/installation.md`, `copier.md`, `examples.md`) from the README's `Quick start`, `Copier template`, and `Examples` sections; verify each is listed in `nav` and links to the next page resolve under strict build.
- [x] 2.3 Write the Concepts pages (`docs/concepts/sandbox.md`, `network-filter.md`, `devenv-shell.md`) from `How the sandbox works` and `Using devenv shell inside the sandbox`, preserving tables, code blocks, and the audit log details; verify `nix build .#docs` passes strict link checks and diagrams/code fences render as blocks.
- [x] 2.4 Write `docs/guides/recipes.md` with all recipes as anchored sections from the README's `Recipes` section; verify every recipe heading has a stable anchor reachable from the page's local table of contents.
- [x] 2.5 Write the Reference pages (`docs/reference/options.md`, `packages.md`) from the README's `Module reference` and `Packages and overlay` sections, cross-checking option names and defaults against `nix/modules/harness/options.nix`; verify every option attribute in `options.nix` appears in the page.
- [x] 2.6 Write `docs/troubleshooting.md` and `docs/development.md` from the README's `Troubleshooting` and `Development` sections, including the one-time GitHub Pages setting ("Source: GitHub Actions") in Development; verify strict build succeeds and internal cross-links resolve.
- [x] 2.7 Verify `REVIEW.fr.md` and other non-docs files are absent from `result/` after `nix build .#docs`, and that the built site has no external CDN asset URLs in its HTML.

## 3. Shrink README to a funnel

- [x] 3.1 Replace `README.md` with a concise funnel (~100 lines): pitch, what the sandbox does by default, requirements, minimal quick-start snippet, and links to the published manual sections and examples; verify no detailed sections remain duplicated and that the README renders on GitHub.
- [x] 3.2 Verify every link in the new README points to an existing heading on the live site path (`https://scarisey.github.io/harness-jail/...`) or an existing repository file, and keep `## Quick start` and `## Copier template` headings if any external links depend on them.

## 4. GitHub Pages CI and PR check

- [x] 4.1 Add `.github/workflows/docs.yml` triggered on `push` to `main` for `docs/**`, `mkdocs.yml`, `flake.nix`, `flake.lock` plus `workflow_dispatch`, with `pages: write`/`id-token: write`, `github-pages` environment, a `pages` concurrency group, Nix build of `.#docs`, and `actions/configure-pages`/`upload-pages-artifact`/`deploy-pages`; verify the YAML is valid and the workflow mirrors the Nix install pattern in `.github/workflows/build.yml`.
- [x] 4.2 Add a docs build step to the pull-request path (run `nix build --impure --accept-flake-config .#docs` in `docs.yml` or `build.yml`); verify the step's command is the same one used locally and would fail on a deliberately broken internal link.
- [x] 4.3 Verify the full local integration: `nix fmt -- --check .`, `nix build .#docs`, and `nix flake check --impure --accept-flake-config --no-build` all succeed; confirm `nix eval .#docs.name` (or the package attribute path used) resolves.

## Workflow follow-up

- Enable GitHub Pages with "Source: GitHub Actions" in the repository settings before merging, then confirm the first `docs.yml` run deploys the site at `https://scarisey.github.io/harness-jail/`.
- Archive this change after implementation and verification are complete.

# Proposal

## Why

The repository's only documentation is an 847-line README that mixes quick start, sandbox internals, recipes, module reference, troubleshooting, and development notes. It is hard to navigate as a manual and cannot be browsed or searched as a site. Publishing a multi-page MkDocs Material manual gives users a structured, searchable reference while shrinking the README to a short funnel and avoiding duplicated content.

## What Changes

- Add a MkDocs Material documentation site under `docs/` with `mkdocs.yml` at the repository root, built with `strict: true`.
- Reorganize the README content into a multi-page manual:
  - Home (pitch, defaults overview, install teaser)
  - Getting started (installation, copier template, examples)
  - Concepts (sandbox, network filtering, running `devenv shell` inside the sandbox)
  - Guides (recipes)
  - Reference (module options, packages and overlay)
  - Troubleshooting
  - Development
- Shrink `README.md` to a concise funnel (pitch, quick start, link to the manual) so the docs site is the single source of truth for detailed content.
- Package the MkDocs toolchain through the flake: a `.#docs` build output that runs `mkdocs build --strict`, and `mkdocs` in the devShell for `mkdocs serve`.
- Add a GitHub Actions workflow (`docs.yml`) that builds the site with Nix and deploys it to GitHub Pages on pushes to `main` and manual dispatch; run the docs build in PR CI as well.
- Write the module options reference manually for now; automated generation from `nix/modules/harness/options.nix` is deferred to a later change.

## Capabilities

### New Capabilities

None. This is a pure documentation and tooling change with no spec-level runtime behavior changes; the change opts out of specs via `skip_specs: true`.

### Modified Capabilities

None.

## Impact

- New: `mkdocs.yml`, `docs/**`, `.github/workflows/docs.yml`
- Modified: `README.md` (shrunk to a funnel), `flake.nix` (docs package output and devShell package), possibly `.github/workflows/build.yml` (docs build check)
- No changes to the sandbox module, network filter, packages, or their runtime behavior.

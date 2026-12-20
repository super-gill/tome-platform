# tome-platform

The **root platform** for all TOME static documentation sites.

TOME is a single-page Markdown documentation viewer (HTML + JS + CSS, no build
step). This repository holds the *platform* only: the engine, styles, libraries
and tools that every TOME site shares. It contains no real content.

## How the family fits together

```
tome-platform   <- this repo: the shared platform (root)
  |  platform changes flow downward via update.sh / update.ps1
  +-- tome-helpdeskoperations   (instance: Digital Origin helpdesk operations docs)
  +-- tome-personal      (instance: personal books)
  +-- ...any future site
```

Each instance is its own repository. An instance = the platform + its own
content and branding. Instances never edit platform files directly; they pull
them from here.

## Platform vs. content

`update.sh` / `update.ps1` download every file in this repo **except** the
protected per-instance paths:

| Synced from root (platform) | Protected per-instance (content) |
|---|---|
| `index.html`, `index.js`, `styles.css` | `Books/` |
| `libs/`, `tools/` | `tome.json` |
| `digitalOranges.svg`, `version.json` | `export-branding/` |
| `update.sh`, `update.ps1` | `README.md`, `.gitignore` |

## Making a platform change

1. Edit the platform files here.
2. Bump `version.json` (e.g. `v2.10.0` -> `v2.11.0`).
3. Commit and push.
4. In each instance, run `bash update.sh` (or `update.ps1` on Windows). The
   updater detects the higher version, backs up the old files to
   `.update-backup/`, and pulls the new platform. Content is untouched.
   Platform files that were removed upstream are removed from the instance
   too (tracked in `.tome-platform-files`, which the instance should commit).
   The updater never downgrades unless run with `--force` / `-Force`.
5. Review with `git status`, then commit and push the instance.

If the platform repo is private, set `TOME_GITHUB_TOKEN` to a token with read
access before running the updater.

**Upgrading an instance from v2.10.0 or older:** the old updater does not
protect `README.md` or `.gitignore`. Either download the new `update.sh` /
`update.ps1` from this repo into the instance first, or after updating run
`git checkout -- README.md .gitignore` to restore the instance's own copies.

## Creating a new site

Copy this repo, replace `Books/` and `tome.json` with your own content and
branding, point `update.sh`/`update.ps1` `REPO` at `super-gill/tome-platform`
(already set), and push it as a new repository.

Current platform version: **v2.10.1**

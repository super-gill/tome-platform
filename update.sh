#!/usr/bin/env bash
# TOME Platform Updater
# Fetches the full repo tree from GitHub and downloads everything that isn't
# user data. New platform files in future versions are picked up automatically,
# and platform files removed upstream are removed here too.
# Usage: bash update.sh [--force]
#
# If the platform repo is private, set TOME_GITHUB_TOKEN to a GitHub token
# with read access to it before running.

set -euo pipefail

REPO="super-gill/tome-platform"
BRANCH="main"
BASE_URL="https://raw.githubusercontent.com/${REPO}/${BRANCH}"
TREE_URL="https://api.github.com/repos/${REPO}/git/trees/${BRANCH}?recursive=1"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Records which files the last update installed, so files that are later
# removed from the platform can be removed here as well. Commit it.
MANIFEST=".tome-platform-files"

# User data: these paths are NEVER overwritten or deleted.
# Everything else in the repo is considered platform and will be updated.
PROTECTED=(
  "Books/"
  "tome.json"
  "export-branding/"
  "README.md"
  ".gitignore"
  "${MANIFEST}"
)

FORCE=false
[[ "${1:-}" == "--force" ]] && FORCE=true

# --- Helpers ---

log()  { printf "\033[1;34m[TOME]\033[0m %s\n" "$1"; }
warn() { printf "\033[1;33m[WARN]\033[0m %s\n" "$1"; }
err()  { printf "\033[1;31m[ERR]\033[0m %s\n" "$1" >&2; }

download() {
  local url="$1" dest="$2"
  if command -v curl &>/dev/null; then
    if [[ -n "${TOME_GITHUB_TOKEN:-}" ]]; then
      curl -fsSL -H "Authorization: token ${TOME_GITHUB_TOKEN}" "$url" -o "$dest"
    else
      curl -fsSL "$url" -o "$dest"
    fi
  elif command -v wget &>/dev/null; then
    if [[ -n "${TOME_GITHUB_TOKEN:-}" ]]; then
      wget -q --header="Authorization: token ${TOME_GITHUB_TOKEN}" -O "$dest" "$url"
    else
      wget -qO "$dest" "$url"
    fi
  else
    err "Neither curl nor wget found. Install one and retry."
    exit 1
  fi
}

is_protected() {
  local path="$1"
  for p in "${PROTECTED[@]}"; do
    # Directory rule: protect anything inside it
    if [[ "$p" == */ ]] && [[ "$path" == "${p}"* ]]; then
      return 0
    fi
    # Exact file match
    if [[ "$path" == "$p" ]]; then
      return 0
    fi
  done
  return 1
}

# Prints the "version" value from a version.json file (portable, no grep -P).
read_version() {
  sed -nE 's/.*"version"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$1" | head -n 1
}

# Returns 0 if version $1 is strictly newer than version $2 (e.g. v2.11.0 > v2.10.0).
version_gt() {
  local a="${1#v}" b="${2#v}" i x y
  local -a A B
  IFS=. read -r -a A <<< "$a"
  IFS=. read -r -a B <<< "$b"
  for i in 0 1 2 3; do
    x="${A[$i]:-0}"; y="${B[$i]:-0}"
    x="${x//[!0-9]/}"; y="${y//[!0-9]/}"
    x="${x:-0}"; y="${y:-0}"
    if (( 10#$x > 10#$y )); then return 0; fi
    if (( 10#$x < 10#$y )); then return 1; fi
  done
  return 1
}

main() {
  # --- Version check ---

  log "Checking for updates..."

  TMPDIR_UPDATE=$(mktemp -d)
  trap 'rm -rf "$TMPDIR_UPDATE"' EXIT

  download "${BASE_URL}/version.json" "${TMPDIR_UPDATE}/version.json" || {
    err "Could not download version.json from ${REPO}."
    err "Check your connection. If the platform repo is private, set TOME_GITHUB_TOKEN."
    exit 1
  }

  local REMOTE_VERSION LOCAL_VERSION="(unknown)"
  REMOTE_VERSION=$(read_version "${TMPDIR_UPDATE}/version.json")
  if [[ -f "${SCRIPT_DIR}/version.json" ]]; then
    LOCAL_VERSION=$(read_version "${SCRIPT_DIR}/version.json")
  fi

  log "Local:  ${LOCAL_VERSION}"
  log "Remote: ${REMOTE_VERSION}"

  if [[ "$FORCE" == false ]]; then
    if [[ "$LOCAL_VERSION" == "$REMOTE_VERSION" ]]; then
      log "Already up to date. Use --force to re-download anyway."
      exit 0
    fi
    if [[ "$LOCAL_VERSION" != "(unknown)" ]] && ! version_gt "$REMOTE_VERSION" "$LOCAL_VERSION"; then
      warn "Remote (${REMOTE_VERSION}) is older than local (${LOCAL_VERSION}). Not downgrading."
      warn "Use --force to install the remote version anyway."
      exit 0
    fi
  fi

  # --- Fetch repo tree ---

  log "Fetching file list from GitHub..."

  local TREE_FILE="${TMPDIR_UPDATE}/tree.json"
  download "$TREE_URL" "$TREE_FILE" || {
    err "Could not fetch repository tree."
    exit 1
  }

  # Put each tree entry on its own line, keep blobs (files) only, extract path.
  local -a ALL_FILES=()
  while IFS= read -r line; do
    [[ -n "$line" ]] && ALL_FILES+=("$line")
  done < <(
    tr '{}' '\n\n' < "$TREE_FILE" \
      | grep -E '"type"[[:space:]]*:[[:space:]]*"blob"' \
      | sed -nE 's/.*"path"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p'
  )

  if [[ ${#ALL_FILES[@]} -eq 0 ]]; then
    err "Repository tree was empty or could not be read."
    exit 1
  fi

  # Build list of platform files to download
  local -a PLATFORM_FILES=()
  local SKIPPED=0 path
  for path in "${ALL_FILES[@]}"; do
    if is_protected "$path"; then
      SKIPPED=$((SKIPPED + 1))
    else
      PLATFORM_FILES+=("$path")
    fi
  done

  log "Found ${#PLATFORM_FILES[@]} platform files, ${SKIPPED} user files protected."

  # --- Backup and download ---

  local BACKUP_DIR="${SCRIPT_DIR}/.update-backup"
  rm -rf "$BACKUP_DIR"
  mkdir -p "$BACKUP_DIR"

  backup() {
    local file="$1" src="${SCRIPT_DIR}/$1"
    if [[ -f "$src" ]]; then
      mkdir -p "$(dirname "${BACKUP_DIR}/${file}")"
      cp "$src" "${BACKUP_DIR}/${file}"
    fi
  }

  local -a FAILED=()
  local UPDATED=0 file dest
  for file in "${PLATFORM_FILES[@]}"; do
    dest="${SCRIPT_DIR}/${file}"
    backup "$file"
    mkdir -p "$(dirname "$dest")"

    log "  ${file}"
    # Download to a temp file first so a failed download never leaves a
    # half-written file behind.
    if download "${BASE_URL}/${file}" "${TMPDIR_UPDATE}/dl" && mv "${TMPDIR_UPDATE}/dl" "$dest"; then
      UPDATED=$((UPDATED + 1))
    else
      warn "  Failed: ${file}"
      FAILED+=("$file")
    fi
  done

  # --- Remove files the platform no longer ships ---

  local REMOVED=0
  if [[ ${#FAILED[@]} -eq 0 ]] && [[ -f "${SCRIPT_DIR}/${MANIFEST}" ]]; then
    local old keep p
    while IFS= read -r old; do
      [[ -z "$old" ]] && continue
      is_protected "$old" && continue
      keep=false
      for p in "${PLATFORM_FILES[@]}"; do
        [[ "$p" == "$old" ]] && { keep=true; break; }
      done
      if [[ "$keep" == false ]] && [[ -f "${SCRIPT_DIR}/${old}" ]]; then
        backup "$old"
        rm -f "${SCRIPT_DIR}/${old}"
        log "  removed ${old}"
        REMOVED=$((REMOVED + 1))
      fi
    done < "${SCRIPT_DIR}/${MANIFEST}"
  fi

  # --- Result ---

  echo ""
  echo "─────────────────────────────────────────"
  if [[ ${#FAILED[@]} -gt 0 ]]; then
    printf "\033[1;31m  UPDATE FAILED\033[0m\n"
    echo "─────────────────────────────────────────"
    echo ""
    warn "${UPDATED} files updated, ${#FAILED[@]} failed:"
    for file in "${FAILED[@]}"; do
      err "  ✗ ${file}"
    done
    echo ""
    warn "Previous versions backed up to .update-backup/"
    exit 1
  fi

  printf '%s\n' "${PLATFORM_FILES[@]}" > "${SCRIPT_DIR}/${MANIFEST}"

  printf "\033[1;32m  UPDATE SUCCESSFUL\033[0m\n"
  echo "─────────────────────────────────────────"
  echo ""
  log "${LOCAL_VERSION} → ${REMOTE_VERSION}  (${UPDATED} files updated, ${REMOVED} removed)"
  log "Backup saved to .update-backup/"
  log "Review with 'git status', then commit and push."
}

# Everything runs inside main(), which bash reads in full before running it,
# so this script can safely overwrite itself during an update.
main "$@"
exit 0

#!/usr/bin/env bash
# One command from nothing to pi with the core set:
#
#   curl -fsSL https://raw.githubusercontent.com/voiji/pi-harness/main/bootstrap.sh | bash
#
# It does five things, and stops at the first one that fails:
#   1. checks for curl, tar and python3 (pi-setup is written in python3 and bash)
#   2. installs pi with pi's own installer (https://pi.dev/install.sh) if pi is missing
#   3. puts this kit in ~/.local/share/pi-harness (a fresh copy of the main branch)
#   4. runs `pi-setup core`, which adds the core set to your settings.json and
#      records what it added (policy/pi-packages.core.json, lib/pisetup.py)
#   5. starts pi once to download the packages, then runs `pi-setup doctor`
#
# It changes nothing you already have in pi: pi-setup only adds. To take it back,
# run `~/.local/share/pi-harness/bin/pi-setup undo`, then delete that folder.
#
# Overrides (environment):
#   PI_HARNESS_HOME       where the kit goes (default ${XDG_DATA_HOME:-~/.local/share}/pi-harness)
#   PI_HARNESS_REF        the branch or tag to download (default main)
#   PI_HARNESS_SRC        a local checkout to copy instead of downloading
#   PI_HARNESS_TARBALL    where <ref> is downloaded from (default the GitHub tarball URL)
#   PI_HARNESS_PI_INSTALLER  pi's installer, a URL or a file (default https://pi.dev/install.sh)
#   PI_CODING_AGENT_DIR   pi's own: the agent dir (default ~/.pi/agent)
#
# The body is one function called on the last line. Under `curl | bash` the
# script itself arrives on stdin, so bash must read all of it before anything
# runs, and no command below may read stdin: each gets </dev/null. pi with
# packages configured waits for stdin to close (bd memory pi-print-stdin).
set -euo pipefail

REPO_TARBALL="${PI_HARNESS_TARBALL:-https://codeload.github.com/voiji/pi-harness/tar.gz}"

say() { printf 'bootstrap: %s\n' "$*"; }
die() { printf 'bootstrap: %s\n' "$*" >&2; exit 1; }

need_tools() {
  local t
  for t in curl tar; do
    command -v "$t" >/dev/null 2>&1 || die "$t is missing; install it, then run this again."
  done
  # macOS ships python3 and git stubs that only offer to install the developer tools.
  # pi clones the Claude transport with git (policy/pi-packages.core.json).
  python3 -c 'import json' </dev/null >/dev/null 2>&1 ||
    die "python3 does not run. On macOS run: xcode-select --install. Then run this again."
  git --version </dev/null >/dev/null 2>&1 ||
    die "git does not run. On macOS run: xcode-select --install. Then run this again."
}

agent_dir() {
  local d="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
  case "$d" in "~"|"~/"*) d="$HOME${d#\~}" ;; esac
  printf '%s\n' "$d"
}

find_pi() {
  local p
  p="$(command -v pi 2>/dev/null || true)"
  [ -n "$p" ] || { [ -x "$(agent_dir)/bin/pi" ] && p="$(agent_dir)/bin/pi"; }
  printf '%s\n' "$p"
}

install_pi() {
  local src="${PI_HARNESS_PI_INSTALLER:-https://pi.dev/install.sh}" script
  say "pi is not installed; running pi's installer ($src)"
  script="$(mktemp "${TMPDIR:-/tmp}/pi-install.XXXXXX")"
  case "$src" in
    http://*|https://*) curl -fsSL "$src" -o "$script" </dev/null || die "could not download $src" ;;
    *) cp "$src" "$script" ;;
  esac
  # The installer asks its questions on /dev/tty, not stdin. Its output goes
  # through cat: with stdout not a terminal it skips its last question, "start
  # pi now?", which would open pi before the core set is in place.
  sh "$script" </dev/null | cat || { rm -f "$script"; die "pi's installer failed; see its output above."; }
  rm -f "$script"
  PI="$(find_pi)"
  [ -n "$PI" ] || die "pi's installer finished, but no pi was found on PATH or in $(agent_dir)/bin."
}

fetch_kit() {
  local dest="$1" ref="${PI_HARNESS_REF:-main}" tmp
  if [ -e "$dest/.git" ]; then
    say "keeping your git checkout at $dest (update it with git pull)"; return 0
  fi
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/pi-harness.XXXXXX")"
  if [ -n "${PI_HARNESS_SRC:-}" ]; then
    [ -f "$PI_HARNESS_SRC/bin/pi-setup" ] || die "PI_HARNESS_SRC=$PI_HARNESS_SRC is not a pi-harness checkout."
    (cd "$PI_HARNESS_SRC" && tar -cf - --exclude .git --exclude .beads .) </dev/null | (cd "$tmp" && tar -xf -)
  else
    curl -fsSL "$REPO_TARBALL/$ref" </dev/null | tar -xzf - --strip-components=1 -C "$tmp" ||
      { rm -rf "$tmp"; die "could not download the kit ($REPO_TARBALL/$ref)."; }
  fi
  [ -f "$tmp/bin/pi-setup" ] || { rm -rf "$tmp"; die "the downloaded kit has no bin/pi-setup."; }
  mkdir -p "$(dirname "$dest")"
  rm -rf "$dest.old"
  [ -e "$dest" ] && mv "$dest" "$dest.old"
  mv "$tmp" "$dest"
  rm -rf "$dest.old"
  say "kit in $dest"
}

main() {
  [ -n "${HOME:-}" ] || die "HOME is not set."
  need_tools

  PI="$(find_pi)"
  if [ -n "$PI" ]; then say "pi found: $PI"; else install_pi; fi

  # Run from inside a checkout (bash bootstrap.sh): use it. Under curl | bash
  # there is no script file, so the kit is downloaded.
  local here="" kit
  if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
  fi
  if [ -z "${PI_HARNESS_SRC:-}" ] && [ -n "$here" ] && [ -f "$here/bin/pi-setup" ]; then
    kit="$here"; say "using this checkout: $kit"
  else
    kit="${PI_HARNESS_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/pi-harness}"
    fetch_kit "$kit"
  fi

  "$kit/bin/pi-setup" core </dev/null || die "pi-setup core failed; nothing more was done."

  # A pi start that lists models downloads the configured packages and calls
  # no model. Measured 2026-12-11 on pi 1.9.0: it leaves settings.json as it was.
  say "downloading the packages (pi --list-models)"
  "$PI" --list-models claude-bridge </dev/null >/dev/null 2>&1 ||
    say "warning: pi could not start to download the packages; doctor will show them as not scanned."

  local rc=0
  "$kit/bin/pi-setup" doctor </dev/null || rc=$?

  cat <<EOF

Next:
  1. The bridge uses Claude Code's login. If you have not logged in, install Claude Code
     (https://claude.com/claude-code) and run: claude auth login
  2. Start pi: $PI
  To take it back: $kit/bin/pi-setup undo, then delete $kit
EOF
  [ "$rc" -eq 0 ] || die "doctor found a problem (exit $rc); see above."
}

main "$@"

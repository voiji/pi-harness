#!/usr/bin/env bash
# bootstrap.sh from an empty HOME, offline: pi's installer and pi itself are
# stubs, and the kit comes from this checkout (PI_HARNESS_SRC) instead of
# GitHub. The live run against the real installer is recorded in ticket
# ph-w3rs.4; this file checks the script's own decisions.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pins python3 before HOME moves

FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
unset PI_CODING_AGENT_DIR PI_HARNESS_TEST_AGENT_DIR XDG_DATA_HOME PI_HARNESS_HOME PI_HARNESS_REF
BOOT="$ROOT/bootstrap.sh"

# A stub of pi's installer: it puts a stub pi where the real one goes
# ($HOME/.pi/agent/bin/pi) and counts its runs. The stub pi logs its
# arguments and drains stdin, as the real pi does with packages configured.
cat > "$FIX/installer.sh" <<'SH'
echo run >> "$HOME/installer-runs"
mkdir -p "$HOME/.pi/agent/bin"
cat > "$HOME/.pi/agent/bin/pi" <<'PI'
#!/bin/sh
echo "$*" >> "$HOME/pi-calls"
cat >/dev/null
PI
chmod +x "$HOME/.pi/agent/bin/pi"
SH
printf 'exit 3\n' > "$FIX/failing-installer.sh"

# PATH without any pi: the python3 pin, then the system dirs.
BASEPATH="${PI_HARNESS_PY_WRAPDIR:-$(dirname "$(command -v python3)")}:/usr/bin:/bin:/usr/sbin:/sbin"
# boot <home> [VAR=value...] : run bootstrap.sh as curl | bash does, script on stdin.
boot() {
  local home="$1"; shift
  mkdir -p "$home"
  env HOME="$home" PATH="$BASEPATH" PI_HARNESS_SRC="$ROOT" PI_HARNESS_PI_INSTALLER="$FIX/installer.sh" "$@" \
    bash < "$BOOT" 2>&1
}
count() { [ -f "$1" ] && wc -l < "$1" | tr -d ' ' || echo 0; }
# json_get <file> <expr>: the expressions are written in this file, never read from input.
json_get() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(eval(sys.argv[2], {"d": d})))' "$1" "$2"; }

# --- from nothing: pi installed, kit copied, core set added, packages fetched ---
# Goes red when: pi is not installed when missing, the kit is not placed, setup
# does not run, or the package download start is skipped.
H="$FIX/h1"
OUT="$(boot "$H")"; RC=$?
assert_eq "$RC" "0" "fresh: bootstrap exits 0 when the script arrives on stdin"
assert_eq "$(count "$H/installer-runs")" "1" "fresh: pi's installer runs once when pi is missing"
assert_eq "$([ -x "$H/.local/share/pi-harness/bin/pi-setup" ] && echo yes || echo no)" "yes" \
  "fresh: the kit is placed in ~/.local/share/pi-harness"
assert_eq "$([ -e "$H/.local/share/pi-harness/.git" ] || [ -e "$H/.local/share/pi-harness/.beads" ] && echo yes || echo no)" "no" \
  "fresh: the copied kit carries no .git and no .beads"
assert_eq "$(json_get "$H/.pi/agent/settings.json" 'd["defaultProvider"]')" '"claude-bridge"' \
  "fresh: pi-setup core wrote the core set into pi's agent dir"
assert_eq "$(grep -c -- '--list-models' "$H/pi-calls" 2>/dev/null || echo 0)" "1" \
  "fresh: pi starts once with --list-models to download the packages"
assert_eq "$(printf '%s\n' "$OUT" | grep -c '^Next:')" "1" "fresh: the run reaches its closing instructions"

# --- a second run: pi is found, nothing new is added ------------------------
OUT="$(boot "$H")"; RC=$?
assert_eq "$RC" "0" "rerun: exits 0"
assert_eq "$(count "$H/installer-runs")" "1" "rerun: pi's installer does not run when pi is there"
assert_eq "$(printf '%s\n' "$OUT" | grep -c 'nothing to add')" "1" "rerun: pi-setup adds nothing"
assert_eq "$([ -e "$H/.local/share/pi-harness.old" ] && echo left || echo gone)" "gone" "rerun: no old kit copy is left behind"

# --- undo takes it back ------------------------------------------------------
OUT="$(env HOME="$H" PATH="$BASEPATH" bash "$H/.local/share/pi-harness/bin/pi-setup" undo </dev/null 2>&1)"
assert_eq "$([ -e "$H/.pi/agent/settings.json" ] && echo left || echo gone)" "gone" \
  "undo: the settings.json that setup created is removed"

# --- a git checkout at the kit path is never replaced ------------------------
# Goes red when: fetch_kit overwrites a checkout (the owner's own clone, say).
H="$FIX/h2"; mkdir -p "$H/.local/share/pi-harness/.git"
cp -R "$ROOT/bin" "$ROOT/lib" "$ROOT/policy" "$H/.local/share/pi-harness/"
echo mine > "$H/.local/share/pi-harness/marker"
OUT="$(boot "$H")"; RC=$?
assert_eq "$RC" "0" "git checkout: exits 0"
assert_eq "$(cat "$H/.local/share/pi-harness/marker" 2>/dev/null)" "mine" "git checkout: the checkout is kept as it is"

# --- python3 that does not run: stop before anything is written -------------
H="$FIX/h3"; mkdir -p "$FIX/nopy"; printf '#!/bin/sh\nexit 1\n' > "$FIX/nopy/python3"; chmod +x "$FIX/nopy/python3"
OUT="$(mkdir -p "$H"; env HOME="$H" PATH="$FIX/nopy:/usr/bin:/bin" PI_HARNESS_SRC="$ROOT" PI_HARNESS_PI_INSTALLER="$FIX/installer.sh" bash < "$BOOT" 2>&1)"; RC=$?
assert_eq "$RC" "1" "no python3: exits 1"
assert_eq "$(printf '%s\n' "$OUT" | grep -c 'xcode-select --install')" "1" "no python3: names the macOS fix"
assert_eq "$([ -e "$H/.pi" ] || [ -e "$H/.local" ] && echo wrote || echo clean)" "clean" "no python3: nothing is written"

# --- git that does not run (the macOS stub): pi could not clone the transport --
H="$FIX/h3g"; mkdir -p "$FIX/nogit"; printf '#!/bin/sh\nexit 1\n' > "$FIX/nogit/git"; chmod +x "$FIX/nogit/git"
OUT="$(mkdir -p "$H"; env HOME="$H" PATH="$FIX/nogit:$BASEPATH" PI_HARNESS_SRC="$ROOT" PI_HARNESS_PI_INSTALLER="$FIX/installer.sh" bash < "$BOOT" 2>&1)"; RC=$?
assert_eq "$RC" "1" "no git: exits 1"
assert_eq "$(printf '%s\n' "$OUT" | grep -c 'git does not run.*xcode-select --install')" "1" "no git: names the macOS fix"
assert_eq "$([ -e "$H/.pi" ] || [ -e "$H/.local" ] && echo wrote || echo clean)" "clean" "no git: nothing is written"

# --- pi's installer fails: stop, write no settings ---------------------------
H="$FIX/h4"
OUT="$(boot "$H" PI_HARNESS_PI_INSTALLER="$FIX/failing-installer.sh")"; RC=$?
assert_eq "$RC" "1" "installer fails: exits 1"
assert_eq "$(printf '%s\n' "$OUT" | grep -c "pi's installer failed")" "1" "installer fails: says the installer failed (its exit status survives the pipe)"
assert_eq "$([ -e "$H/.pi/agent/settings.json" ] && echo wrote || echo clean)" "clean" "installer fails: no settings are written"

# --- the download path: the kit comes from a tarball URL ---------------------
# Goes red when: the tarball is unpacked at the wrong depth, loses the
# executable bit, or the download branch stops running pi-setup.
H="$FIX/h5"; mkdir -p "$FIX/tarballs"
git -C "$ROOT" archive --format=tar.gz --prefix=pi-harness-main/ HEAD > "$FIX/tarballs/main"
OUT="$(mkdir -p "$H"; env HOME="$H" PATH="$BASEPATH" PI_HARNESS_TARBALL="file://$FIX/tarballs" PI_HARNESS_PI_INSTALLER="$FIX/installer.sh" bash < "$BOOT" 2>&1)"; RC=$?
assert_eq "$RC" "0" "download: exits 0"
assert_eq "$([ -x "$H/.local/share/pi-harness/bin/pi-setup" ] && echo yes || echo no)" "yes" \
  "download: bin/pi-setup is unpacked at the kit root and executable"
assert_eq "$(json_get "$H/.pi/agent/settings.json" 'd["defaultProvider"]')" '"claude-bridge"' \
  "download: pi-setup core ran from the downloaded kit"

assert_summary

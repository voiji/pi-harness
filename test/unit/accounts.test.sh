#!/usr/bin/env bash
# Hermetic: HOME is redirected to a fixture tree, so no real account is touched.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"

FIXHOME="$(mktemp -d)"
trap 'rm -rf "$FIXHOME"' EXIT
mkdir -p "$FIXHOME/.claude-work" "$FIXHOME/.claude-personal" "$FIXHOME/.claude"
: > "$FIXHOME/.claude.json"            # a file the old glob wrongly matched
: > "$FIXHOME/.claude.json.backup"
: > "$FIXHOME/.claude-stale.recovery"  # tests regex filtering (dot is invalid charset)
: > "$FIXHOME/.claude-ghost"           # tests directory guard (regex-valid, not a directory)

# Stub claude binary for offline testing
STUB="$FIXHOME/stub"; mkdir -p "$STUB"
cat > "$STUB/claude" <<'STUB_EOF'
#!/usr/bin/env bash
case "$CLAUDE_CONFIG_DIR" in
  *-work) echo '{"loggedIn":true,"orgName":"Acme","projectsDirectory":"/shared/projects"}';;
  *)      echo '{"loggedIn":false,"orgName":"","projectsDirectory":""}';;
esac
STUB_EOF
chmod +x "$STUB/claude"
export PATH="$STUB:$PATH"

HOME="$FIXHOME" . "$ROOT/lib/accounts.sh"

assert_eq "$(HOME=$FIXHOME acct_dir work)" "$FIXHOME/.claude-work" "acct_dir maps by convention"

HOME="$FIXHOME" acct_dir default
assert_status 1 $? "acct_dir rejects the name 'default'"

HOME="$FIXHOME" acct_dir '../etc'
assert_status 1 $? "acct_dir rejects path traversal"

HOME="$FIXHOME" acct_dir 'has space'
assert_status 1 $? "acct_dir rejects invalid charset"

assert_eq "$(HOME=$FIXHOME acct_list | sort | tr '\n' ' ')" "personal work " \
  "acct_list returns directories only, never .claude.json or its backups"

assert_eq "$(HOME=$FIXHOME acct_json work orgName)" "Acme" "acct_json extracts fields from stubbed status"

HOME=$FIXHOME acct_logged_in work
assert_status 0 $? "acct_logged_in succeeds for logged-in account"

HOME=$FIXHOME acct_logged_in personal
assert_status 1 $? "acct_logged_in fails for not-logged-in account"

# Finding 8: acct_list's glob (for d in "$HOME"/.claude-*) must not throw
# under set -u when HOME is unset. With HOME empty the pattern becomes
# /.claude-*, which matches nothing on a normal system -- acct_list must
# produce no output and must not error.
OUT="$(unset HOME; acct_list 2>&1)"
RC=$?
assert_eq "$OUT" "" "HOME unset: acct_list produces no output"
assert_status 0 "$RC" "HOME unset: acct_list does not error"

# Finding 9: close the class. Three rounds of unguarded $HOME have each
# been caught by a human reading the code, never by this suite. Grep the
# library sources themselves so the next unguarded $HOME is caught here
# instead of in review. A line that's purely a comment doesn't count.
UNGUARDED="$(grep -nE '\$HOME' "$ROOT"/lib/*.sh | grep -v '\${HOME-}' | grep -vE '^\s*[^:]+:[0-9]+:\s*#' || true)"
assert_eq "$UNGUARDED" "" "no unguarded \$HOME remains in lib/"

assert_summary

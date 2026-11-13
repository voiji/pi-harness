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

assert_summary

#!/usr/bin/env bash
# Hermetic: HOME is redirected to a fixture tree, so no real account is touched.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pins python3 so acct_json resolves regardless of cwd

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

# Critical 2: a well-formed name is not enough -- the directory must
# actually exist. ".claude-ghost" above is a FILE, so this also proves
# acct_dir checks `-d`, not merely `-e`.
HOME="$FIXHOME" acct_dir ghost
assert_status 1 $? "acct_dir rejects a regex-valid name whose path is not a directory"

HOME="$FIXHOME" acct_dir nosuchaccount
assert_status 1 $? "acct_dir rejects a regex-valid name with no directory at all"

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

# Finding 9/10/11: close the class, with one general exception (comments),
# not a per-line exception shaped like a specific spelling. Three rounds
# of unguarded $HOME have each been caught by a human reading the code,
# never by this suite. Grep the library sources themselves so the next
# unguarded $HOME is caught here instead of in review.
#
# Round 4 added a second exception recognizing the exact idiom
# `if [ -n "${HOME-}" ]; then ...; fi` as a whole unit, because
# lib/resolve.sh's bare $HOME uses on that line were legitimately scoped
# by it but a whole-line substring exclusion (grep -v '${HOME-}') would
# also wave through a line with an unrelated, genuinely unguarded $HOME
# merely because it CONTAINED the guarded token somewhere (Finding 10).
# That exception excused one hand-written spelling: a future guard with
# different whitespace, a different test, or split across two lines
# would be a false positive or a silent pass either way. Closed instead
# by spelling line 29's two bare uses as ${HOME-} too (semantically
# identical there -- see lib/resolve.sh, Finding 11) so the lint needs
# no idiom recognition at all: strip every ${HOME-} token, ignore
# comment-only lines, flag whatever $HOME remains.
#
# Looped per file (not a single multi-file grep) so the failure message
# can name the actual offending file, not just a line number -- the
# whole point is a human reads this months from now.
#
# Also covers bin/* (Finding 2, task 3 review): lib/ had this lint from
# round 1 but bin/claude-for-pi did not, so its correctness rested on a
# human reading the code by hand. bin/* (no .sh suffix) is globbed
# separately and filtered to regular files, since a bare `bin/*` would
# also match a directory if one is ever added there.
UNGUARDED=""
for f in "$ROOT"/lib/*.sh "$ROOT"/bin/*; do
  [ -f "$f" ] || continue
  HIT="$(sed 's/\${HOME-}//g' "$f" | grep -nE '\$HOME' | grep -vE '^[0-9]+:[[:space:]]*#' || true)"
  [ -z "$HIT" ] && continue
  while IFS= read -r line; do
    UNGUARDED="${UNGUARDED}${UNGUARDED:+$'\n'}$f:$line"
  done <<< "$HIT"
done
assert_eq "$UNGUARDED" "" "no unguarded \$HOME remains in lib/ or bin/ (file:line:content)"

assert_summary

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

# Finding 9/10: close the class. Three rounds of unguarded $HOME have each
# been caught by a human reading the code, never by this suite. Grep the
# library sources themselves so the next unguarded $HOME is caught here
# instead of in review.
#
# A whole-line substring exclusion (grep -v '${HOME-}') wrongly waves
# through a line that carries BOTH a guarded and a genuinely unguarded
# reference (Finding 10) -- it passes because the line merely *contains*
# the guarded token somewhere, not because every $HOME on it is actually
# scoped by it. Fix: recognize and strip the one known-safe, same-line
# guard IDIOM as a whole unit -- `if [ -n "${HOME-}" ]; then ...; fi` --
# so the bare $HOME uses legitimately scoped inside it disappear along
# with it (this is lib/resolve.sh's line 29, which is correct code and
# is not being changed here -- only the lint). The match is anchored to
# the WHOLE line (^...$): a line is only exempt if it IS exactly that
# idiom, so anything trailing a stray "fi" elsewhere on the line still
# falls through to the token-strip below and gets caught. Only then strip
# the bare guard token itself, for any remaining ${HOME-} not part of
# that idiom, and look for what's left.
#
# Looped per file (not a single multi-file grep) so the failure message
# can name the actual offending file, not just a line number -- the
# whole point is a human reads this months from now.
UNGUARDED=""
for f in "$ROOT"/lib/*.sh; do
  HIT="$(sed -E \
      -e 's/^[[:space:]]*if \[ -n "\$\{HOME-\}" \]; then .*; fi[[:space:]]*$//' \
      -e 's/\$\{HOME-\}//g' "$f" \
    | grep -nE '\$HOME' | grep -vE '^[0-9]+:[[:space:]]*#' || true)"
  [ -z "$HIT" ] && continue
  while IFS= read -r line; do
    UNGUARDED="${UNGUARDED}${UNGUARDED:+$'\n'}$f:$line"
  done <<< "$HIT"
done
assert_eq "$UNGUARDED" "" "no unguarded \$HOME remains in lib/ (file:line:content)"

assert_summary

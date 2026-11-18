#!/usr/bin/env bash
# Hermetic: HOME is redirected to a fixture tree, so no real account is touched.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pins python3 so acct_json resolves regardless of cwd

FIXHOME="$(mktemp -d)"
trap 'pi_harness_rm_wrapdir; rm -rf "$FIXHOME"' EXIT
mkdir -p "$FIXHOME/.claude-work" "$FIXHOME/.claude-personal" "$FIXHOME/.claude"
: > "$FIXHOME/.claude.json"            # a file the old glob wrongly matched
: > "$FIXHOME/.claude.json.backup"
: > "$FIXHOME/.claude-stale.recovery"  # tests regex filtering (dot is invalid charset)
: > "$FIXHOME/.claude-ghost"           # tests directory guard (regex-valid, not a directory)

# Stub claude binary for offline testing
STUB="$FIXHOME/stub"; mkdir -p "$STUB"
# Review finding 1b: an inherited credential override makes the real
# claude report loggedIn:true for ANY config dir. The stub mirrors that,
# so a probe that leaks the token into the child goes red below.
cat > "$STUB/claude" <<'STUB_EOF'
#!/usr/bin/env bash
if [ -n "${CLAUDE_CODE_OAUTH_TOKEN-}${ANTHROPIC_API_KEY-}" ]; then
  echo '{"loggedIn":true,"orgName":"TOKEN","projectsDirectory":""}'; exit 0
fi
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

# Review finding 1b: the probe must check the login the shim will use.
# The shim strips CLAUDE_CODE_OAUTH_TOKEN/ANTHROPIC_API_KEY, so a token in
# the caller's environment must not make a logged-out account pass.
HOME=$FIXHOME CLAUDE_CODE_OAUTH_TOKEN=sk-leak acct_logged_in personal
assert_status 1 $? "acct_logged_in ignores an inherited CLAUDE_CODE_OAUTH_TOKEN (shim strips it)"
HOME=$FIXHOME ANTHROPIC_API_KEY=sk-leak acct_logged_in personal
assert_status 1 $? "acct_logged_in ignores an inherited ANTHROPIC_API_KEY (shim strips it)"

# Review finding 1a: the shim on PATH under the name `claude` (the shim's
# own comments allow this) must never answer the probe. The shim ignores
# CLAUDE_CONFIG_DIR and resolves its own account, so it would report the
# pointer's account for every row, or exit 78 with no pointer at all.
SHIMBIN="$FIXHOME/shimbin"; mkdir -p "$SHIMBIN" "$FIXHOME/.pi/agent"
ln -s "$ROOT/bin/claude-for-pi" "$SHIMBIN/claude"
SHIMSKIP="$(HOME=$FIXHOME PATH="$SHIMBIN:$PATH" PI_HARNESS_TEST_AGENT_DIR="$FIXHOME/.pi/agent" \
  acct_json work orgName)"
assert_eq "$SHIMSKIP" "Acme" \
  "acct_json skips the shim on PATH as 'claude' (no pointer: shim would exit 78)"
# GATE: with a pointer present, a self-skip regression makes the shim exec
# itself forever (measured: the suite hangs). The no-pointer case above
# fails fast for the same regression, so run this one only when it passed.
if [ "$SHIMSKIP" = "Acme" ]; then
  printf 'work\n' > "$FIXHOME/.pi/agent/account"
  HOME=$FIXHOME PATH="$SHIMBIN:$PATH" PI_HARNESS_TEST_AGENT_DIR="$FIXHOME/.pi/agent" acct_logged_in personal
  assert_status 1 $? "acct_logged_in skips the shim on PATH as 'claude' (pointer=work: shim would answer for work)"
  rm -f "$FIXHOME/.pi/agent/account"
else
  assert_skip "acct_logged_in skips the shim on PATH as 'claude' (pointer=work)" \
    "the no-pointer shim-skip check above failed; this case would loop forever"
fi

# Review finding 9: pi expands a leading `~` in PI_CODING_AGENT_DIR (only
# "~" and "~/...", see pi's normalizePath) and resolves a relative value
# against its own startup cwd, which the kit cannot know. pi_agent_dir
# mirrors the expansion and refuses a relative value (rc 1). The test hook
# PI_HARNESS_TEST_AGENT_DIR is not canonicalized.
assert_eq "$(unset PI_HARNESS_TEST_AGENT_DIR; HOME=$FIXHOME PI_CODING_AGENT_DIR='~/.pi/work' pi_agent_dir)" \
  "$FIXHOME/.pi/work" "pi_agent_dir expands a leading ~/ in PI_CODING_AGENT_DIR the way pi does"
assert_eq "$(unset PI_HARNESS_TEST_AGENT_DIR; HOME=$FIXHOME PI_CODING_AGENT_DIR='~' pi_agent_dir)" \
  "$FIXHOME" "pi_agent_dir expands a bare ~ in PI_CODING_AGENT_DIR the way pi does"
(unset PI_HARNESS_TEST_AGENT_DIR; HOME=$FIXHOME PI_CODING_AGENT_DIR='rel/agent' pi_agent_dir >/dev/null 2>&1)
assert_status 1 $? "pi_agent_dir refuses a relative PI_CODING_AGENT_DIR (pi resolves it against a cwd the kit cannot know)"
(unset PI_HARNESS_TEST_AGENT_DIR; HOME=$FIXHOME PI_CODING_AGENT_DIR='~other/agent' pi_agent_dir >/dev/null 2>&1)
assert_status 1 $? "pi_agent_dir refuses ~user/... (pi does not expand it, so it is relative)"
(unset PI_HARNESS_TEST_AGENT_DIR HOME; PI_CODING_AGENT_DIR='~/.pi/work' pi_agent_dir >/dev/null 2>&1)
assert_status 1 $? "pi_agent_dir refuses ~/... when HOME is unset"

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
# Item 8: the pattern matched only the literal `$HOME` and let a braced
# `${HOME}` escape it entirely (verified: a planted FOO="${HOME}/x"
# passed 11 of 11 green). Widened in the lint itself, now moved to
# test/lib/homelint.sh (one fact, one place) so this file and any future
# caller share the exact same pattern -- see that file for the widened
# regex and why no per-line exception was added.
. "$ROOT/test/lib/homelint.sh"
UNGUARDED="$(pi_harness_lint_unguarded_home "$ROOT")"
assert_eq "$UNGUARDED" "" "no unguarded \$HOME or \${HOME} remains in lib/ or bin/ (file:line:content)"

assert_summary

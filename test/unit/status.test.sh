#!/usr/bin/env bash
# Hermetic: everything lives under a mktemp fixture; no real lane is touched.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"

FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
export PI_HARNESS_LANES_DIR="$FIX/lanes"; mkdir -p "$PI_HARNESS_LANES_DIR"
. "$ROOT/lib/status.sh"

# --- the vocabulary is closed ---
status_valid_verdict GREEN;        assert_status 0 $? "GREEN is a verdict"
status_valid_verdict PARKED-LIMIT; assert_status 0 $? "PARKED-LIMIT is a verdict"
status_valid_verdict ok;           assert_status 1 $? "lowercase 'ok' is not a verdict"
status_valid_verdict PASSED;       assert_status 1 $? "PASSED is not in the vocabulary"

# --- counts must carry a denominator ---
status_valid_counts "43 of 43"; assert_status 0 $? "counts with a denominator are valid"
status_valid_counts "43";       assert_status 1 $? "a bare count is refused (no denominator)"
status_valid_counts "all";      assert_status 1 $? "a word is not counts"
status_valid_counts "exit 0";   assert_status 1 $? "an exit code is not a verdict"
status_valid_counts "43/43";    assert_status 1 $? "the slash form (43/43) is refused, only 'N of N' is counts"

# --- write then parse round-trips all six fields ---
status_write auth GREEN "43 of 43" docs/lanes/x-auth-report.md sonnet-5-5 work
assert_status 0 $? "status_write accepts a well-formed line"
assert_eq "$(status_parse "$PI_HARNESS_LANES_DIR/auth.status" | tr '\t' '|')" \
  "auth|GREEN|43 of 43|docs/lanes/x-auth-report.md|sonnet-5-5|work" \
  "write/parse round-trips all six fields"

# --- bad input is refused at the WRITE boundary, not discovered at read time ---
status_write bad GREEN "43" r.md m a
assert_status 2 $? "write refuses counts with no denominator"
assert_eq "$([ -e "$PI_HARNESS_LANES_DIR/bad.status" ] && echo yes || echo no)" "no" \
  "a refused write leaves no file behind"

# --- absence and corruption are DIFFERENT, and neither is success ---
status_parse "$PI_HARNESS_LANES_DIR/nosuch.status" >/dev/null 2>&1
assert_status 1 $? "an absent status file returns 1 (absent), not 0"
printf 'auth\tGREEN\n' > "$PI_HARNESS_LANES_DIR/torn.status"
status_parse "$PI_HARNESS_LANES_DIR/torn.status" >/dev/null 2>&1
assert_status 2 $? "a truncated line returns 2 (malformed), distinct from absent"

# --- one writer per file: a second write replaces, never appends ---
status_write auth RED "7 of 13" docs/lanes/x-auth-report.md haiku-5-5 personal
assert_eq "$(wc -l < "$PI_HARNESS_LANES_DIR/auth.status" | tr -d ' ')" "1" \
  "re-writing a status replaces the line rather than appending"

# --- I/O failures return 3 (distinct from 2: invalid input) ---
NOWRITE="$FIX/nowrite"; mkdir -p "$NOWRITE"; chmod 555 "$NOWRITE"
trap 'pi_harness_rm_wrapdir; chmod 755 "$NOWRITE" 2>/dev/null; rm -rf "$FIX"' EXIT
export PI_HARNESS_LANES_DIR="$NOWRITE"
err="$(status_write test GREEN "1 of 1" r.md m a 2>&1 >/dev/null)"
assert_status 3 $? "unwritable directory returns 3 (I/O failure, not invalid input)"
assert_eq "$(printf '%s' "$err" | grep -c 'cannot write')" "1" \
  "I/O failure stderr is exactly the clean message (no raw OS error leak)"
assert_eq "$(printf '%s' "$err" | grep -c 'Permission denied')" "0" \
  "I/O failure stderr contains no raw OS error (Permission denied is suppressed)"
assert_eq "$(printf '%s' "$err" | grep -c 'lib/status.sh: line')" "0" \
  "I/O failure stderr contains no bash error attribution (lib/status.sh line is suppressed)"

# --- empty fields in parse are malformed (not accepted like write refused them) ---
export PI_HARNESS_LANES_DIR="$FIX/lanes"  # restore writable directory
printf 'test\tGREEN\t1 of 1\tr.md\tm\t\n' > "$PI_HARNESS_LANES_DIR/empty-acct.status"
status_parse "$PI_HARNESS_LANES_DIR/empty-acct.status" >/dev/null 2>&1
assert_status 2 $? "a 6-field line with empty account is malformed (not accepted)"

# --- Finding 4: genuine errors must surface, not be suppressed as I/O failure ---
err="$(status_write test GREEN "1 of 1" "$(printf 'bad\nreport')" m a 2>&1 >/dev/null)"
assert_status 2 $? "newline in field is rejected as invalid input (not I/O failure)"
assert_eq "$(printf '%s' "$err" | grep -c 'I/O failure')" "0" \
  "genuine error (embedded newline) is NOT reported as (I/O failure)"

# --- Finding 5: failed mv leaves no temp files behind ---
# The lanes dir stays writable so the writability pre-check PASSES and a
# temp file is genuinely created; the DESTINATION file is immutable
# (chflags uchg) so `mv -f` itself fails with "Operation not permitted"
# after the temp file already exists. This exercises the real mv-failure
# path, not the writability pre-check short-circuit (chmod 555 on the
# directory trips the pre-check before any temp file is ever created).
IMMUT="$PI_HARNESS_LANES_DIR/test.status"
: > "$IMMUT"
chflags uchg "$IMMUT"
trap 'pi_harness_rm_wrapdir; chmod 755 "$NOWRITE" 2>/dev/null; chflags nouchg "$IMMUT" 2>/dev/null; rm -rf "$FIX"' EXIT
status_write test GREEN "1 of 1" r.md m a >/dev/null 2>&1
assert_status 3 $? "a failed mv (immutable destination) returns 3"
chflags nouchg "$IMMUT" 2>/dev/null
assert_eq "$(find "$PI_HARNESS_LANES_DIR" -name '.*.status.*' | wc -l | tr -d ' ')" "0" \
  "a failed mv leaves no temp files behind (all cleaned up)"

# --- Finding 6: embedded TAB or newline in fields are rejected at write ---
status_write tabtest GREEN "1 of 1" "$(printf 'r\tm')" m a
assert_status 2 $? "TAB in field is rejected at write boundary"
status_write nltest GREEN "1 of 1" "$(printf 'r\nm')" m a
assert_status 2 $? "newline in field is rejected at write boundary"

# --- Finding 6: multi-line files are malformed at parse ---
printf 'test\tGREEN\t1 of 1\tr.md\tm\ta\ntest\tRED\t1 of 1\tr.md\tm\ta\n' > "$PI_HARNESS_LANES_DIR/multi.status"
status_parse "$PI_HARNESS_LANES_DIR/multi.status" >/dev/null 2>&1
assert_status 2 $? "a two-line status file is malformed (not truncated silently)"

# --- Finding 7: write-side assertions for empty field validation (shared validator) ---
status_write test GREEN "1 of 1" "" m a
assert_status 2 $? "empty report field is refused at write (Finding 7)"
status_write test GREEN "1 of 1" r.md "" a
assert_status 2 $? "empty model field is refused at write (Finding 7)"
status_write test GREEN "1 of 1" r.md m ""
assert_status 2 $? "empty account field is refused at write (Finding 7)"

# --- Critical 1b: a builder names its target ABSOLUTELY (7th argument) ---
# status_dir()'s ${PWD}/lanes default is right for the hub and wrong for a
# builder: the builder's cwd is the sibling lane worktree, so the default put
# its status file where the board never looks. The 7th argument is how the
# brief's `Status:` path gets used. Deliberately point it at a directory that
# is NOT status_dir, and that does not exist yet, so the assertions below
# cannot be satisfied by the old cwd-derived behaviour.
export PI_HARNESS_LANES_DIR="$FIX/lanes"
ABSTARGET="$FIX/elsewhere/board-lanes/auth7.status"
status_write auth7 GREEN "43 of 43" "$FIX/r7.md" sonnet-5-5 work "$ABSTARGET"
assert_status 0 $? "status_write accepts an absolute 7th-argument target"
assert_eq "$([ -f "$ABSTARGET" ] && echo yes || echo no)" "yes" \
  "the status file lands at the absolute path given, creating its directory"
assert_eq "$([ -e "$PI_HARNESS_LANES_DIR/auth7.status" ] && echo yes || echo no)" "no" \
  "an explicit target is NOT also written under the cwd-derived status_dir"
assert_eq "$(status_parse "$ABSTARGET" | tr '\t' '|')" \
  "auth7|GREEN|43 of 43|$FIX/r7.md|sonnet-5-5|work" \
  "a status written to an explicit absolute path parses back to all six fields"

# A relative 7th argument is REFUSED, not resolved against the caller's cwd.
# Resolving it is exactly how the builder's status file went missing, and a
# builder that passes a relative path must be told, not silently obeyed.
RELERR="$( cd "$FIX" && status_write rel8 GREEN "1 of 1" "$FIX/r7.md" m work "lanes/rel8.status" 2>&1 >/dev/null )"
assert_status 2 $? "a RELATIVE 7th-argument target is refused as invalid input"
assert_eq "$(printf '%s\n' "$RELERR" | grep -c 'must be absolute')" "1" \
  "the refusal says the status path must be absolute"
assert_eq "$([ -e "$FIX/lanes/rel8.status" ] && echo yes || echo no)" "no" \
  "a refused relative target leaves no file behind anywhere"

# The 6-argument form still works and still uses status_dir -- the hub and the
# fixtures depend on it, so the new argument must be additive, not a swap.
status_write auth6 GREEN "1 of 1" "$FIX/r7.md" m work
assert_status 0 $? "the 6-argument form still succeeds"
assert_eq "$([ -f "$PI_HARNESS_LANES_DIR/auth6.status" ] && echo yes || echo no)" "yes" \
  "the 6-argument form still writes under status_dir (default preserved)"

assert_summary

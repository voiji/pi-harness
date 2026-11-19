#!/usr/bin/env bash
# Task 1's four assertions below deliberately read the KIT'S OWN .beads
# database and its committed .beads/export.jsonl -- not a mktemp rig. The
# committed export is itself the thing under test (spec 2.1: does the
# record stay in git, byte-identical to what the live database holds), so
# reading the live kit state here is the point of this task, not a
# hermeticity lapse.
#
# FIX is still built and cleaned up here for later tasks: Task 2 adds
# rig-based assertions to this same file and pours into FIX (bd init costs
# ~5s per spec fact 29, so this file builds ONE rig and reuses it rather
# than initializing per assertion). Task 1's own four assertions below do
# not use it.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"

FIX="$(cd "$(mktemp -d)" && pwd -P)"
trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT

# --- the kit's own export is committed and current ---
# Goes red when: .beads/export.jsonl is absent, is gitignored, or does not
# match the issues the database holds -- i.e. the record left git, which
# spec 2.1 names as the one way this design is worse than the markdown it
# replaces.
EXPORT="$ROOT/.beads/export.jsonl"
assert_eq "$([ -f "$EXPORT" ] && echo present || echo absent)" "present" \
  "the kit's export.jsonl is on disk"

# Minor 2: a bare `&& echo X || echo Y` on git check-ignore folds its
# fatal-error exit (anything other than 0 "ignored" or 1 "not ignored",
# e.g. git itself failing) into the same branch as "not ignored" -- a
# broken git invocation could silently read as a pass. Distinguish all
# three exit codes explicitly; "not-ignored" (not "tracked") names the
# actual property being checked -- untracked-but-committable still
# satisfies it.
GI_RC=0
( cd "$ROOT" && git check-ignore -q .beads/export.jsonl ) >/dev/null 2>&1 || GI_RC=$?
case "$GI_RC" in
  0) GI_STATE=ignored ;;
  1) GI_STATE=not-ignored ;;
  *) GI_STATE="git-error($GI_RC)" ;;
esac
# Goes red when: export.jsonl is actually gitignored, or git check-ignore
# itself fails (misconfigured git, not run from inside a repo, etc.) --
# either way this must not read as a pass.
assert_eq "$GI_STATE" "not-ignored" \
  "export.jsonl is not gitignored (fact 26 leaves it committable)"

# Minor 1: this guard's only job is proving the comparison below is not
# running against an empty database (which would let a stale/identical
# check pass vacuously against nothing). >=1 proves exactly that without
# coupling to today's issue count -- binding it to 10 would fail for
# unrelated reasons as the count grows past this task's ten tracking
# issues.
DB_N="$(cd "$ROOT" && bd --actor hub count 2>/dev/null | tr -dc '0-9')"
# Goes red when: the database is empty or `bd count` cannot be read at
# all -- i.e. the next assertion's "identical" would otherwise be a
# comparison against nothing.
assert_eq "$([ -n "$DB_N" ] && [ "$DB_N" -ge 1 ] && echo countable || echo "uncountable($DB_N)")" \
  "countable" "the database holds issues at all (so the next row is not a vacuous compare)"

# Important 3: a row-count comparison goes red on add/delete but NOT on a
# status or title edit to an existing issue -- the count stays unchanged
# while the committed export silently goes stale, which is exactly the
# "record left git" regression spec 2.1 names as the one way this design
# could be worse than the markdown it replaces. Compare content instead.
# Measured: `bd export` is stable byte-for-byte across consecutive runs,
# so a plain `diff` against the committed file is safe and needs no
# sorting or normalization; `bd count` tracks the same population as
# `bd export` (both include closed and deferred issues), so this does not
# need a separate population check.
#
# Goes red when: any issue is created, deleted, OR EDITED without the
# export being regenerated -- a count comparison misses the edit case,
# which is the one that silently rots the committed record while the
# number stays right.
assert_eq "$(cd "$ROOT" && bd --actor hub export 2>/dev/null | diff -q - .beads/export.jsonl >/dev/null && echo identical || echo stale)" \
  "identical" "the committed export is byte-identical to the live database"

assert_summary

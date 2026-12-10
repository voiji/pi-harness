#!/usr/bin/env bash
# Counters are the verdict. The exit code is not.
ASSERT_PASS=0; ASSERT_FAIL=0; ASSERT_SKIP=0

assert_eq() { # actual expected label
  if [ "$1" = "$2" ]; then ASSERT_PASS=$((ASSERT_PASS+1)); printf '  ok   %s\n' "$3"
  else ASSERT_FAIL=$((ASSERT_FAIL+1)); printf '  FAIL %s\n       expected: %q\n       actual:   %q\n' "$3" "$2" "$1"; fi
}
assert_status() { # expected actual label
  if [ "$1" = "$2" ]; then ASSERT_PASS=$((ASSERT_PASS+1)); printf '  ok   %s\n' "$3"
  else ASSERT_FAIL=$((ASSERT_FAIL+1)); printf '  FAIL %s (expected exit %s, got %s)\n' "$3" "$1" "$2"; fi
}
assert_skip() { ASSERT_SKIP=$((ASSERT_SKIP+1)); printf '  SKIP %s — %s\n' "$1" "$2"; }
assert_summary() {
  local total=$((ASSERT_PASS+ASSERT_FAIL+ASSERT_SKIP))
  printf '%s of %s passed' "$ASSERT_PASS" "$total"
  [ "$ASSERT_SKIP" -gt 0 ] && printf ' (%s skipped — a skip is not a pass)' "$ASSERT_SKIP"
  printf '\n'
  [ "$ASSERT_FAIL" -eq 0 ] && [ "$ASSERT_SKIP" -eq 0 ]
}

# The checkout that holds the kit's database: the main worktree, which
# `git worktree list` always prints first. A suite run from a linked worktree
# must aim bd there (ph-12xe). Derived here from git's list on purpose, not
# from lib/beads.sh, so the suites check that file instead of repeating it.
kit_db_root() { # <kit root>
  local main
  main="$(git -C "${1-}" worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')"
  printf '%s\n' "${main:-${1-}}"
}

# Is the committed export current for the BOARD (tickets, parked items)?
# Lane steps (ids `<prefix>-mol-*`) are left out of the comparison: every
# hub of every project writes them into this one database, while the export
# is refreshed only by a commit in the kit's repo, so they are stale within
# seconds of any commit whenever a lane is live anywhere (ph-yk99; measured:
# the stale rows were another repo's closed steps). They stay IN the export
# as the record; they are just not gated. Prints identical | stale | empty,
# `empty` when the live board has no rows at all, so a dead `bd export`
# cannot compare nothing to nothing and pass.
export_board_state() { # <kit root>
  local root="${1-}" live
  live="$(bd -C "$(kit_db_root "$root")" --actor hub export 2>/dev/null | grep -Ev '^\{"_type":"[a-z]*","id":"[^"]*-mol-')"
  [ -n "$live" ] || { echo empty; return 0; }
  if [ "$live" = "$(grep -Ev '^\{"_type":"[a-z]*","id":"[^"]*-mol-' "$root/.beads/export.jsonl" 2>/dev/null)" ]; then
    echo identical
  else
    echo stale
  fi
}

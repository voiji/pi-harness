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

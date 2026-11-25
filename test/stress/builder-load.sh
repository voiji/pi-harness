#!/usr/bin/env bash
# ph-mzz: how many builders can verify at once? Runs K concurrent copies of a
# reference verify command for each K given, and prints one TSV row per K:
# wall time of the slowest copy, copies that passed in full, 1-min load after.
# Worst case by design: every builder verifying at the same moment.
#   builder-load.sh <out.tsv> <K>...        REF overrides the command.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
REF="${REF:-bash $ROOT/test/unit/lane.test.sh}"
OUT="${1:?out.tsv}"; shift
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
printf 'k\tslowest_s\tfastest_s\tfull_pass\tcount_lines\tload1_before\tload1_after\n' >"$OUT"
load1() { sysctl -n vm.loadavg | awk '{print $2}'; }
for k in "$@"; do
  lb="$(load1)"
  for i in $(seq 1 "$k"); do
    ( s=$(date +%s); $REF >"$TMP/$k.$i.out" 2>&1; echo $(( $(date +%s) - s )) >"$TMP/$k.$i.t" ) &
  done
  wait
  # a copy passed in full only if its own count line reads "N of N passed"
  full=0; lines=""
  for i in $(seq 1 "$k"); do
    l="$(grep -E '^[0-9]+ of [0-9]+ passed$' "$TMP/$k.$i.out" | tail -1)"
    lines="$lines${lines:+; }${l:-none}"
    [ -n "$l" ] && [ "${l%% *}" = "$(echo "$l" | awk '{print $3}')" ] && full=$((full+1))
  done
  printf '%s\t%s\t%s\t%s of %s\t%s\t%s\t%s\n' "$k" "$(sort -n "$TMP/$k".*.t | tail -1)" "$(sort -n "$TMP/$k".*.t | head -1)" \
    "$full" "$k" "$lines" "$lb" "$(load1)" | tee -a "$OUT"
  sleep 20
done

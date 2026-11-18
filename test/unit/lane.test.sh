#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
. "$ROOT/lib/accounts.sh"
. "$ROOT/lib/resolve.sh"   # to assert the two halves agree on the grammar

FIX="$(mktemp -d)"; trap 'rm -rf "$FIX"' EXIT
export HOME="$FIX/home"; mkdir -p "$HOME/.claude-work"
# a throwaway git repo to make lanes in
REPO="$FIX/proj"; mkdir -p "$REPO"
git -C "$REPO" init -q; git -C "$REPO" config user.email t@t; git -C "$REPO" config user.name t
echo one > "$REPO/f.txt"; git -C "$REPO" add f.txt; git -C "$REPO" commit -qm one

( cd "$REPO" && bash "$ROOT/bin/lane" new alpha work >/dev/null 2>&1 )
assert_status 0 $? "lane new exits 0"
LANE="$FIX/proj-alpha"
assert_eq "$([ -d "$LANE" ] && echo yes || echo no)" "yes" "the lane is a SIBLING of the repo"
assert_eq "$([ -f "$LANE/.lane-env" ] && echo yes || echo no)" "yes" ".lane-env is written"

# .lane-env must not read as dirt: info/exclude carries the rule, and a
# fresh lane's `git status` is clean despite .lane-env sitting right there
# in the worktree. Load-bearing for `rm`'s dirty-check below -- if the
# info/exclude write ever breaks, every lane becomes permanently dirty and
# no lane can ever be removed; that failure is silent at creation time and
# only shows up later as "rm refuses, and I cannot see why."
assert_eq "$(git -C "$LANE" status --porcelain)" "" \
  "a fresh lane's git status is clean despite .lane-env being present"
EXCL="$(git -C "$LANE" rev-parse --git-path info/exclude)"
assert_eq "$(grep -qxF '.lane-env' "$EXCL" 2>/dev/null && echo yes || echo no)" "yes" \
  "info/exclude for the lane carries the .lane-env rule"

# the grammar must be the one the baseline parser accepts -- not a lookalike
assert_eq "$(lane_pin_parse "$LANE/.lane-env")" "work" \
  "the baseline's lane_pin_parse reads the pin bin/lane wrote"

# base defaults to HEAD, not main -- main must be strictly BEHIND HEAD here,
# or a HEAD-default and a main-default implementation resolve to the same
# commit and this assertion cannot tell them apart. -B/-f force both branches
# into place regardless of what `git init` named the repo's first branch
# (environment-dependent: see the mutation-2 note in task-4-report.md).
git -C "$REPO" checkout -q -B dev
git -C "$REPO" branch -f main
echo two >> "$REPO/f.txt"; git -C "$REPO" commit -qam two
( cd "$REPO" && bash "$ROOT/bin/lane" new beta work >/dev/null 2>&1 )
assert_eq "$(git -C "$FIX/proj-beta" log --oneline | wc -l | tr -d ' ')" "2" \
  "a new lane is based on HEAD, not on an older main"

# the repo hook runs, with cwd = the lane
mkdir -p "$REPO/.pi"
printf '#!/usr/bin/env bash\npwd > ./hook-ran.txt\n' > "$REPO/.pi/lane-setup.sh"
chmod +x "$REPO/.pi/lane-setup.sh"
( cd "$REPO" && bash "$ROOT/bin/lane" new gamma work >/dev/null 2>&1 )
assert_eq "$([ -f "$FIX/proj-gamma/hook-ran.txt" ] && echo yes || echo no)" "yes" \
  "the repo's .pi/lane-setup.sh hook runs"
assert_eq "$(cd "$FIX/proj-gamma" && pwd -P)" "$(cat "$FIX/proj-gamma/hook-ran.txt")" \
  "the hook runs with cwd = the new lane"

# a failing hook must not report success
printf '#!/usr/bin/env bash\nexit 3\n' > "$REPO/.pi/lane-setup.sh"
( cd "$REPO" && bash "$ROOT/bin/lane" new delta work >/dev/null 2>&1 )
assert_status 1 $? "a failing hook makes lane new exit non-zero"
assert_eq "$([ -d "$FIX/proj-delta" ] && echo yes || echo no)" "yes" \
  "the half-made lane is left on disk for inspection, not silently removed"
rm -f "$REPO/.pi/lane-setup.sh"

# an invalid or logged-out account is refused BEFORE a worktree is made
( cd "$REPO" && bash "$ROOT/bin/lane" new eps ../etc >/dev/null 2>&1 )
assert_status 1 $? "an invalid account name is refused"
assert_eq "$([ -d "$FIX/proj-eps" ] && echo yes || echo no)" "no" \
  "a refused account creates no worktree"

# rm refuses a dirty lane
echo dirty > "$LANE/scratch.txt"
( cd "$REPO" && bash "$ROOT/bin/lane" rm alpha >/dev/null 2>&1 )
assert_status 1 $? "rm refuses a dirty lane"
assert_eq "$([ -d "$LANE" ] && echo yes || echo no)" "yes" "a refused rm leaves the lane alone"

# pin rewrites the account without touching the rest of .lane-env
( cd "$REPO" && bash "$ROOT/bin/lane" pin beta personal >/dev/null 2>&1 ) || true
mkdir -p "$HOME/.claude-personal"
( cd "$REPO" && bash "$ROOT/bin/lane" pin beta personal >/dev/null 2>&1 )
assert_eq "$(lane_pin_parse "$FIX/proj-beta/.lane-env")" "personal" "pin rewrites LANE_ACCOUNT"
assert_eq "$(grep -c '^export LANE=' "$FIX/proj-beta/.lane-env")" "1" \
  "pin leaves the other .lane-env lines intact"

assert_summary

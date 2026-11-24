#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
. "$ROOT/lib/accounts.sh"
. "$ROOT/lib/resolve.sh"   # to assert the two halves agree on the grammar

FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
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

# lane list has real coverage, not zero (review finding 3 -- gutting
# cmd_list to print garbage previously left the suite unchanged): it must
# name an existing lane together with its account.
LIST_OUT="$(cd "$REPO" && bash "$ROOT/bin/lane" list)"
assert_eq "$(printf '%s\n' "$LIST_OUT" | grep -c -E '^gamma[[:space:]].*[[:space:]]work$')" "1" \
  "lane list names an existing lane with its account"

# cmd_list must share lane_pin_parse's grammar, not a second, narrower
# parser of its own (review finding 3): rewrite .lane-env in the BARE
# form (no "export"), which lib/resolve.sh's lane_pin_parse already
# accepts. A stricter parser requiring "export LANE_ACCOUNT=" would miss
# this and print an empty account -- the exact drift the kit's own
# one-fact-one-place policy forbids.
printf 'export LANE=gamma\nLANE_ACCOUNT=work\n' > "$FIX/proj-gamma/.lane-env"
LIST_OUT2="$(cd "$REPO" && bash "$ROOT/bin/lane" list)"
assert_eq "$(printf '%s\n' "$LIST_OUT2" | grep -c -E '^gamma[[:space:]].*[[:space:]]work$')" "1" \
  "lane list reads a bare-form (no export) LANE_ACCOUNT line"

# a failing hook must not report success
printf '#!/usr/bin/env bash\nexit 3\n' > "$REPO/.pi/lane-setup.sh"
( cd "$REPO" && bash "$ROOT/bin/lane" new delta work >/dev/null 2>&1 )
assert_status 1 $? "a failing hook makes lane new exit non-zero"
assert_eq "$([ -d "$FIX/proj-delta" ] && echo yes || echo no)" "yes" \
  "the half-made lane is left on disk for inspection, not silently removed"
rm -f "$REPO/.pi/lane-setup.sh"

# a present-but-non-executable hook must warn loudly and continue, never
# fail and never be silent (review finding 2): a missing chmod +x is a
# user error, not a broken lane, but a user who forgot it must not get a
# lane that prints "ready" with no mention that setup never ran.
printf '#!/usr/bin/env bash\ntrue\n' > "$REPO/.pi/lane-setup.sh"
chmod -x "$REPO/.pi/lane-setup.sh"
ZETA_ERR="$(cd "$REPO" && bash "$ROOT/bin/lane" new zeta work 2>&1 >/dev/null)"
ZETA_RC=$?
assert_status 0 "$ZETA_RC" "a non-executable hook still lets lane new succeed"
assert_eq "$(printf '%s\n' "$ZETA_ERR" | grep -c 'exists but is not executable')" "1" \
  "a present-but-non-executable hook prints a loud stderr warning, not silence"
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

# "a refused rm leaves the lane alone" above is protected by git itself:
# `git worktree remove` refuses a dirty worktree without --force (rc 128),
# so removing our own dirt check would NOT flip that assertion -- the real
# single-change discriminator for it is adding --force. cmd_rm's dirt
# check is defence in depth on top of git's refusal, not the only thing
# standing between a dirty lane and deletion. Pin the guarantee to OUR
# code (review finding 1), so a latent --force creeping in is caught here
# rather than only discovered once git's own default is relied on silently.
assert_eq "$(grep -c -- '--force' "$ROOT/bin/lane")" "0" \
  "bin/lane never invokes git worktree remove with --force"

# pin rewrites the account without touching the rest of .lane-env
( cd "$REPO" && bash "$ROOT/bin/lane" pin beta personal >/dev/null 2>&1 ) || true
mkdir -p "$HOME/.claude-personal"
( cd "$REPO" && bash "$ROOT/bin/lane" pin beta personal >/dev/null 2>&1 )
assert_eq "$(lane_pin_parse "$FIX/proj-beta/.lane-env")" "personal" "pin rewrites LANE_ACCOUNT"
assert_eq "$(grep -c '^export LANE=' "$FIX/proj-beta/.lane-env")" "1" \
  "pin leaves the other .lane-env lines intact"

# --- Important 1: pin must handle the BARE form, which lane_pin_parse (the
# reader, and the grammar the baseline spec requires) already accepts.
# Measured before this fix: pin printed "lane beta pinned to work", exited 0,
# changed the file not at all, and the shim went on billing the old account.
# The old sed required `^export LANE_ACCOUNT=`, and a sed that matches
# nothing still exits 0 -- which is why the success message was not a lie
# anyone could catch.
printf 'export LANE=beta\nLANE_ACCOUNT=personal\n' > "$FIX/proj-beta/.lane-env"
PIN_OUT="$(cd "$REPO" && bash "$ROOT/bin/lane" pin beta work 2>&1)"
PIN_RC=$?
assert_status 0 "$PIN_RC" "pin on a BARE-form .lane-env exits 0"
assert_eq "$(lane_pin_parse "$FIX/proj-beta/.lane-env")" "work" \
  "pin on a BARE-form .lane-env actually rewrites the account"
assert_eq "$(printf '%s\n' "$PIN_OUT" | grep -c 'pinned to work')" "1" \
  "pin reports the account it actually wrote"
assert_eq "$(grep -c '^export LANE=beta' "$FIX/proj-beta/.lane-env")" "1" \
  "pin on a BARE-form .lane-env leaves the other lines intact"
assert_eq "$(grep -c '^LANE_ACCOUNT=' "$FIX/proj-beta/.lane-env")" "0" \
  "the bare line is rewritten in place, not left behind beside a new one"

# pin reads its own write BACK, through the same parser the shim uses. The
# discriminating case is a .lane-env with no LANE_ACCOUNT line at all (hand
# edited, or truncated): the sed matches nothing, exits 0, and the mv
# succeeds -- so every write-side guard is satisfied and the file still does
# not name the requested account. Only reading it back catches that, and
# this is the exact shape of the shipped defect: a no-op sed reporting
# success. Asserted separately from the unwritable-file case below, which
# the mv guard catches on its own.
printf 'export LANE=beta\n# no account line here\n' > "$FIX/proj-beta/.lane-env"
NOACCT_ERR="$( (cd "$REPO" && bash "$ROOT/bin/lane" pin beta work 2>&1 >/dev/null) )"
NOACCT_RC=$?
assert_eq "$([ "$NOACCT_RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero" \
  "a pin whose sed matched nothing exits non-zero (the write is read back)"
assert_eq "$(printf '%s\n' "$NOACCT_ERR" | grep -c 'pin FAILED')" "1" \
  "the read-back failure names itself as a failed pin, not a silent success"
printf 'export LANE=beta\nexport LANE_ACCOUNT=work\n' > "$FIX/proj-beta/.lane-env"

# pin verifies its own write: if the file cannot be made to resolve to the
# requested account, pin must FAIL LOUDLY rather than report success. A
# read-only .lane-env makes the rewrite impossible without touching the sed.
chmod 444 "$FIX/proj-beta/.lane-env"; chmod 555 "$FIX/proj-beta"
PINFAIL_ERR="$( (cd "$REPO" && bash "$ROOT/bin/lane" pin beta personal 2>&1 >/dev/null) )"
PINFAIL_RC=$?
chmod 755 "$FIX/proj-beta"; chmod 644 "$FIX/proj-beta/.lane-env"
assert_eq "$([ "$PINFAIL_RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero" \
  "a pin that cannot write exits non-zero instead of reporting success"
assert_eq "$(printf '%s\n' "$PINFAIL_ERR" | grep -cE 'pin FAILED|could not rewrite')" "1" \
  "a failed pin says so on stderr"
assert_eq "$(lane_pin_parse "$FIX/proj-beta/.lane-env")" "work" \
  "a failed pin leaves the old account in place rather than a half-written one"

# --- Important 2: rm must delete the branch, so a lane name can be REUSED.
# Before this fix the worktree went and `lane/<name>` stayed, so `lane new
# alpha` died with "a branch named 'lane/alpha' already exists" -- and with
# the worktree gone, `lane list` could not show the blocker. HUB.md tells the
# hub to re-dispatch a missing lane, which is precisely what that blocked.
rm -f "$LANE/scratch.txt"          # alpha was made dirty by the rm test above
RM_OUT="$(cd "$REPO" && bash "$ROOT/bin/lane" rm alpha 2>&1)"
assert_status 0 $? "rm of a clean lane exits 0"
assert_eq "$(printf '%s\n' "$RM_OUT" | grep -c 'removed lane alpha')" "1" \
  "rm reports the removal"
assert_eq "$([ -d "$LANE" ] && echo yes || echo no)" "no" "rm removes the worktree"
assert_eq "$(git -C "$REPO" branch --list 'lane/alpha' | wc -l | tr -d ' ')" "0" \
  "rm deletes the lane/<name> branch, not just the worktree"
# the property that actually matters: the name can be used again
( cd "$REPO" && bash "$ROOT/bin/lane" new alpha work >/dev/null 2>&1 )
assert_status 0 $? "a removed lane's name can be reused by lane new"
assert_eq "$([ -d "$LANE" ] && echo yes || echo no)" "yes" \
  "the reused lane is actually created"

# -D is never INVOKED: a cleanup command must not silently discard unmerged
# work. Anchored to an executable position, because `git branch -D` also
# appears inside the printf that ADVISES the operator to run it by hand --
# an unanchored grep counts that string and cannot tell advice from action.
assert_eq "$(grep -cE '^[[:space:]]*(if[[:space:]]+)?git[[:space:]]+branch[[:space:]]+-D' "$ROOT/bin/lane")" "0" \
  "bin/lane never invokes git branch -D (the -D in its stderr advice is not a call)"
assert_eq "$(grep -cE '^[[:space:]]*(if[[:space:]]+)?git[[:space:]]+branch[[:space:]]+-d[[:space:]]' "$ROOT/bin/lane")" "1" \
  "bin/lane does delete the branch, with the safe -d form"
# an unmerged branch is KEPT and reported, not discarded
( cd "$REPO" && bash "$ROOT/bin/lane" new omega work >/dev/null 2>&1 )
echo unmerged > "$FIX/proj-omega/u.txt"
git -C "$FIX/proj-omega" add u.txt
git -C "$FIX/proj-omega" -c user.email=t@t -c user.name=t commit -qm unmerged
UNMERGED_ERR="$( (cd "$REPO" && bash "$ROOT/bin/lane" rm omega 2>&1 >/dev/null) )"
UNMERGED_RC=$?
assert_eq "$([ "$UNMERGED_RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero" \
  "rm of a lane with an unmerged branch exits non-zero"
assert_eq "$(printf '%s\n' "$UNMERGED_ERR" | grep -c 'unmerged')" "1" \
  "rm says the branch was kept because it is unmerged"
assert_eq "$(git -C "$REPO" branch --list 'lane/omega' | wc -l | tr -d ' ')" "1" \
  "an unmerged lane branch is KEPT, never force-deleted by a cleanup command"

# --- Important 6: `lanes/` must not read as dirt in the orchestrated repo.
# HUB.md step 2 writes briefs and status files into the repo's own checkout,
# so `?? lanes/` appeared immediately -- and cmd_rm refuses to remove a dirty
# lane, so untracked kit bookkeeping could block the whole cleanup path.
# --git-path prints a REPO-RELATIVE path for the main checkout (".git/info/
# exclude") and an absolute one from inside a linked worktree, so resolve it
# from the repo's own cwd rather than this suite's. (git resolves a
# worktree's info/exclude to the common dir's file, so the write bin/lane
# makes from inside the lane lands in this same file -- measured.)
EXCL2="$(cd "$REPO" && git rev-parse --git-path info/exclude && :)"
EXCL2="$REPO/${EXCL2#./}"
assert_eq "$(grep -qxF 'lanes/' "$EXCL2" 2>/dev/null && echo yes || echo no)" "yes" \
  "lane new adds lanes/ to the repo's .git/info/exclude"
mkdir -p "$REPO/lanes"; printf 'x\tGREEN\t1 of 1\tr\tm\twork\n' > "$REPO/lanes/x.status"
assert_eq "$(git -C "$REPO" status --porcelain)" "" \
  "a repo with a lanes/ directory full of kit bookkeeping still reads as clean"

# jcodemunch worktree manifest: stub binary at the explicit $HOME path. Called
# on create (with the lane dir) and on remove (after the worktree is gone, with
# a name that matches no branch); absent binary and SKIP never change lane's result.
mkdir -p "$HOME/.local/bin"
JLOG="$FIX/jcm.log"
printf '#!/bin/sh\necho "$@ $(cat)" >> "%s"\n' "$JLOG" > "$HOME/.local/bin/jcodemunch-mcp"; chmod +x "$HOME/.local/bin/jcodemunch-mcp"
waitlog() { local i; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do grep -q "$1" "$JLOG" 2>/dev/null && return; sleep 0.1; done; }
OUTJ="$(cd "$REPO" && bash "$ROOT/bin/lane" new jcm work 2>&1)"; RCJ=$?
waitlog "hook-event create"
assert_status 0 "$RCJ" "lane new with the jcodemunch stub exits 0"
assert_eq "$(grep -c 'hook-event create' "$JLOG")" "1" "lane new records the worktree with jcodemunch-mcp hook-event create"
assert_eq "$(grep -c "\"worktreePath\":\"[^\"]*/proj-jcm\"" "$JLOG")" "1" "...naming the lane dir as worktreePath"
assert_eq "$(printf '%s' "$OUTJ" | grep -c 'hook-event\|worktreePath')" "0" "the hook's output never reaches lane's output"
( cd "$REPO" && bash "$ROOT/bin/lane" rm jcm >/dev/null 2>&1 ); RCR=$?
waitlog "hook-event remove"
assert_status 0 "$RCR" "lane rm with the stub exits 0"
assert_eq "$(grep -c 'hook-event remove' "$JLOG")" "1" "lane rm records the removal"
assert_eq "$(grep 'hook-event remove' "$JLOG" | grep -c 'name":"pi-harness-lane-jcm')" "1" "...with a name no real branch carries, so jcodemunch deletes no lane/ branch"
: > "$JLOG"
( cd "$REPO" && PI_HARNESS_SKIP_JCM=1 bash "$ROOT/bin/lane" new jcm2 work >/dev/null 2>&1 ); sleep 0.5
assert_eq "$(wc -l < "$JLOG" | tr -d ' ')" "0" "PI_HARNESS_SKIP_JCM=1 never calls jcodemunch-mcp"
( cd "$REPO" && bash "$ROOT/bin/lane" rm jcm2 >/dev/null 2>&1 )
rm -f "$HOME/.local/bin/jcodemunch-mcp"
( cd "$REPO" && bash "$ROOT/bin/lane" new jcm3 work >/dev/null 2>&1 ); assert_status 0 $? "lane new succeeds with no jcodemunch-mcp installed"
( cd "$REPO" && bash "$ROOT/bin/lane" rm jcm3 >/dev/null 2>&1 ); assert_status 0 $? "lane rm succeeds with no jcodemunch-mcp installed"
printf '#!/bin/sh\nexit 7\n' > "$HOME/.local/bin/jcodemunch-mcp"; chmod +x "$HOME/.local/bin/jcodemunch-mcp"
( cd "$REPO" && bash "$ROOT/bin/lane" new jcm4 work >/dev/null 2>&1 ); assert_status 0 $? "lane new succeeds when jcodemunch-mcp fails"
( cd "$REPO" && bash "$ROOT/bin/lane" rm jcm4 >/dev/null 2>&1 ); assert_status 0 $? "lane rm succeeds when jcodemunch-mcp fails"

assert_summary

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
# Since ph-4d2w.7 a .lane-env with NO account line is another tool's lane and
# pin refuses it before writing (tested with the foreign lane below). The
# no-op sed is still possible on an account line the reader accepts and the
# writer's sed does not match: an indented one.
printf 'export LANE=beta\n  export LANE_ACCOUNT=personal\n' > "$FIX/proj-beta/.lane-env"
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
assert_eq "$(grep -qxF '/lanes/' "$EXCL2" 2>/dev/null && echo yes || echo no)" "yes" \
  "lane new adds the ANCHORED /lanes/ to the repo's .git/info/exclude"
mkdir -p "$REPO/lanes"; printf 'x\tGREEN\t1 of 1\tr\tm\twork\n' > "$REPO/lanes/x.status"
assert_eq "$(git -C "$REPO" status --porcelain)" "" \
  "a repo with a lanes/ directory full of kit bookkeeping still reads as clean"

# ph-yft0: an unanchored `lanes/` matches a lanes directory at ANY depth, so it
# also hid docs/lanes/ -- where repo-gates' lane-pending gate reads TRACKED
# lane reports. Goes red when the exclude is unanchored: docs/lanes/probe.md
# then reads as ignored and never shows in git status.
mkdir -p "$REPO/docs/lanes"; echo p > "$REPO/docs/lanes/probe.md"
( cd "$REPO" && git check-ignore -q docs/lanes/probe.md ); \
  assert_status 1 $? "docs/lanes/probe.md is NOT ignored (the exclude is anchored to the root)"
assert_eq "$(git -C "$REPO" status --porcelain --untracked-files=all)" "?? docs/lanes/probe.md" \
  "docs/lanes/ shows in git status while the top-level lanes/ stays hidden"
( cd "$REPO" && git check-ignore -q lanes/x.status ); \
  assert_status 0 $? "the top-level lanes/ is still ignored"
rm -rf "$REPO/docs"

# An exclude written by an older bin/lane carries the unanchored line; the next
# `lane new` rewrites it in place, and repeated runs never duplicate it.
printf 'lanes/\n/lanes/\nlanes/\n' >> "$EXCL2"
( cd "$REPO" && bash "$ROOT/bin/lane" new anc1 work >/dev/null 2>&1 ); assert_status 0 $? "lane new over a legacy exclude exits 0"
( cd "$REPO" && bash "$ROOT/bin/lane" new anc2 work >/dev/null 2>&1 ); assert_status 0 $? "a second lane new exits 0"
assert_eq "$(grep -cxF 'lanes/' "$EXCL2")" "0" "lane new rewrites a legacy unanchored lanes/ line"
assert_eq "$(grep -cxF '/lanes/' "$EXCL2")" "1" "exactly one /lanes/ line after repair and repeated runs"
assert_eq "$(grep -cxF '.lane-env' "$EXCL2")" "1" "exactly one .lane-env line after repeated runs"
( cd "$REPO" && bash "$ROOT/bin/lane" rm anc1 >/dev/null 2>&1 ); assert_status 0 $? "rm anc1"
( cd "$REPO" && bash "$ROOT/bin/lane" rm anc2 >/dev/null 2>&1 ); assert_status 0 $? "rm anc2"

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

# --- lane rm runs the repo's .pi/lane-done.sh with the lane's files ---
# Goes red when: the hook is not run, runs from the worktree, gets the wrong
# argv, or a failing hook still lets removal proceed.
mkdir -p "$REPO/lanes"
rm -f "$REPO/.pi/lane-setup.sh"
newlane() { ( cd "$REPO" && bash "$ROOT/bin/lane" new "$1" work >/dev/null 2>&1 ); }
rmlane()  { ( cd "$REPO" && bash "$ROOT/bin/lane" rm "$@" 2>&1 ); }
HOOKLOG="$FIX/hook.log"
printf '#!/usr/bin/env bash\n{ pwd -P; printf "%%s\\n" "$@"; } > "%s"\nexit "${HOOK_RC:-0}"\n' "$HOOKLOG" > "$REPO/.pi/lane-done.sh"
chmod +x "$REPO/.pi/lane-done.sh"
newlane dn1
echo b > "$REPO/lanes/dn1.brief.md"; echo r > "$REPO/lanes/dn1.report.md"
echo a > "$REPO/lanes/dn1-fix.brief.md"
RMOUT="$(HOOK_RC=0 rmlane dn1)"; assert_status 0 $? "rm with a succeeding hook exits 0"
REPO_P="$(cd "$REPO" && pwd -P)"
assert_eq "$(cat "$HOOKLOG")" "$(printf '%s\n' "$REPO_P" dn1 '' "$REPO_P/lanes/dn1.brief.md" "$REPO_P/lanes/dn1.report.md")" \
  "hook runs from the repo root with <name> '' <abs files>, and not the -fix files"
assert_eq "$([ -d "$FIX/proj-dn1" ] && echo yes || echo no)" "no" "rm removed the lane after the hook succeeded"
assert_eq "$([ -f "$REPO/lanes/dn1.brief.md" ] && echo yes || echo no)" "yes" "lane rm itself never moves a lane file"

# a failing hook keeps the lane, the files and the exit code non-zero
newlane dn2; echo b > "$REPO/lanes/dn2.brief.md"
RMOUT="$(HOOK_RC=3 rmlane dn2)"; assert_status 1 $? "rm exits non-zero when the hook fails"
assert_eq "$([ -d "$FIX/proj-dn2" ] && echo yes || echo no)" "yes" "a failed hook leaves the lane in place"
assert_eq "$(git -C "$REPO" branch --list lane/dn2 | wc -l | tr -d ' ')" "1" "a failed hook leaves the branch"
assert_eq "$(printf '%s' "$RMOUT" | grep -c 'lane-done.sh FAILED.*dn2\|lanes/dn2.brief.md')" "2" \
  "the failure message names the hook and the files"
RMOUT="$(HOOK_RC=0 rmlane dn2)"; assert_status 0 $? "rm can be re-run once the hook succeeds"

# no files: the hook is not run
rm -f "$HOOKLOG"; newlane dn3
RMOUT="$(rmlane dn3)"; assert_status 0 $? "rm with no lane files exits 0"
assert_eq "$([ -e "$HOOKLOG" ] && echo ran || echo skipped)" "skipped" "no lane files: the hook is not run"

# hook present but not executable: warn and continue
chmod -x "$REPO/.pi/lane-done.sh"; newlane dn4; echo b > "$REPO/lanes/dn4.brief.md"
RMOUT="$(rmlane dn4)"; assert_status 0 $? "rm with a non-executable hook still exits 0"
assert_eq "$(printf '%s' "$RMOUT" | grep -c 'lane-done.sh exists but is not executable')" "1" "a non-executable hook warns"
assert_eq "$([ -d "$FIX/proj-dn4" ] && echo yes || echo no)" "no" "...and removal proceeds"

# no hook, files exist: one notice
rm -f "$REPO/.pi/lane-done.sh"; newlane dn5; echo b > "$REPO/lanes/dn5.brief.md"; echo r > "$REPO/lanes/dn5.report.md"
RMOUT="$(rmlane dn5)"; assert_status 0 $? "rm with no hook and files exits 0"
assert_eq "$(printf '%s' "$RMOUT" | grep -c '2 lane file(s) left in place; no .pi/lane-done.sh exists')" "1" "no hook plus files prints the notice"
assert_eq "$(printf '%s' "$RMOUT" | grep -c "^ *$REPO_P/lanes/dn5\.\(brief\|report\)\.md\$")" "2" "the notice lists each file, one per line"
# no hook, no files: byte-for-byte the old output
newlane dn6
assert_eq "$(rmlane dn6)" "removed lane dn6" "no hook and no files: output is exactly as before"

# --- with a project issue: files of every round, found through bd ---
FIXBD="$FIX/bdrig"; mkdir -p "$FIXBD"
( cd "$FIXBD" && git init -q . && git config user.email r@e.com && git config user.name rig \
    && bd init --prefix rg >/dev/null 2>&1 )
export PI_HARNESS_BEADS_DIR="$FIXBD"
. "$ROOT/lib/beads.sh"
mkstep() { local id; id="$(beads_hub q "$1")"; beads_hub update "$id" --set-metadata "project_issue=$2" --set-metadata "brief=$3" >/dev/null; LASTID="$id"; }
mkstep build rg-76c "$REPO/lanes/bg.brief.md"
mkstep fix1 rg-76c "$REPO/lanes/bg-fix.brief.md"
mkstep other rg-999 "$REPO/lanes/bgx.brief.md"
for f in bg.brief.md bg.report.md bg-fix.brief.md bg-fix.report.md bg-fix.audit.md bgx.brief.md bgx.report.md; do echo x > "$REPO/lanes/$f"; done
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s"\n' "$HOOKLOG" > "$REPO/.pi/lane-done.sh"; chmod +x "$REPO/.pi/lane-done.sh"
newlane bggate
RMOUT="$(rmlane bggate rg-76c)"; assert_status 0 $? "rm with a project issue exits 0"
assert_eq "$(sed -n 2p "$HOOKLOG")" "rg-76c" "the hook receives the project issue"
assert_eq "$(tail -n +3 "$HOOKLOG" | sed "s|$REPO/lanes/||" | tr '\n' ' ')" \
  "bg-fix.audit.md bg-fix.brief.md bg-fix.report.md bg.brief.md bg.report.md " \
  "both rounds' files are passed, and a similarly named other lane's are not"

# files from two directories reach the hook
mkdir -p "$FIX/other/lanes"
mkstep two1 rg-two "$REPO/lanes/tw.brief.md"; mkstep two2 rg-two "$FIX/other/lanes/tw-fix.brief.md"
echo x > "$REPO/lanes/tw.brief.md"; echo x > "$FIX/other/lanes/tw-fix.brief.md"; echo x > "$FIX/other/lanes/tw-fix.report.md"
newlane tw; RMOUT="$(rmlane tw rg-two)"; assert_status 0 $? "rm with steps in two directories exits 0"
assert_eq "$(tail -n +3 "$HOOKLOG" | wc -l | tr -d ' ')" "3" "files from both directories reach the hook"
# no hook: the notice names the real directory's files
rm -f "$REPO/.pi/lane-done.sh"; echo x > "$FIX/other/lanes/tw-fix.brief.md"; newlane tw2
mkstep two3 rg-two2 "$FIX/other/lanes/tw-fix.brief.md"
RMOUT="$(rmlane tw2 rg-two2)"
assert_eq "$(printf '%s' "$RMOUT" | grep -c "$FIX/other/lanes/tw-fix.brief.md")" "1" "the no-hook notice names a file outside <repo>/lanes"
assert_eq "$(printf '%s' "$RMOUT" | grep -c '<repo>\|/lanes/;')" "0" "the notice does not claim a directory"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s"\n' "$HOOKLOG" > "$REPO/.pi/lane-done.sh"; chmod +x "$REPO/.pi/lane-done.sh"

# each block below gets its own hook log, so block order cannot change a result
sethook() { HOOKLOG="$FIX/hook-$1.log"; rm -f "$HOOKLOG"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s"\n' "$HOOKLOG" > "$REPO/.pi/lane-done.sh"; chmod +x "$REPO/.pi/lane-done.sh"; }
# A6: a stamped file inside the lane's own worktree is refused before the hook
sethook inside; newlane wt1; mkdir -p "$FIX/proj-wt1/lanes"; echo b > "$FIX/proj-wt1/lanes/wt1.brief.md"
mkstep wt rg-wt "$FIX/proj-wt1/lanes/wt1.brief.md"
RMOUT="$(rmlane wt1 rg-wt)"; assert_status 1 $? "a lane file inside the worktree makes rm exit non-zero"
assert_eq "$(printf '%s' "$RMOUT" | grep -c "inside the worktree of wt1")" "1" "the refusal says the file is inside the worktree"
assert_eq "$(printf '%s' "$RMOUT" | grep -c "proj-wt1/lanes/wt1.brief.md")" "1" "the refusal names the file"
assert_eq "$([ -f "$FIX/proj-wt1/lanes/wt1.brief.md" ] && echo yes || echo no)" "yes" "the in-worktree file is kept"
assert_eq "$([ -e "$HOOKLOG" ] && echo ran || echo skipped)" "skipped" "the hook is not run on refusal"
# a stamp reaching the worktree through <symlink>/.. is refused (cd -P)
sethook dotdot; newlane dd1; mkdir -p "$FIX/proj-dd1/lanes/sub"; echo b > "$FIX/proj-dd1/lanes/dd1.brief.md"
ln -s "$FIX/proj-dd1/lanes/sub" "$FIX/lkdd"
mkstep dd rg-dd "$FIX/lkdd/../dd1.brief.md"
RMOUT="$(rmlane dd1 rg-dd)"; assert_status 1 $? "a ..-through-symlink stamp into the worktree is refused"
assert_eq "$(printf '%s' "$RMOUT" | grep -c "inside the worktree of dd1")" "1" "the ..-through-symlink refusal says the file is inside the worktree"
assert_eq "$([ -f "$FIX/proj-dd1/lanes/dd1.brief.md" ] && echo yes || echo no)" "yes" "the ..-through-symlink file is kept"
assert_eq "$([ -e "$HOOKLOG" ] && echo ran || echo skipped)" "skipped" "the hook is not run for a ..-through-symlink stamp"
rm -f "$FIX/lkdd"
# a stamp file that is itself a symlink is refused, whatever it points at
sethook symlink; newlane sl1; mkdir -p "$FIX/proj-sl1/lanes" "$FIX/sl1"
echo b > "$FIX/proj-sl1/lanes/sl1.brief.md"; ln -s "$FIX/proj-sl1/lanes/sl1.brief.md" "$FIX/sl1/sl.brief.md"
mkstep sl rg-sl "$FIX/sl1/sl.brief.md"
RMOUT="$(rmlane sl1 rg-sl)"; assert_status 1 $? "a symlinked stamp file is refused"
assert_eq "$(printf '%s' "$RMOUT" | grep -c 'are symlinks')" "1" "the refusal says the lane file is a symlink"
assert_eq "$(printf '%s' "$RMOUT" | grep -c 'sl1/sl.brief.md')" "1" "the symlinked file is named"
assert_eq "$([ -f "$FIX/proj-sl1/lanes/sl1.brief.md" ] && echo yes || echo no)" "yes" "the symlink's target is kept"
assert_eq "$([ -e "$HOOKLOG" ] && echo ran || echo skipped)" "skipped" "the hook is not run for a symlinked stamp"
# a symlink pointing outside the worktree is refused too, on a lane of its own
sethook symout; newlane wt5; mkdir -p "$FIX/out5"; echo b > "$FIX/out5/real.txt"; ln -s "$FIX/out5/real.txt" "$FIX/out5/sl5.brief.md"
mkstep wt5 rg-wt5 "$FIX/out5/sl5.brief.md"
RMOUT="$(rmlane wt5 rg-wt5)"; assert_status 1 $? "a symlinked stamp file pointing outside is refused too"
assert_eq "$(printf '%s' "$RMOUT" | grep -c 'are symlinks')" "1" "the outside symlink refusal says the lane file is a symlink"
assert_eq "$(printf '%s' "$RMOUT" | grep -c 'out5/sl5.brief.md')" "1" "the outside symlink is named"
assert_eq "$([ -d "$FIX/proj-wt5" ] && echo yes || echo no)" "yes" "the outside-symlink lane is kept"
assert_eq "$([ -e "$HOOKLOG" ] && echo ran || echo skipped)" "skipped" "the hook is not run for an outside symlink"
# an empty-stem stamp (.brief.md) is refused
sethook empty; newlane emp1; mkdir -p "$FIX/emp1"; echo x > "$FIX/emp1/.brief.md"
mkstep emp rg-emp "$FIX/emp1/.brief.md"
RMOUT="$(rmlane emp1 rg-emp)"; assert_status 1 $? "an empty-stem stamp is refused"
assert_eq "$(printf '%s' "$RMOUT" | grep -c 'empty or dot-leading stem')" "1" "the empty-stem refusal names the stem"
assert_eq "$([ -e "$HOOKLOG" ] && echo ran || echo skipped)" "skipped" "the hook is not run for an empty-stem stamp"
assert_eq "$([ -d "$FIX/proj-emp1" ] && echo yes || echo no)" "yes" "an empty-stem stamp removes nothing"
# a dot-stem stamp (..brief.md, stem ".") is refused like the empty stem
sethook dot; newlane dot1; mkdir -p "$FIX/dot1"; echo x > "$FIX/dot1/..brief.md"
mkstep dot rg-dot "$FIX/dot1/..brief.md"
RMOUT="$(rmlane dot1 rg-dot)"; assert_status 1 $? "a dot-stem stamp is refused"
assert_eq "$(printf '%s' "$RMOUT" | grep -c 'empty or dot-leading stem')" "1" "the dot-stem refusal names the stem"
assert_eq "$(printf '%s' "$RMOUT" | grep -c '\.\.brief\.md')" "1" "the dot-stem stamp is named"
assert_eq "$([ -e "$HOOKLOG" ] && echo ran || echo skipped)" "skipped" "the hook is not run for a dot-stem stamp"
assert_eq "$([ -d "$FIX/proj-dot1" ] && echo yes || echo no)" "yes" "a dot-stem stamp removes nothing"
# a stamp typed in another letter case is the same directory: refused (case-insensitive volumes only)
sethook case; newlane cv1; mkdir -p "$FIX/proj-cv1/lanes"; echo b > "$FIX/proj-cv1/lanes/cv1.brief.md"
# probe: is a case-variant spelling of a directory this block made the same directory?
UP="$(printf '%s' "$FIX/proj-cv1" | tr 'a-z' 'A-Z')"
if [ -d "$UP" ] && [ "$UP" != "$FIX/proj-cv1" ]; then
  mkstep cv rg-cv "$UP/lanes/cv1.brief.md"
  RMOUT="$(rmlane cv1 rg-cv)"; assert_status 1 $? "a case-variant stamp into the worktree is refused"
  assert_eq "$(printf '%s' "$RMOUT" | grep -c 'inside the worktree of cv1')" "1" "the case-variant refusal says the file is inside the worktree"
  assert_eq "$([ -f "$FIX/proj-cv1/lanes/cv1.brief.md" ] && echo yes || echo no)" "yes" "the case-variant file is kept"
else
  assert_skip "case-variant stamp" "this volume is case-sensitive"
fi
# a stamped report outside the brief's directory is passed; a duplicate is not repeated
sethook rep; mkdir -p "$FIX/docs/lanes" "$FIX/bd2"
echo x > "$FIX/bd2/rp.brief.md"; echo x > "$FIX/bd2/rp.report.md"; echo x > "$FIX/docs/lanes/rp-r1.md"
mkstep rp rg-rp "$FIX/bd2/rp.brief.md"
beads_hub update "$LASTID" --set-metadata "report=$FIX/docs/lanes/rp-r1.md" >/dev/null
mkstep rp2 rg-rp "$FIX/bd2/rp.brief.md"
beads_hub update "$LASTID" --set-metadata "report=$FIX/bd2/rp.report.md" >/dev/null
newlane rp; RMOUT="$(rmlane rp rg-rp)"; assert_status 0 $? "rm with a stamped report elsewhere exits 0"
assert_eq "$(tail -n +3 "$HOOKLOG" | sed "s|$FIX/||" | tr '\n' ' ')" "bd2/rp.brief.md bd2/rp.report.md docs/lanes/rp-r1.md " \
  "the stamped report outside the brief's directory is passed, once"
# a stamped report that is a symlink is refused too
sethook replink; echo x > "$FIX/docs/real.md"; ln -s "$FIX/docs/real.md" "$FIX/docs/lanes/rl.md"; echo x > "$FIX/bd2/rl.brief.md"
mkstep rl rg-rl "$FIX/bd2/rl.brief.md"
beads_hub update "$LASTID" --set-metadata "report=$FIX/docs/lanes/rl.md" >/dev/null
newlane rl; RMOUT="$(rmlane rl rg-rl)"; assert_status 1 $? "a symlinked stamped report is refused"
assert_eq "$([ -e "$HOOKLOG" ] && echo ran || echo skipped)" "skipped" "the hook is not run for a symlinked report"

# a stamp that is not *.brief.md is refused, not skipped
mkstep odd rg-odd "$FIX/other/lanes/notes.md"; newlane odd1
RMOUT="$(rmlane odd1 rg-odd)"; assert_status 1 $? "a non-.brief.md stamp makes rm exit non-zero"
assert_eq "$(printf '%s' "$RMOUT" | grep -c 'notes.md')" "1" "the offending stamp is named"
assert_eq "$([ -d "$FIX/proj-odd1" ] && echo yes || echo no)" "yes" "a bad stamp removes nothing"

# a bd failure fails rm loudly and removes nothing
newlane bgfail
RMOUT="$(PI_HARNESS_BEADS_DIR="$FIX/no-such-rig" rmlane bgfail rg-76c)"; assert_status 1 $? "a bd failure makes rm exit non-zero"
assert_eq "$([ -d "$FIX/proj-bgfail" ] && echo yes || echo no)" "yes" "a bd failure removes nothing"
rmlane bgfail >/dev/null

# --- a lane another tool made (repo-gates' scripts/lane.sh) is not ours ---
# Goes red when: list stops marking it, or rm or pin acts on it.
git -C "$REPO" worktree add -q -b lane/foreign "$FIX/proj-foreign" >/dev/null 2>&1
printf 'export LANE=foreign\nexport E2E_PORT=3210\n' > "$FIX/proj-foreign/.lane-env"
newlane kitl
LSOUT="$(cd "$REPO" && bash "$ROOT/bin/lane" list 2>&1)"
assert_eq "$(printf '%s\n' "$LSOUT" | grep '^foreign ' | grep -c '(not managed here)')" "1" \
  "list shows a sibling worktree whose .lane-env has no account line as not managed here"
assert_eq "$(printf '%s\n' "$LSOUT" | grep '^kitl ' | grep -c 'work$')" "1" \
  "...while this kit's lanes still list their account"
FOUT="$(rmlane foreign)"; assert_status 1 $? "rm refuses a lane this kit did not make"
assert_eq "$(printf '%s' "$FOUT" | grep -c 'foreign at .* is not managed here')" "1" "...naming it"
assert_eq "$([ -d "$FIX/proj-foreign" ] && echo yes || echo no)" "yes" "...and the foreign worktree survives rm"
assert_eq "$(git -C "$REPO" branch --list lane/foreign | wc -l | tr -d ' ')" "1" "...and so does its branch"
POUT="$(cd "$REPO" && bash "$ROOT/bin/lane" pin foreign work 2>&1)"; assert_status 1 $? "pin refuses a lane this kit did not make"
assert_eq "$(printf '%s' "$POUT" | grep -c 'foreign at .* is not managed here')" "1" "...naming it"
assert_eq "$(grep -c LANE_ACCOUNT "$FIX/proj-foreign/.lane-env")" "0" "...and writes no account line into it"
assert_eq "$(rmlane kitl)" "removed lane kitl" "this kit's own lane is still removed as before"
git -C "$REPO" worktree remove --force "$FIX/proj-foreign"; git -C "$REPO" branch -q -D lane/foreign

# --- lane size: the change measured against the commit the lane started from ---
# Goes red when: new stops recording LANE_BASE, the counts come from the wrong
# commit, or a missing base writes a number instead of a refusal.
newlane sz
SZ="$FIX/proj-sz"
assert_eq "$(sed -n 's/^export LANE_BASE=//p' "$SZ/.lane-env")" "$(git -C "$REPO" rev-parse HEAD)" \
  "lane new records the commit it started from as LANE_BASE"
mkstep size rg-size "$REPO/lanes/sz.brief.md"; SZI="$LASTID"
SZOUT="$(cd "$REPO" && bash "$ROOT/bin/lane" size sz "$SZI" 2>&1)"; assert_status 0 $? "size exits 0 on a lane with no change"
assert_eq "$SZOUT" "SIZE files=0 +0 -0" "a lane with no change gets zeros"
# f.txt has 2 lines at the base: +3 -1 is growth of 2, more than a third.
printf 'one\nthree\nfour\nfive\n' > "$SZ/f.txt"
printf 'a\nb\n' > "$SZ/new.txt"; git -C "$SZ" add new.txt; git -C "$SZ" commit -qm sz
SZOUT="$(cd "$REPO" && bash "$ROOT/bin/lane" size sz "$SZI" 2>&1)"
assert_eq "$SZOUT" "SIZE files=2 +5 -1 grew=f.txt" \
  "a known diff gets files=2 +5 -1, and names the file that grew by more than a third (not the new one)"
assert_eq "$(beads_hub show "$SZI" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d; print((r.get("notes") or "").splitlines()[-1])')" \
  "SIZE files=2 +5 -1 grew=f.txt" "the size is noted on the issue"
assert_eq "$(beads_red_notes "$SZI")" "0" "a SIZE note is never counted as a RED round"
sed -i.bak '/^export LANE_BASE=/d' "$SZ/.lane-env"; rm -f "$SZ/.lane-env.bak"
SZOUT="$(cd "$REPO" && bash "$ROOT/bin/lane" size sz "$SZI" 2>&1)"; assert_status 1 $? "size exits 1 when the base is missing"
assert_eq "$(printf '%s' "$SZOUT" | grep -c 'records no LANE_BASE; size not measured')" "1" \
  "a missing base is reported"
assert_eq "$(beads_hub show "$SZI" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d; print(len((r.get("notes") or "").splitlines()))')" \
  "2" "a missing base writes no note, so no wrong number (still the two notes above)"
unset PI_HARNESS_BEADS_DIR

assert_summary

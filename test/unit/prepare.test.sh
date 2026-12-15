#!/usr/bin/env bash
# bin/prepare: worktree, pour, stamps and the brief's Issue line as one
# command, from the orchestrated repo, against a mktemp kit database.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
FIX="$(cd "$FIX" && pwd -P)"
export HOME="$FIX/home"; mkdir -p "$HOME/.claude-work"
export PI_HARNESS_SKIP_JCM=1 PI_HARNESS_SKIP_HEARTBEAT=1
# Existing sections do not exercise the baseline run; its own section unsets this.
export PREPARE_SKIP_BASELINE=1

KIT="$FIX/kit"; mkdir -p "$KIT/.beads/formulas"
( cd "$KIT" && git init -q . && git config user.email k@k && git config user.name k \
    && bd init --prefix kit >/dev/null 2>&1 )
cp "$ROOT/.beads/formulas/lane.formula.toml" "$KIT/.beads/formulas/"
export PI_HARNESS_BEADS_DIR="$KIT"
. "$ROOT/lib/beads.sh"; . "$ROOT/lib/brief.sh"; . "$ROOT/lib/resolve.sh"

REPO="$FIX/proj"; mkdir -p "$REPO/lanes" "$REPO/docs/lanes"
git -C "$REPO" init -q; git -C "$REPO" config user.email t@t; git -C "$REPO" config user.name t
echo one > "$REPO/f.txt"; git -C "$REPO" add f.txt; git -C "$REPO" commit -qm one

mkbrief() { # <stem> [tier] [verify]
  cat > "$REPO/lanes/$1.brief.md" <<EOB
# Lane: $1
- Objective: make $1 true
- Tier: ${2:-feature}
- Files in scope: src/$1.ts
- Verify: ${3:-bun test}
- Report: $REPO/docs/lanes/$1.report.md
- Issue: <filled in by bin/prepare>
- Account: work
- Authorized: none
- Done means: counts with denominators
- Do not run: the global gate
EOB
}
prep() { ( cd "$REPO" && bash "$ROOT/bin/prepare" "$@" ); }
meta() { beads_hub show "$1" --json | python3 -c "import json,sys; d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d; print((r.get('metadata') or {}).get('$2',''))"; }
builds() { beads_hub list --all -n 0 --json | python3 -c "import json,sys; print(sum(1 for r in json.load(sys.stdin) if r.get('title')=='Build lane $1'))"; }
kv() { printf '%s\n' "$OUT" | awk -F'\t' -v k="$1" '$1==k{print $2}'; }

# ===== a new lane, prepared in one command =====
# Goes red when: any of the four steps is skipped, or a value lands on the
# wrong step.
mkbrief auth
OUT="$(prep rg-1 auth work "$REPO/lanes/auth.brief.md" 2>/dev/null)"; assert_status 0 $? "prepare exits 0 on a new lane"
DIR="$(kv dir)"; BUILD="$(kv build)"
assert_eq "$DIR" "$FIX/proj-auth" "it prints the lane dir, a sibling of the repo"
assert_eq "$(lane_pin_parse "$DIR/.lane-env")" "work" "the worktree is made and pinned to the account"
assert_eq "$(for k in molecule build verify audit gate; do [ -n "$(kv $k)" ] && echo y; done | wc -l | tr -d ' ')" "5" \
  "it prints the molecule and all four step ids"
assert_eq "$(meta "$BUILD" report)" "$REPO/docs/lanes/auth.report.md" "the build step carries the brief's Report path"
assert_eq "$(meta "$BUILD" brief)" "$REPO/lanes/auth.brief.md" "...the brief's absolute path"
assert_eq "$(meta "$BUILD" project_issue)" "rg-1" "...and the project issue"
assert_eq "$(brief_field "$REPO/lanes/auth.brief.md" Issue)" "$BUILD" "the brief's Issue line names the build step"
brief_validate "$REPO/lanes/auth.brief.md" 2>/dev/null; assert_status 0 $? "the prepared brief validates"
DOUT="$(cd "$REPO" && bash "$ROOT/bin/dispatch" lanes/auth.brief.md "$DIR" "$BUILD" 2>&1)"
assert_status 0 $? "bin/dispatch takes the prepared brief, dir and step as they are"
assert_eq "$(cut -f1 <<<"$DOUT")" "auth" "...and spawns the lane's actor"

# ===== a brief is prepared once =====
OUT2="$(prep rg-1 auth work "$REPO/lanes/auth.brief.md" 2>&1)"; assert_status 2 $? "a second prepare of the same brief is refused"
assert_eq "$(printf '%s' "$OUT2" | grep -c 'already names step')" "1" "...saying it was prepared once"
assert_eq "$(builds auth)" "1" "...and pours nothing"

# ===== a fix round reuses the lane's worktree =====
mkbrief auth-fix
OUT="$(prep rg-1 auth work "$REPO/lanes/auth-fix.brief.md" 2>/dev/null)"; assert_status 0 $? "a fix round on an existing lane exits 0"
assert_eq "$(kv dir)" "$DIR" "...in the same worktree"
assert_eq "$(builds auth-fix)" "1" "...with its own molecule, named for the fix brief's actor"
assert_eq "$(beads_project_briefs rg-1 | sort | tr '\n' ' ')" "$REPO/lanes/auth-fix.brief.md $REPO/lanes/auth.brief.md " \
  "both rounds are found through the project issue, as bin/lane rm needs"
mkbrief auth-fix2
OUT="$(prep rg-1 auth personal "$REPO/lanes/auth-fix2.brief.md" 2>&1)"; assert_status 2 $? "a fix round with another account is refused"
assert_eq "$(builds auth-fix2)" "0" "...and pours nothing"

# ===== refusals before any change =====
mkbrief tr tracer
OUT="$(prep rg-2 tr work "$REPO/lanes/tr.brief.md" 2>&1)"; assert_status 2 $? "a brief that cannot be dispatched is refused"
assert_eq "$([ -e "$FIX/proj-tr" ] && echo made || echo none)" "none" "...before any worktree is made"
assert_eq "$(builds tr)" "0" "...and before any pour"
mkbrief nf; sed -i.bak '/^- Authorized:/d' "$REPO/lanes/nf.brief.md"
OUT="$(prep rg-2 nf work "$REPO/lanes/nf.brief.md" 2>&1)"; assert_status 2 $? "a brief that does not validate is refused"
assert_eq "$([ -e "$FIX/proj-nf" ] && echo made || echo none)" "none" "...before any worktree is made"
git -C "$REPO" worktree add -q -b lane/foreign "$FIX/proj-foreign" >/dev/null 2>&1
printf 'export LANE=foreign\nexport E2E_PORT=3210\n' > "$FIX/proj-foreign/.lane-env"
mkbrief fo
OUT="$(prep rg-2 foreign work "$REPO/lanes/fo.brief.md" 2>&1)"; assert_status 2 $? "a worktree another tool made is never reused"
assert_eq "$(builds fo)" "0" "...and nothing is poured"
cp "$REPO/lanes/auth.brief.md" "$REPO/lanes/x.md"
OUT="$(prep rg-2 x work "$REPO/lanes/x.md" 2>&1)"; assert_status 2 $? "a brief not named <stem>.brief.md is refused"

# ===== a failure after the pour undoes the whole run =====
# Goes red when: a failed stamp leaves the molecule, the new worktree or the
# edited brief behind.
REALBD="$(command -v bd)"; SHIM="$FIX/shim"; mkdir -p "$SHIM"
cat > "$SHIM/bd" <<EOF
#!/usr/bin/env bash
case "\$*" in *'update '*'--set-metadata report='*) exit 1 ;; *) exec "$REALBD" "\$@" ;; esac
EOF
chmod +x "$SHIM/bd"
mkbrief un
OUT="$(cd "$REPO" && PATH="$SHIM:$PATH" bash "$ROOT/bin/prepare" rg-3 un work "$REPO/lanes/un.brief.md" 2>&1)"
assert_status 1 $? "a stamp that fails makes prepare exit 1"
assert_eq "$(printf '%s' "$OUT" | grep -c 'undone; nothing of this run is left')" "1" "...and it says the run was undone"
assert_eq "$(builds un)" "0" "...the poured molecule is burned"
assert_eq "$([ -e "$FIX/proj-un" ] && echo left || echo removed)" "removed" "...the worktree it made is removed"
assert_eq "$(git -C "$REPO" branch --list lane/un | wc -l | tr -d ' ')" "0" "...with its branch"
assert_eq "$(brief_field "$REPO/lanes/un.brief.md" Issue)" "<filled in by bin/prepare>" "...and the brief still holds its placeholder"
OUT="$(prep rg-3 un work "$REPO/lanes/un.brief.md" 2>/dev/null)"; assert_status 0 $? "...so the same command runs clean afterwards"

# ===== the brief's Verify runs once on the base =====
# Goes red when: prepare stops running Verify, hides its result, refuses
# instead of warning, or ignores the opt-out.
unset PREPARE_SKIP_BASELINE
mkbrief bg feature 'echo "3 of 3 passed"'
OUT="$(prep rg-4 bg work "$REPO/lanes/bg.brief.md" 2>&1)"; assert_status 0 $? "a green Verify on the base: prepare exits 0"
assert_eq "$(printf '%s' "$OUT" | grep -c '^baseline: 3 of 3 passed (exit 0)$')" "1" "...and prints the baseline with the run's own summary"
assert_eq "$(printf '%s' "$OUT" | grep -c 'WARNING')" "0" "...with no warning"
mkbrief bf feature 'echo "2 of 75 failed"; exit 1'
OUT="$(prep rg-4 bf work "$REPO/lanes/bf.brief.md" 2>&1)"; assert_status 0 $? "a red Verify on the base does not refuse"
assert_eq "$(printf '%s' "$OUT" | grep -c '^baseline: 2 of 75 failed (exit 1)$')" "1" "...it prints the baseline line"
assert_eq "$(printf '%s' "$OUT" | grep -c 'WARNING: Verify is not green on the base')" "1" "...and warns to fix the brief before dispatch"
assert_eq "$(builds bf)" "1" "...and the lane is still poured"
mkbrief bs feature 'echo should-not-run > "$PWD/ran.txt"'
OUT="$(PREPARE_SKIP_BASELINE=1 prep rg-4 bs work "$REPO/lanes/bs.brief.md" 2>&1)"; assert_status 0 $? "PREPARE_SKIP_BASELINE=1: prepare exits 0"
assert_eq "$(printf '%s' "$OUT" | grep -c '^baseline: skipped')" "1" "...and says it skipped"
assert_eq "$([ -e "$FIX/proj-bs/ran.txt" ] && echo ran || echo skipped)" "skipped" "...without running Verify"

assert_summary

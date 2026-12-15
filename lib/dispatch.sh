#!/usr/bin/env bash
# Tier -> model and thinking level, and the guardrails that are enforced
# rather than requested.
# Pure: this file never spawns anything. bin/dispatch prints what the hub runs.
DISPATCH_HAIKU='claude-acct/auto/claude-haiku-5-5'
DISPATCH_SONNET='claude-acct/auto/claude-sonnet-5-5'
DISPATCH_OPUS='claude-acct/auto/claude-opus-5-5'

# This kit's own absolute root, resolved from this file rather than from the
# caller's cwd. The task string has to name bin/verdict by absolute path:
# the builder runs with cwd set to the lane worktree, which is a SIBLING of
# the repo and contains no copy of this kit, and `spawn` cannot hand it an
# environment variable.
DISPATCH_KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
# The builder's task names the database by BEADS_KIT_ROOT. Loaded here so this
# file does not depend on its caller's load order. Safe to load twice.
. "$DISPATCH_KIT_ROOT/lib/beads.sh"

# The routing table is DATA, shared with the spawn guard extension and the
# policy text, so the three cannot drift apart silently: only rows marked
# "lane" in column 4 are tiers a brief may carry. A model with no thinking
# level is half a decision -- an unset level means "whatever the child's
# startup default is", which is how a mechanical lane ends up reasoning at
# the hub's effort -- so both come from the same row or neither does.
DISPATCH_TIERS_FILE="$DISPATCH_KIT_ROOT/policy/spawn-tiers.tsv"

dispatch_tier_field() { # <tier> <column-number> -> value | 2
  local v
  case "${1-}" in
    # A tracer lane is ambiguous or cross-cutting: the hub plans it itself
    # rather than handing a cheap model a question it cannot scope.
    tracer) printf 'dispatch: tier "tracer" is not delegated; the hub plans it\n' >&2; return 2 ;;
  esac
  v="$(awk -F'\t' -v t="${1-}" -v c="${2-}" \
        '!/^#/ && $1==t && $4=="lane" {print $c; exit}' "$DISPATCH_TIERS_FILE" 2>/dev/null)"
  [ -n "$v" ] || { printf 'dispatch: unknown tier %q\n' "${1-}" >&2; return 2; }
  printf '%s\n' "$v"
}
dispatch_model_for_tier()    { dispatch_tier_field "${1-}" 2; } # <tier> -> model | 2
dispatch_thinking_for_tier() { dispatch_tier_field "${1-}" 3; } # <tier> -> thinking level | 2

# Kept equal to LEVELS in extensions/spawn-guard.ts (dispatch.test.sh checks).
DISPATCH_LEVELS='off minimal low medium high xhigh max'

# The tier table is the default; a brief may OVERRIDE it with `- Model:` and
# `- Thinking:` when the planner judges the table's row wrong for this lane.
# An override is an experiment being measured (bin/dispatch notes every
# route on the issue, next to the verdict), so it must say why: the planner
# sees a cheap model fail but never sees overspend, and a required reason is
# the only friction against drifting upward.
dispatch_route() { # <brief> -> model<TAB>thinking<TAB>via | 2
  local brief="${1-}" tier model thinking why w ok=0
  tier="$(brief_tier "$brief")" || return 2
  model="$(brief_field "$brief" Model)"; thinking="$(brief_field "$brief" Thinking)"
  # An unfilled template line is no override, as a leftover Tier reason is no reason.
  brief_is_placeholder "$model" && model=''
  brief_is_placeholder "$thinking" && thinking=''
  if [ -z "$model$thinking" ]; then
    model="$(dispatch_model_for_tier "$tier")" || return 2
    thinking="$(dispatch_thinking_for_tier "$tier")" || return 2
    # "No builder on Opus without an explicit note in the brief" was a rule in
    # the spec and nothing in the code. The deep tier is the only way the
    # TABLE reaches Opus, so the note is required here, where it cannot be skipped.
    if [ "$tier" = deep ]; then
      why="$(brief_field "$brief" 'Tier reason')" && ! brief_is_placeholder "$why" || {
        printf 'dispatch: tier "deep" needs a filled-in "- Tier reason:" line in the brief\n' >&2; return 2; }
    fi
    printf '%s\t%s\ttier:%s\n' "$model" "$thinking" "$tier"
    return 0
  fi
  # Runs for its refusal only: an override must not delegate a tracer lane.
  dispatch_model_for_tier "$tier" >/dev/null || return 2
  [ -n "$model" ] && [ -n "$thinking" ] || {
    printf 'dispatch: an override needs BOTH "- Model:" and "- Thinking:" in the brief\n' >&2; return 2; }
  case "$model" in
    claude-acct/?*/?*) ;;
    *) printf 'dispatch: override model %q is not a claude-acct/<account>/<model> model\n' "$model" >&2; return 2 ;;
  esac
  for w in $DISPATCH_LEVELS; do [ "$thinking" = "$w" ] && ok=1; done
  [ "$ok" = 1 ] || {
    printf 'dispatch: override thinking %q is not one of: %s\n' "$thinking" "$DISPATCH_LEVELS" >&2; return 2; }
  why="$(brief_field "$brief" 'Model reason')" && ! brief_is_placeholder "$why" || {
    printf 'dispatch: an override needs a filled-in "- Model reason:" line in the brief\n' >&2; return 2; }
  printf '%s\t%s\toverride:%s\n' "$model" "$thinking" "$tier"
}

# A model auditing its own work is the main way a green goes unearned, so the
# auditor is always the OTHER tier. Deterministic, so a rerun audits the same way.
#
# WIRED. `bin/lanes audit-assign` (mechanical: bd's own ownership check
# refuses close/reassign by anyone but the holder once the gate bead is
# CLAIMED -- in_progress -- for the auditor; a merely-assigned-but-open
# gate is NOT enough, it can be reassigned by anyone, see bin/lanes's
# header comment) and `bin/lanes audit`'s builder-lookup check (advisory, a
# second layer) together enforce that the auditor is a different ACTOR
# from the builder; this function picks that auditor's MODEL. Independence
# is the different actor and its fresh context, not a different model: every
# audit runs on Sonnet, the `review` row of policy/spawn-tiers.tsv. Sonnet's
# work used to go to Haiku ("the other tier"); owner ruling 2026-11-25: the
# cheapest model is the wrong judge of anything the audit task did not list.
dispatch_audit_model() { # <builder-model> -> the auditor's model
  printf '%s\n' "$DISPATCH_SONNET"
}

dispatch_spawn_args() { # <brief> <lane-dir> <issue> -> name<TAB>model<TAB>thinking<TAB>cwd<TAB>task | 2
  local brief="${1-}" dir="${2-}" issue="${3-}" route model thinking lane absbrief report
  brief_validate "$brief" || return 2
  [ -n "$issue" ] || { printf 'dispatch: no issue id given\n' >&2; return 2; }
  route="$(dispatch_route "$brief")" || return 2
  model="$(cut -f1 <<<"$route")"; thinking="$(cut -f2 <<<"$route")"
  lane="$(basename "$brief" .brief.md)"
  report="$(brief_field "$brief" Report)" || return 2
  # The brief path is made ABSOLUTE here, and this is the whole fix for the
  # measured Critical-1a defect: the task string used to interpolate whatever
  # the hub typed, docs/HUB.md prescribed the relative `lanes/<name>.brief.md`,
  # and the builder's cwd is the sibling lane worktree -- so the builder was
  # told to read a path that does not exist from where it stands. A cheap
  # model told to read a missing file improvises, which is the worst possible
  # outcome for a kit whose entire safety story is "the brief bounds the lane".
  absbrief="$(cd "$(dirname "$brief")" 2>/dev/null && pwd -P)/$(basename "$brief")"
  # The task is a POINTER to the brief, never the brief's text: the hub's own
  # context pays for anything it inlines into a spawn call. It carries exactly
  # the three things a builder cannot derive from where it stands -- which
  # issue is its, which kit commands reach the kit's database (absolute,
  # because the lane worktree holds no copy of this kit; bin/record and
  # bin/verdict find the database themselves, so the task names no `bd -C`),
  # and which actor it is. `spawn` has no
  # `env` argument, so none of these can arrive any other way.
  printf '%s\t%s\t%s\t%s\tRead %s and execute it. Your issue is %s. Facts and rulings go to the kit database only through: %s/bin/record %s remember|recall|note. A bare bd in your cwd reaches the database of the repository: do not write it. When done run: %s/bin/verdict %s %s GREEN "<n> of <m>" %q -- or RED with the same counts form. Counts must carry a denominator. Your answer to me is that one verdict line and nothing else.\n' \
    "$lane" "$model" "$thinking" "$dir" "$absbrief" "$issue" \
    "$DISPATCH_KIT_ROOT" "$lane" "$DISPATCH_KIT_ROOT" "$lane" "$issue" "$report"
}

# The auditor's delegate_task arguments under T3 Code, as one JSON object, so
# the hub pastes them instead of transcribing. delegate_task has no cwd, so
# the audit task must name the lane worktree by absolute path: the "(your cwd)"
# label after it is rewritten, the path itself stays. Builders and testers
# stay on spawn (they need the cwd).
dispatch_audit_json() { # <audit-task-file> <lane-dir> -> JSON | 2
  local file="${1-}" dir="${2-}" acct lane task
  [ -f "$file" ] || { printf 'dispatch: no audit task file: %s\n' "$file" >&2; return 2; }
  [ -d "$dir" ] || { printf 'dispatch: no lane dir: %s\n' "$dir" >&2; return 2; }
  dir="$(cd "$dir" && pwd -P)"
  . "$DISPATCH_KIT_ROOT/lib/resolve.sh"
  acct="$(lane_pin_parse "$dir/.lane-env")" || { printf 'dispatch: %s/.lane-env has no usable LANE_ACCOUNT (%s)\n' "$dir" "$acct" >&2; return 2; }
  grep -qF "$dir" "$file" || { printf 'dispatch: the audit task never names the lane worktree %s\n' "$dir" >&2; return 2; }
  lane="$(basename "$file" .audit-task.md)"
  task="$(sed "s# (your cwd)# (the lane worktree, by absolute path; your cwd is not it)#" "$file")"
  jq -n --arg task "$task" --arg title "$lane" \
    --arg model "$(dispatch_audit_model | sed "s#^claude-acct/[^/]*/#claude-acct/$acct/#")" '
    {task: $task, title: $title, role: "review", mode: "async", isolation: "shared",
     target: {model: $model, options: {thinking: "high"}}}'
}

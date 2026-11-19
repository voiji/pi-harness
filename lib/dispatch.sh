#!/usr/bin/env bash
# Tier -> model, and the guardrails that are enforced rather than requested.
# Pure: this file never spawns anything. bin/dispatch prints what the hub runs.
DISPATCH_HAIKU='claude-sdk/claude-haiku-5-5'
DISPATCH_SONNET='claude-sdk/claude-sonnet-5-5'

# This kit's own absolute root, resolved from this file rather than from the
# caller's cwd. The task string has to name bin/verdict by absolute path:
# the builder runs with cwd set to the lane worktree, which is a SIBLING of
# the repo and contains no copy of this kit, and `spawn` cannot hand it an
# environment variable.
DISPATCH_KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

dispatch_model_for_tier() { # <tier> -> model | 2
  case "${1-}" in
    mechanical) printf '%s\n' "$DISPATCH_HAIKU" ;;
    feature)    printf '%s\n' "$DISPATCH_SONNET" ;;
    # A tracer lane is ambiguous or cross-cutting: the hub plans it itself
    # rather than handing a cheap model a question it cannot scope.
    tracer)     printf 'dispatch: tier "tracer" is not delegated; the hub plans it\n' >&2; return 2 ;;
    *)          printf 'dispatch: unknown tier %q\n' "${1-}" >&2; return 2 ;;
  esac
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
# from the builder; this function is how the hub additionally picks a
# different MODEL for that auditor. Both halves matter: a different actor
# on the same model is still a model reviewing its own kind of mistake.
dispatch_audit_model() { # <builder-model> -> a different model
  case "${1-}" in
    "$DISPATCH_HAIKU") printf '%s\n' "$DISPATCH_SONNET" ;;
    *)                 printf '%s\n' "$DISPATCH_HAIKU" ;;
  esac
}

dispatch_spawn_args() { # <brief> <lane-dir> <issue> -> name<TAB>model<TAB>cwd<TAB>task | 2
  local brief="${1-}" dir="${2-}" issue="${3-}" tier model lane absbrief report
  brief_validate "$brief" || return 2
  [ -n "$issue" ] || { printf 'dispatch: no issue id given\n' >&2; return 2; }
  tier="$(brief_tier "$brief")" || return 2
  model="$(dispatch_model_for_tier "$tier")" || return 2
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
  # issue is its, how to reach the database (absolute, because the lane
  # worktree holds no copy of this kit), and which actor it is. `spawn` has no
  # `env` argument, so none of these can arrive any other way.
  printf '%s\t%s\t%s\tRead %s and execute it. Your issue is %s. Talk to the tracker only through: BD="bd -C %s --actor %s". When done run: %s/bin/verdict %s %s GREEN "<n> of <m>" %q -- or RED with the same counts form. Counts must carry a denominator. Your answer to me is that one verdict line and nothing else.\n' \
    "$lane" "$model" "$dir" "$absbrief" "$issue" \
    "$DISPATCH_KIT_ROOT" "$lane" "$DISPATCH_KIT_ROOT" "$lane" "$issue" "$report"
}

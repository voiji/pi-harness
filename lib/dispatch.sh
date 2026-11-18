#!/usr/bin/env bash
# Tier -> model, and the guardrails that are enforced rather than requested.
# Pure: this file never spawns anything. bin/dispatch prints what the hub runs.
DISPATCH_HAIKU='claude-sdk/claude-haiku-5-5'
DISPATCH_SONNET='claude-sdk/claude-sonnet-5-5'

# This kit's own absolute root, resolved from this file rather than from the
# caller's cwd. The task string has to name lib/status.sh by absolute path:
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
# NOT YET WIRED. This is the intended auditor-selection primitive for the
# verify+audit gate of spec §4, and it has no production callers: the gate
# itself is not implemented in this kit (see "The verify+audit gate is not
# implemented" in docs/HUB.md). It is kept rather than deleted because it is
# the one piece of that gate whose behaviour is settled and tested -- the
# auditor is always the other tier -- so wiring the gate later does not have
# to re-decide it. Do not read its presence as evidence that an auditor runs.
dispatch_audit_model() { # <builder-model> -> a different model
  case "${1-}" in
    "$DISPATCH_HAIKU") printf '%s\n' "$DISPATCH_SONNET" ;;
    *)                 printf '%s\n' "$DISPATCH_HAIKU" ;;
  esac
}

dispatch_spawn_args() { # <brief> <lane-dir> -> name<TAB>model<TAB>cwd<TAB>task | 2
  local brief="${1-}" dir="${2-}" tier model lane absbrief
  brief_validate "$brief" || return 2
  tier="$(brief_tier "$brief")" || return 2
  model="$(dispatch_model_for_tier "$tier")" || return 2
  lane="$(basename "$brief" .brief.md)"
  # The brief path is made ABSOLUTE here, and this is the whole fix for the
  # measured Critical-1a defect: the task string used to interpolate whatever
  # the hub typed, docs/HUB.md prescribed the relative `lanes/<name>.brief.md`,
  # and the builder's cwd is the sibling lane worktree -- so the builder was
  # told to read a path that does not exist from where it stands. A cheap
  # model told to read a missing file improvises, which is the worst possible
  # outcome for a kit whose entire safety story is "the brief bounds the lane".
  absbrief="$(cd "$(dirname "$brief")" 2>/dev/null && pwd -P)/$(basename "$brief")"
  # The task is a POINTER to the brief, never the brief's text: the hub's own
  # context pays for anything it inlines into a spawn call. It also names
  # lib/status.sh absolutely, because status_write is a shell function and the
  # lane worktree contains no copy of this kit.
  printf '%s\t%s\t%s\tRead %s and execute it. Source %s/lib/status.sh and end by calling status_write with the brief'"'"'s Status: path as its 7th argument. Your answer to me is that one status line and nothing else.\n' \
    "$lane" "$model" "$dir" "$absbrief" "$DISPATCH_KIT_ROOT"
}

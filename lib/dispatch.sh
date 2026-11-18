#!/usr/bin/env bash
# Tier -> model, and the guardrails that are enforced rather than requested.
# Pure: this file never spawns anything. bin/dispatch prints what the hub runs.
DISPATCH_HAIKU='claude-sdk/claude-haiku-5-5'
DISPATCH_SONNET='claude-sdk/claude-sonnet-5-5'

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
dispatch_audit_model() { # <builder-model> -> a different model
  case "${1-}" in
    "$DISPATCH_HAIKU") printf '%s\n' "$DISPATCH_SONNET" ;;
    *)                 printf '%s\n' "$DISPATCH_HAIKU" ;;
  esac
}

dispatch_spawn_args() { # <brief> <lane-dir> -> name<TAB>model<TAB>cwd<TAB>task | 2
  local brief="${1-}" dir="${2-}" tier model lane
  brief_validate "$brief" || return 2
  tier="$(brief_tier "$brief")" || return 2
  model="$(dispatch_model_for_tier "$tier")" || return 2
  lane="$(basename "$brief" .brief.md)"
  # The task is a POINTER to the brief, never the brief's text: the hub's own
  # context pays for anything it inlines into a spawn call.
  printf '%s\t%s\t%s\tRead %s and execute it. Your answer to me is your status line and nothing else.\n' \
    "$lane" "$model" "$dir" "$brief"
}

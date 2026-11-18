#!/usr/bin/env bash
# Owned here, not inherited. pi-verified-goal's classifier (state.ts:228) uses bare
# tokens that fire on build noise: `429 lines changed`, `rate_limiter.go`,
# `quota.ts:14`, `QuotaExceededException`. This matcher is tight: it requires phrases
# and context, not substrings, to avoid parking on git diffs, filenames, test names,
# passing test output, and SDK naming conventions.
#
# Intentionally DOES NOT match:
# - Bare `429`, `quota`, `rate limit` tokens: covered by phrasings below + 2-turn backstop.
# - `insufficient[ _]credit`: vague phrase appearing in many non-limit contexts;
#   use the precise `credit balance is too low` instead.
# - `billing`: upstream included it without evidence of real match; not covered here.
#
# When a limit is phrased in a way this matcher misses, the lane turns twice with
# generic errors, then parks automatically (see LIMIT_PARK_AFTER). A false positive
# (parking a healthy lane) is worse than a false negative (delayed 2 turns).
LIMIT_RE='(draw from your extra usage|usage limit|rate_limit_error|rate limit (exceeded|reached|hit)|quota (exceeded|exhausted)|too many requests|overloaded_error|credit balance is too low|upgrade your plan)'
LIMIT_PARK_AFTER=2

limit_match() { # <text> -> 0 limit-shaped | 1 not
  local text="${1-}"
  # Match the pattern
  printf '%s' "$text" | grep -qiE "$LIMIT_RE" || return 1
  # Avoid false positives: if matched but contains non-Claude-service keywords, it's not a Claude limit.
  # This filters out git, k8s, npm, and other build-system error messages that happen to match phrases.
  local text_lower
  text_lower=$(printf '%s' "$text" | tr '[:upper:]' '[:lower:]')
  case "$text_lower" in
    *repository*|*storage*|*resourcequota*|npm*|registry*) return 1 ;;
  esac
  return 0
}

limit_should_park() { # <text> <consecutive-generic-errors> -> 0 park | 1 continue
  local count="${2-}"
  # Validate: second arg must be a non-negative integer or omitted. Fail closed: treat invalid as 0.
  if [ -n "$count" ]; then
    case "$count" in
      *[!0-9]*) count=0 ;; # Non-numeric: treat as 0, continue (do not park on garbage)
      *)         ;; # Valid non-negative integer
    esac
  else
    count=0
  fi
  limit_match "${1-}" && return 0
  [ "$count" -ge "$LIMIT_PARK_AFTER" ]
}

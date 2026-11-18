#!/usr/bin/env bash
# Owned here, not inherited. pi-verified-goal's classifier (state.ts:228) uses bare
# tokens that fire on build noise: `429 lines changed`, `rate_limiter.go`,
# `quota.ts:14`, `QuotaExceededException`. This matcher is tight: it requires precise
# phrases specific to Claude API limits, not substrings or bare tokens.
#
# INPUT CONTRACT: the Anthropic API's own error object only -- never the
# assistant's generated text, and never text relayed from tool results,
# sub-processes, or other services, even when quoted inside the model's turn.
# The matcher is phrase-based with no provider scoping, so this contract is
# the only guard -- a reviewer found it hits 9 of 10 other providers' genuine
# rate-limit wording. Full statement and why: docs/HUB.md, "lib/limits.sh's
# input contract".
#
# Intentionally DOES NOT match:
# - Bare `429`, `quota`, `rate limit` tokens: covered by specific phrasings below + 2-turn backstop.
# - `too many requests`: a generic HTTP phrase emitted by any service; a genuine Anthropic
#   429 also carries `rate_limit_error`, which is specific enough.
# - `insufficient[ _]credit`: vague phrase appearing in many non-limit contexts;
#   use the precise `credit balance is too low` instead.
# - `billing`: upstream included it without evidence of real match; not covered here.
#
# When a limit is phrased in a way this matcher misses, the lane turns twice with
# generic errors, then parks automatically (see LIMIT_PARK_AFTER). A false positive
# (parking a healthy lane) is worse than a false negative (delayed 2 turns).
LIMIT_RE='(draw from your extra usage|usage limit|rate_limit_error|rate limit (exceeded|reached|hit)|quota (exceeded|exhausted)|overloaded_error|credit balance is too low|upgrade your plan)'
LIMIT_PARK_AFTER=2

limit_match() { # <text> -> 0 limit-shaped | 1 not
  printf '%s' "${1-}" | grep -qiE "$LIMIT_RE"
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

#!/usr/bin/env bash
# Owned here, not inherited. pi-verified-goal's classifier (state.ts:228) uses
#   /usage limit|quota|rate limit|insufficient[_ ]credit|billing|429/i
# which does NOT match '400 Third-party apps now draw from your extra usage' --
# the one subscription-limit error the extension documents by name. "extra
# usage" is not "usage limit", and there is no 429 or quota in it.
#
# 'draw from your extra usage' is listed explicitly rather than loosening the
# pattern to bare 'usage': prose about a function's usage must not park a lane.
LIMIT_RE='(429|too many requests|quota|rate[ _-]?limit|usage limit|insufficient[ _]credit|draw from your extra usage)'
LIMIT_PARK_AFTER=2

limit_match() { # <text> -> 0 limit-shaped | 1 not
  printf '%s' "${1-}" | grep -qiE "$LIMIT_RE"
}

limit_should_park() { # <text> <consecutive-generic-errors> -> 0 park | 1 continue
  limit_match "${1-}" && return 0
  [ "${2:-0}" -ge "$LIMIT_PARK_AFTER" ]
}

#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/lib/limits.sh"

# === One assertion per LIMIT_RE alternative ===
# Each string matches ONLY that alternative in the pattern.

# 1. draw from your extra usage - THE documented subscription-limit error upstream misses
limit_match '400 Third-party apps now draw from your extra usage'
assert_status 0 $? "draw from your extra usage"

# 2. usage limit - generic usage limit phrase
limit_match 'You have exceeded your usage limit for this period'
assert_status 0 $? "usage limit"

# 3. rate_limit_error - Anthropic literal error code (underscores required)
limit_match 'rate_limit_error: Max tokens per minute exceeded'
assert_status 0 $? "rate_limit_error"

# 4. rate limit (exceeded|reached|hit) - verb required to avoid "rate_limiter.go"
limit_match 'rate limit exceeded for this model'
assert_status 0 $? "rate limit exceeded"
limit_match 'rate limit reached'
assert_status 0 $? "rate limit reached"
limit_match 'rate limit hit, retry after 60s'
assert_status 0 $? "rate limit hit"

# 5. quota (exceeded|exhausted) - verb required to avoid "quota.ts", "resourcequota"
limit_match 'quota exceeded for account'
assert_status 0 $? "quota exceeded"
limit_match 'quota exhausted'
assert_status 0 $? "quota exhausted"

# 6. too many requests - standard HTTP 429 phrase
limit_match '429 Too Many Requests'
assert_status 0 $? "too many requests"

# 7. overloaded_error - Anthropic error code
limit_match 'overloaded_error: server is currently overloaded'
assert_status 0 $? "overloaded_error"

# 8. credit balance is too low - Anthropic precise wording
limit_match 'Your credit balance is too low to continue. Please upgrade your account.'
assert_status 0 $? "credit balance is too low"

# 9. upgrade your plan - plan upgrade required
limit_match 'upgrade your plan to continue using this model'
assert_status 0 $? "upgrade your plan"

# === False positives that MUST NOT match ===
# Bare tokens and contexts that caused false positives in upstream's pattern.

limit_match '429 lines changed, 12 insertions(+)'
assert_status 1 $? "rejects: git diff stat"

limit_match 'rate_limiter.go'
assert_status 1 $? "rejects: filename with rate_limit"

limit_match 'quota.ts:14: TypeError: Cannot read property'
assert_status 1 $? "rejects: compiler error with quota"

limit_match 'QuotaExceededException'
assert_status 1 $? "rejects: SDK exception class name"

limit_match 'Rate-limiting middleware test suite: 40/40 passed'
assert_status 1 $? "rejects: passing test with rate limit"

limit_match 'npm ERR! code E429'
assert_status 1 $? "rejects: npm 429 error (not Claude)"

limit_match 'git push: (quota exceeded for repository storage)'
assert_status 1 $? "rejects: git quota message"

limit_match 'Your quota balance is healthy'
assert_status 1 $? "rejects: healthy quota state"

limit_match 'Convergence rate limit: achieved tolerance'
assert_status 1 $? "rejects: convergence test with rate"

limit_match 'resourcequota: Insufficient resources'
assert_status 1 $? "rejects: k8s resourcequota"

limit_match '429'
assert_status 1 $? "rejects: bare 429"

limit_match 'quota'
assert_status 1 $? "rejects: bare quota"

limit_match 'rate limit'
assert_status 1 $? "rejects: bare rate limit without verb"

limit_match 'the user asked about usage of this function'
assert_status 1 $? "rejects: prose about function usage"

limit_match 'ENOENT: no such file or directory'
assert_status 1 $? "rejects: POSIX error"

limit_match 'connection reset by peer'
assert_status 1 $? "rejects: network error"

# === Backstop: two consecutive generic errors park even without match ===

limit_should_park 'connection reset by peer' 0
assert_status 1 $? "one generic error (0 prior) does not park"

limit_should_park 'connection reset by peer' 1
assert_status 1 $? "one generic error (1 prior) does not park"

limit_should_park 'connection reset by peer' 2
assert_status 0 $? "two generic errors (2 prior) park the lane"

# === Matched limit parks immediately regardless of error count ===

limit_should_park 'rate_limit_error: exceeded' 0
assert_status 0 $? "matched limit parks with 0 prior errors"

limit_should_park 'quota exhausted' 1
assert_status 0 $? "matched limit parks with 1 prior error"

# === Input validation: non-numeric and negative values ===

limit_should_park 'connection reset by peer' 'not_a_number'
assert_status 1 $? "non-numeric error count treated as 0, does not park"

limit_should_park 'connection reset by peer' '-1'
assert_status 1 $? "negative error count treated as 0, does not park"

limit_should_park 'connection reset by peer' ''
assert_status 1 $? "empty error count treated as 0, does not park"

assert_summary

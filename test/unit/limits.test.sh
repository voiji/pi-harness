#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/lib/limits.sh"

# THE case upstream misses. If only one assertion in this file survives, this one.
limit_match '400 Third-party apps now draw from your extra usage'
assert_status 0 $? "matches the documented subscription-limit error"

for t in '429 Too Many Requests' \
         'rate limit exceeded, retry after 60s' \
         'You have exceeded your usage limit for this period' \
         'quota exhausted'; do
  limit_match "$t"; assert_status 0 $? "matches: ${t:0:40}"
done

# must NOT match -- a matcher that fires on everything parks every lane
for t in 'ENOENT: no such file or directory' \
         'TypeError: cannot read property of undefined' \
         'the user asked about usage of this function' \
         'connection reset by peer'; do
  limit_match "$t"; assert_status 1 $? "does not match: ${t:0:40}"
done

# the backstop: two consecutive generic errors park a lane even unmatched
limit_should_park 'connection reset by peer' 0; assert_status 1 $? "one generic error does not park"
limit_should_park 'connection reset by peer' 1; assert_status 1 $? "a second is the 2nd -- still 1 prior"
limit_should_park 'connection reset by peer' 2; assert_status 0 $? "two prior generic errors park the lane"
limit_should_park '429 Too Many Requests' 0;    assert_status 0 $? "a matched limit parks immediately"

assert_summary

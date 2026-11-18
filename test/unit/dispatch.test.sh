#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(mktemp -d)"; trap 'rm -rf "$FIX"' EXIT
. "$ROOT/lib/brief.sh"; . "$ROOT/lib/dispatch.sh"

assert_eq "$(dispatch_model_for_tier mechanical)" "claude-sdk/claude-haiku-5-5" "mechanical -> haiku"
assert_eq "$(dispatch_model_for_tier feature)"    "claude-sdk/claude-sonnet-5-5" "feature -> sonnet"
dispatch_model_for_tier tracer >/dev/null 2>&1
assert_status 2 $? "tracer does not get a builder -- the hub plans it itself"
dispatch_model_for_tier medium >/dev/null 2>&1
assert_status 2 $? "an unknown tier is refused, not defaulted"

# no tier may ever route a builder to the expensive models.
# Non-empty is asserted FIRST: grep -c over nothing yields 0, which is the
# same "0" the passing case prints -- so an empty/failed model would
# otherwise satisfy this check for free.
for t in mechanical feature; do
  model="$(dispatch_model_for_tier "$t")"
  assert_eq "$([ -n "$model" ] && echo yes || echo no)" "yes" \
    "tier $t returns a non-empty model"
  assert_eq "$(printf '%s' "$model" | grep -cE 'fable|opus')" "0" \
    "tier $t never routes a builder to fable/opus"
done

# the auditor is never the builder's own model. Each property is asserted
# separately and all require non-emptiness: a function returning '' would
# otherwise make "differs" pass trivially (empty differs from everything)
# and "deterministic" pass trivially (empty equals empty).
dispatch_test_is_known_model() { # <value> -> 0 if one of the two known models
  local v="${1-}" k
  for k in claude-sdk/claude-haiku-5-5 claude-sdk/claude-sonnet-5-5; do
    [ "$v" = "$k" ] && return 0
  done
  return 1
}
for m in claude-sdk/claude-haiku-5-5 claude-sdk/claude-sonnet-5-5; do
  first="$(dispatch_audit_model "$m")"
  second="$(dispatch_audit_model "$m")"

  assert_eq "$([ -n "$first" ] && echo yes || echo no)" "yes" \
    "the auditor's model for $m is non-empty"

  [ -n "$first" ] && [ "$first" = "$second" ]
  assert_status 0 $? "audit model is deterministic for $m"

  [ -n "$first" ] && [ "$first" != "$m" ]
  assert_status 0 $? "the auditor's model differs from the builder's ($m)"

  dispatch_test_is_known_model "$first"
  assert_status 0 $? "the auditor's model is one of the two known models ($m)"
done

brief="$FIX/auth.brief.md"
cat > "$brief" <<'EOF'
# Lane: auth
- Objective: Replace the cookie parser.
- Tier: feature
- Files in scope: src/auth/cookie.ts
- Verify: bun lint:types
- Report: docs/lanes/2026-11-18-auth-report.md
- Account: work
- Done means: counts with denominators, plus auditor approval.
- Do not run: the global gate
EOF
ARGS="$(dispatch_spawn_args "$brief" "$FIX/proj-auth")"
# Shape of the line is asserted BEFORE any individual field: cut on an
# empty or multi-line string yields empty/garbage for every -f, so any
# per-field comparison against empty would otherwise pass by accident.
assert_eq "$([ -n "$ARGS" ] && echo yes || echo no)" "yes" \
  "spawn args line is non-empty"
assert_eq "$(awk 'END{print NR}' <<<"$ARGS")" "1" \
  "spawn args is exactly one line"
assert_eq "$(awk -F'\t' 'NR==1{print NF}' <<<"$ARGS")" "4" \
  "spawn args line has exactly four tab-separated fields"
assert_eq "$(cut -f1 <<<"$ARGS")" "auth" "spawn args carry the lane name"
assert_eq "$(cut -f2 <<<"$ARGS")" "claude-sdk/claude-sonnet-5-5" "spawn args carry the tiered model"
assert_eq "$(cut -f3 <<<"$ARGS")" "$FIX/proj-auth" "spawn args carry the lane cwd"
assert_eq "$(cut -f4 <<<"$ARGS" | grep -c 'auth.brief.md')" "1" \
  "the task points the builder at its brief rather than inlining it"

# an invalid brief never produces spawn args
sed '/^- Verify:/d' "$brief" > "$FIX/bad.brief.md"
dispatch_spawn_args "$FIX/bad.brief.md" "$FIX/proj-auth" >/dev/null 2>&1
assert_status 2 $? "an incomplete brief produces no spawn args"

assert_summary

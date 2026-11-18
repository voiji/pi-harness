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

# no tier may ever route a builder to the expensive models
for t in mechanical feature; do
  assert_eq "$(dispatch_model_for_tier $t | grep -cE 'fable|opus')" "0" \
    "tier $t never routes a builder to fable/opus"
done

# the auditor is never the builder's own model
for m in claude-sdk/claude-haiku-5-5 claude-sdk/claude-sonnet-5-5; do
  assert_eq "$(dispatch_audit_model "$m")" "$(dispatch_audit_model "$m")" "audit model is deterministic for $m"
  [ "$(dispatch_audit_model "$m")" != "$m" ]
  assert_status 0 $? "the auditor's model differs from the builder's ($m)"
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

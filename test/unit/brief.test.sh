#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(mktemp -d)"; trap 'rm -rf "$FIX"' EXIT
. "$ROOT/lib/brief.sh"

good="$FIX/auth.brief.md"
cat > "$good" <<'EOF'
# Lane: auth

- Objective: Replace the session cookie parser with the typed reader.
- Tier: feature
- Files in scope: src/auth/cookie.ts, src/auth/session.ts
- Verify: bun lint:types && bunx vitest run tests/auth/cookie.test.ts
- Report: docs/lanes/2026-11-18-auth-report.md
- Account: work
- Done means: the Verify command's counts with denominators, plus auditor approval.
- Do not run: bun run gates (the hub runs it)
EOF

assert_eq "$(brief_field "$good" Tier)" "feature" "reads a field by name"
assert_eq "$(brief_field "$good" 'Files in scope')" \
  "src/auth/cookie.ts, src/auth/session.ts" "reads a multi-word field name"
brief_field "$good" Nonesuch >/dev/null 2>&1
assert_status 1 $? "an absent field returns 1"
brief_validate "$good"; assert_status 0 $? "a complete brief validates"
assert_eq "$(brief_tier "$good")" "feature" "brief_tier reads the tier"

# every required field is actually required -- drop each in turn
for f in Objective Tier 'Files in scope' Verify Report Account 'Done means' 'Do not run'; do
  grep -v "^- $f:" "$good" > "$FIX/missing.md"
  brief_validate "$FIX/missing.md" >/dev/null 2>&1
  assert_status 2 $? "validate refuses a brief missing: $f"
done

# a present-but-empty field is as bad as an absent one
sed 's|^- Verify:.*|- Verify:|' "$good" > "$FIX/empty.md"
brief_validate "$FIX/empty.md" >/dev/null 2>&1
assert_status 2 $? "validate refuses an empty required field"

# the tier vocabulary is closed -- a typo must not silently pick a model later
sed 's|^- Tier: feature|- Tier: medium|' "$good" > "$FIX/badtier.md"
brief_tier "$FIX/badtier.md" >/dev/null 2>&1
assert_status 2 $? "an unknown tier is refused, not defaulted"

# the shipped template must itself satisfy the validator
brief_validate "$ROOT/policy/BRIEF-TEMPLATE.md" >/dev/null 2>&1
assert_status 0 $? "the shipped BRIEF-TEMPLATE.md validates against its own rules"

assert_summary

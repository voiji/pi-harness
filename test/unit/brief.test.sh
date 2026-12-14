#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
. "$ROOT/lib/brief.sh"

good="$FIX/auth.brief.md"
cat > "$good" <<EOF
# Lane: auth

- Objective: Replace the session cookie parser with the typed reader.
- Tier: feature
- Files in scope: src/auth/cookie.ts, src/auth/session.ts
- Verify: bun lint:types && bunx vitest run tests/auth/cookie.test.ts
- Report: $FIX/docs/lanes/2026-11-18-auth-report.md
- Issue: drig-42
- Account: work
- Authorized: none
- Done means: the Verify command's counts with denominators.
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
for f in Objective Tier 'Files in scope' Verify Report Issue Account Authorized 'Done means' 'Do not run'; do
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

# --- the Issue field carries the beads issue id for this lane's step ---
assert_eq "$(brief_field "$good" Issue)" "drig-42" \
  "brief_field reads the Issue id the builder's step is claimed under"

# --- a field still holding an angle-bracket placeholder is NOT filled in ---
# INVERTED from "the shipped BRIEF-TEMPLATE.md validates against its own
# rules", which was true and was the defect: placeholders are non-empty, so
# the UNEDITED template validated clean (rc=0) and dispatched, and a hub that
# forgot to fill Verify sent a builder whose verify command was angle-bracket
# prose. A template that validates is a template that can be dispatched
# unedited, so the correct expectation is that it does NOT validate.
brief_validate "$ROOT/policy/BRIEF-TEMPLATE.md" >/dev/null 2>&1
assert_status 2 $? "the shipped BRIEF-TEMPLATE.md is REFUSED while its placeholders stand"
TPL_ERR="$(brief_validate "$ROOT/policy/BRIEF-TEMPLATE.md" 2>&1 >/dev/null)"
assert_eq "$(printf '%s\n' "$TPL_ERR" | grep -c 'placeholder')" "1" \
  "the refusal says it is a placeholder, not that the field is missing"

# ...and a filled-in brief still passes, so the rule rejects placeholders
# rather than rejecting briefs in general (that would make the assertion
# above satisfiable by a validator that refuses everything).
brief_validate "$good"; assert_status 0 $? "a filled-in brief still validates"

# each required field, individually, is refused while it holds a placeholder
for f in Objective Verify Report Issue Authorized; do
  sed -E "s|^- $f:.*|- $f: <still a placeholder>|" "$good" > "$FIX/ph.md"
  brief_validate "$FIX/ph.md" >/dev/null 2>&1
  assert_status 2 $? "validate refuses a placeholder in: $f"
done

# --- Report must be ABSOLUTE, enforced not merely documented ---
# A relative one is the measured Critical-1b/1c defect: the builder resolves
# it against the lane worktree while the board resolves it against the repo
# root, so a healthy lane would report MISMATCH. `docs/lanes/<date>-<lane>-
# report.md` is the exact shape the template used to prescribe, so it is the
# value tested here. Status is gone (a lane's state lives in the database
# now), so Report is the only field this rule applies to.
for f in Report; do
  sed -E "s|^- $f:.*|- $f: docs/lanes/2026-11-18-auth-report.md|" "$good" > "$FIX/rel.md"
  brief_validate "$FIX/rel.md" >/dev/null 2>&1
  assert_status 2 $? "validate refuses a RELATIVE $f path"
  REL_ERR="$(brief_validate "$FIX/rel.md" 2>&1 >/dev/null)"
  assert_eq "$(printf '%s\n' "$REL_ERR" | grep -c 'must be an absolute path')" "1" \
    "the refusal for $f says the path must be absolute"
done
# a field that is NOT a path is unaffected by the rule
sed -E 's|^- Objective:.*|- Objective: relative to nothing in particular|' "$good" > "$FIX/obj.md"
brief_validate "$FIX/obj.md" >/dev/null 2>&1
assert_status 0 $? "the absolute-path rule applies only to Report, not every field"

# Issue is no longer a path field: a plain beads issue id (never absolute,
# never relative -- just an id the tracker handed back) must validate fine.
sed -E 's|^- Issue:.*|- Issue: drig-99|' "$good" > "$FIX/issue-id.md"
brief_validate "$FIX/issue-id.md" >/dev/null 2>&1
assert_status 0 $? "a plain beads issue id in Issue validates (Issue is not a path field)"

# a value that merely contains a '<' (a shell redirect in a Verify command)
# is not a placeholder -- only a matched <...> pair is
sed -E 's|^- Verify:.*|- Verify: bun test < fixtures/in.txt|' "$good" > "$FIX/redir.md"
brief_validate "$FIX/redir.md" >/dev/null 2>&1
assert_status 0 $? "a bare '<' redirect in Verify is not treated as a placeholder"

# --- generics and process substitution are ordinary field content, not
# placeholders -- brief_is_placeholder is anchored to the WHOLE value
# (^<.*>$) rather than to a <...> pair occurring anywhere in it. The repo
# this kit orchestrates has 1,164 TypeScript files, so a generic in an
# Objective or Done means is ordinary vocabulary (Item 1) ---
sed -E 's|^- Objective:.*|- Objective: Make Parser<T> accept a Reader<T> instead of a raw string.|' "$good" > "$FIX/generic-objective.md"
brief_validate "$FIX/generic-objective.md" >/dev/null 2>&1
assert_status 0 $? "an Objective containing Parser<T> validates"

sed -E 's|^- Verify:.*|- Verify: diff <(a) <(b) > /dev/null|' "$good" > "$FIX/procsub-verify.md"
brief_validate "$FIX/procsub-verify.md" >/dev/null 2>&1
assert_status 0 $? "a Verify using process substitution (diff <(a) <(b)) validates"

sed -E 's|^- Done means:.*|- Done means: bun test passes and Map<string, Foo> is gone.|' "$good" > "$FIX/generic-donemeans.md"
brief_validate "$FIX/generic-donemeans.md" >/dev/null 2>&1
assert_status 0 $? "a Done means containing Map<string, Foo> validates"

# --- Authorized: none, or a comma list from a closed set ---
# Goes red when: the value is not checked, the set is not closed, or the
# refusal does not name the token.
assert_eq "$(brief_field "$good" Authorized)" "none" "the fixture brief says Authorized: none"
sed -E 's|^- Authorized:.*|- Authorized: push, network|' "$good" > "$FIX/auth-list.md"
brief_validate "$FIX/auth-list.md"; assert_status 0 $? "a known list (push, network) validates"
sed -E 's|^- Authorized:.*|- Authorized: push,network,install,service,outside-scope|' "$good" > "$FIX/auth-all.md"
brief_validate "$FIX/auth-all.md"; assert_status 0 $? "every member of the set, with no spaces, validates"
sed -E 's|^- Authorized:.*|- Authorized: push, deploy|' "$good" > "$FIX/auth-bad.md"
brief_validate "$FIX/auth-bad.md" >/dev/null 2>&1
assert_status 2 $? "a token outside the set is refused"
AUTH_ERR="$(brief_validate "$FIX/auth-bad.md" 2>&1 >/dev/null)"
assert_eq "$(printf '%s\n' "$AUTH_ERR" | grep -c 'names deploy,')" "1" \
  "the refusal names the unknown token"
sed -E 's|^- Authorized:.*|- Authorized: push,|' "$good" > "$FIX/auth-trail.md"
brief_validate "$FIX/auth-trail.md" >/dev/null 2>&1
assert_status 2 $? "an empty token (a trailing comma) is refused"
sed -E 's|^- Authorized:.*|- Authorized: none, push|' "$good" > "$FIX/auth-none-push.md"
brief_validate "$FIX/auth-none-push.md" >/dev/null 2>&1
assert_status 2 $? "none mixed with a permission is refused"

assert_summary

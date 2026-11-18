#!/usr/bin/env bash
# The brief is the hub's instruction to one builder. Fields are ported from
# the owner's docs/lanes/2026-10-10-lane-rules.md, which already encodes the
# expensive lessons -- notably "Files in scope" (bounds the lane, makes its
# diff reviewable) and "Do not run" (lanes never run the global gate).
BRIEF_TIERS='mechanical feature tracer'

brief_required_fields() {
  printf '%s\n' Objective Tier 'Files in scope' Verify Report Account 'Done means' 'Do not run'
}

brief_field() { # <file> <name> -> value | 1 absent-or-empty
  local f="${1-}" name="${2-}" v
  [ -f "$f" ] || return 1
  v="$(sed -nE "s/^- ${name}:[[:space:]]*(.*)$/\1/p" "$f" | head -1)"
  [ -n "$v" ] || return 1
  printf '%s\n' "$v"
}

brief_validate() { # <file> -> 0 | 2, naming the first missing field on stderr
  local f="${1-}" name
  [ -f "$f" ] || { printf 'brief_validate: no such file: %s\n' "$f" >&2; return 2; }
  while IFS= read -r name; do
    brief_field "$f" "$name" >/dev/null || {
      printf 'brief_validate: missing or empty field: %s\n' "$name" >&2; return 2; }
  done < <(brief_required_fields)
  return 0
}

brief_tier() { # <file> -> tier | 2
  local t w; t="$(brief_field "${1-}" Tier)" || return 2
  for w in $BRIEF_TIERS; do [ "$t" = "$w" ] && { printf '%s\n' "$t"; return 0; }; done
  printf 'brief_tier: unknown tier %q (expected one of: %s)\n' "$t" "$BRIEF_TIERS" >&2
  return 2
}

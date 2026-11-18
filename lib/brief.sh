#!/usr/bin/env bash
# The brief is the hub's instruction to one builder. Fields are ported from
# the owner's docs/lanes/2026-10-10-lane-rules.md, which already encodes the
# expensive lessons -- notably "Files in scope" (bounds the lane, makes its
# diff reviewable) and "Do not run" (lanes never run the global gate).
BRIEF_TIERS='mechanical feature tracer'

# `Status` holds the ABSOLUTE path of the status file the builder must write.
# It is required because it is the only way a builder learns it: pi-actors'
# `spawn` has no `env` argument (measured), so no path can be handed to a
# builder as an environment variable -- every path crossing the hub<->builder
# boundary has to arrive as text the hub computed.
brief_required_fields() {
  printf '%s\n' Objective Tier 'Files in scope' Verify Report Status Account 'Done means' 'Do not run'
}

# The two fields that cross the hub<->builder boundary as PATHS. Both must be
# absolute, and that is enforced here rather than merely documented, because a
# relative one is the measured Critical-1b/1c defect in both directions: the
# builder resolves it against the lane worktree and writes its status where
# the board never looks, while the board resolves it against the repo root and
# reports every healthy lane as MISMATCH. Refusing it at validate time means
# dispatch cannot emit spawn args for such a brief at all.
BRIEF_ABSOLUTE_FIELDS='Report Status'

# A field whose value is still an angle-bracket placeholder is NOT a filled-in
# field. Before this check the UNEDITED template validated clean (rc=0) and
# dispatched, because `<one sentence. What this lane must make true.>` is
# non-empty -- so a hub that forgot to fill `Verify` sent a builder whose
# verify command was angle-bracket prose.
brief_is_placeholder() { # <value> -> 0 if it still looks like a placeholder
  # Anchored to the template's actual shape: a placeholder is the WHOLE
  # value wrapped in angle brackets (e.g. `<one sentence. ...>`), not merely
  # a value that contains a `<...>` pair somewhere. The repo this kit
  # orchestrates is TypeScript-heavy, so `Parser<T>`, `Map<string, Foo>` and
  # a shell redirect/process-substitution in Verify (`diff <(a) <(b)`) are
  # ordinary field content, not unfilled templates -- none of them span the
  # entire value the way a real placeholder does.
  case "${1-}" in
    '<'*'>') return 0 ;;
    *) return 1 ;;
  esac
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
  local v
  while IFS= read -r name; do
    v="$(brief_field "$f" "$name")" || {
      printf 'brief_validate: missing or empty field: %s\n' "$name" >&2; return 2; }
    brief_is_placeholder "$v" && {
      printf 'brief_validate: field %s still holds a placeholder: %s\n' "$name" "$v" >&2
      return 2; }
    local w
    for w in $BRIEF_ABSOLUTE_FIELDS; do
      [ "$name" = "$w" ] || continue
      case "$v" in
        /*) ;;
        *) printf 'brief_validate: field %s must be an absolute path, got: %s\n' "$name" "$v" >&2
           return 2 ;;
      esac
    done
  done < <(brief_required_fields)
  return 0
}

brief_tier() { # <file> -> tier | 2
  local t w; t="$(brief_field "${1-}" Tier)" || return 2
  for w in $BRIEF_TIERS; do [ "$t" = "$w" ] && { printf '%s\n' "$t"; return 0; }; done
  printf 'brief_tier: unknown tier %q (expected one of: %s)\n' "$t" "$BRIEF_TIERS" >&2
  return 2
}

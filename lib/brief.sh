#!/usr/bin/env bash
# The brief is the hub's instruction to one builder. Fields are ported from
# the owner's docs/lanes/2026-10-10-lane-rules.md, which already encodes the
# expensive lessons -- notably "Files in scope" (bounds the lane, makes its
# diff reviewable) and "Do not run" (lanes never run the global gate).
BRIEF_TIERS='mechanical feature deep tracer'

# `Issue` holds the beads issue id for this lane's step (the hub reads it
# from `bd mol pour --json`'s id_mapping). It is required because it is the
# only way a builder learns which step is its: pi-actors' `spawn` has no
# `env` argument (measured), so no id can be handed to a builder as an
# environment variable -- everything crossing the hub<->builder boundary has
# to arrive as text the hub computed.
brief_required_fields() {
  printf '%s\n' Objective Tier 'Files in scope' Verify Report Issue Account Authorized 'Done means' 'Do not run'
}

# `Authorized` states what the builder may do beyond editing the files in
# scope: `none`, or a comma list from this closed set. What it does not list
# is not allowed. A permission counts only when the owner decided it, and the
# hub records that decision here. Committing on the lane's own branch is not
# in the set: every lane does it (seam-scan of lanes/*.brief.md, 2026-12-14).
#   push           push or open a pull request
#   network        reach a host other than the model provider (fetch, curl)
#   install        add or upgrade a dependency, or install a tool
#   service        start a long-running process (a dev server, a database)
#   outside-scope  edit a file that "Files in scope" does not list
# Workflow control for a cooperating builder, not a security boundary: the
# kit checks the words, never what the builder then does.
BRIEF_AUTHORIZED='push network install service outside-scope'

brief_check_authorized() { # <value> -> 0 | 2, naming the first unknown token
  local v="${1-}" tok w ok
  [ "$v" = none ] && return 0
  # Word splitting drops the empty field after a trailing comma, so the loop
  # below would never see it.
  case "${v%"${v##*[![:space:]]}"}" in *,)
    printf 'brief_validate: field Authorized ends in an empty token: %s\n' "$v" >&2
    return 2 ;; esac
  local IFS=','
  for tok in $v; do
    tok="${tok#"${tok%%[![:space:]]*}"}"; tok="${tok%"${tok##*[![:space:]]}"}"
    ok=0
    IFS=' '
    for w in $BRIEF_AUTHORIZED; do [ "$tok" = "$w" ] && ok=1; done
    IFS=','
    [ "$ok" = 1 ] || {
      printf 'brief_validate: field Authorized names %q, which is not one of: none, %s\n' \
        "$tok" "$BRIEF_AUTHORIZED" >&2
      return 2; }
  done
  return 0
}

# `Report` is the only remaining path field. `Status` is gone: a lane's state
# lives in the database now, so there is no status file whose path could be
# resolved against the wrong end of the hub<->builder boundary. `Report`
# alone must still be absolute, and that is enforced here rather than merely
# documented, because a relative one is the measured Critical-1b/1c defect:
# the builder resolves it against the lane worktree while the board resolves
# it against the repo root, so a healthy lane would report MISMATCH. Refusing
# it at validate time means dispatch cannot emit spawn args for such a brief
# at all.
BRIEF_ABSOLUTE_FIELDS='Report'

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
    [ "$name" = Authorized ] && { brief_check_authorized "$v" || return 2; }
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

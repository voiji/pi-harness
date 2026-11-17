#!/usr/bin/env bash
# Resolution is two tiers, both read from disk. PI_ACCOUNT was removed by
# review: an env var does not reach pi-actors' tmux-pane children, which is
# the exact silent environment-dependence this design exists to remove.
PIN_RE='^[[:space:]]*(export[[:space:]]+)?LANE_ACCOUNT=["'"'"']?([A-Za-z0-9][A-Za-z0-9_-]*)["'"'"']?[[:space:]]*$'
PIN_ANY='^[[:space:]]*(export[[:space:]]+)?LANE_ACCOUNT='

lane_pin_parse() { # <file> -> name | 1 absent | 2 malformed/duplicate
  local f="${1-}" n matches
  [ -f "$f" ] || return 1
  matches="$(grep -cE "$PIN_ANY" "$f" 2>/dev/null || true)"
  [ "${matches:-0}" -eq 0 ] && return 1
  [ "$matches" -gt 1 ] && return 2          # ambiguity is an error
  n="$(sed -nE "s/$PIN_RE/\2/p" "$f")"
  [ -n "$n" ] || return 2                   # present but malformed, e.g. ../../etc
  printf '%s\n' "$n"
}

lane_pin_find() { # <startdir> -> path of nearest .lane-env declaring a pin; rc: 0 found, 1 absent, 2 ambiguous/malformed
  # pwd -P: cc-sessions.ts resolves with realpathSync, so a symlinked lane
  # would otherwise be two different cwds to the two components.
  local d; d="$(cd "${1-$PWD}" 2>/dev/null && pwd -P)" || return 1
  # An empty/unset HOME must not become "wherever we happen to be standing":
  # cd "" is a no-op, so cd-ing an unset HOME would silently make the walk
  # bound equal cwd, stopping the walk dead right where it started. Leave
  # the bound empty instead -- a physical path is never "", so the loop's
  # own "!= /" term is what terminates it.
  local home=''
  if [ -n "${HOME-}" ]; then home="$(cd "${HOME-}" 2>/dev/null && pwd -P)" || home="${HOME-}"; fi
  local rc
  while [ -n "$d" ] && [ "$d" != "/" ] && [ "$d" != "$home" ]; do
    lane_pin_parse "$d/.lane-env" >/dev/null 2>&1
    rc=$?
    if [ "$rc" -eq 0 ]; then
      printf '%s\n' "$d/.lane-env"; return 0
    elif [ "$rc" -eq 2 ]; then
      # Ambiguity/malformation is an error, not "absent" -- it must STOP
      # the walk here and propagate, never be swallowed into "keep
      # climbing" (rc=1's behaviour). Falling through to a parent's pin
      # (or to tier 2) would silently resolve a DIFFERENT lane's account
      # through a file that named no account unambiguously. Critical 1.
      return 2
    fi
    d="$(dirname "$d")"
  done
  return 1
}

resolve_account() { # <startdir> -> name<TAB>tier<TAB>source | 78
  local start="${1-$PWD}" pin name rc
  local agent="$(pi_agent_dir)"
  pin="$(lane_pin_find "$start")"; rc=$?
  if [ "$rc" -eq 0 ]; then
    name="$(lane_pin_parse "$pin")" || return 78
    acct_dir "$name" >/dev/null || return 78
    printf '%s\t%s\t%s\n' "$name" "lane" "$pin"; return 0
  elif [ "$rc" -eq 2 ]; then
    return 78   # ambiguous nearest pin: refuse, never fall through to tier 2 (Critical 1)
  fi
  if [ -r "$agent/account" ]; then
    name="$(head -1 "$agent/account" | tr -d '[:space:]')"
    [ -n "$name" ] || return 78
    acct_dir "$name" >/dev/null || return 78
    printf '%s\t%s\t%s\n' "$name" "pointer" "$agent/account"; return 0
  fi
  return 78
}

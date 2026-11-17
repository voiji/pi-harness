#!/usr/bin/env bash
# The single source of "which accounts exist". The shim, pi-acct set and
# pi-acct status all call this; three copies is what review finding #8 was.
ACCT_NAME_RE='^[A-Za-z0-9][A-Za-z0-9_-]*$'

pi_agent_dir() { # -> path; the single source of "where is the agent dir".
  # PI_HARNESS_TEST_AGENT_DIR stays FIRST and is named so a plain
  # `PI_AGENT_DIR` left in an operator's or parent process's environment
  # is never mistaken for it and never wins: the name itself is this
  # kit's own test fixture hook (the unit suites depend on it winning
  # there), not a production override. PI_CODING_AGENT_DIR is pi's own
  # real, documented override (`pi --help`) and is the ONLY production
  # override -- without checking it here, install.sh/pi-acct/the shim
  # would read and write a directory pi itself never consults whenever
  # an operator has that var set, which is exactly the silent
  # environment-dependence this kit exists to kill.
  printf '%s\n' "${PI_HARNESS_TEST_AGENT_DIR:-${PI_CODING_AGENT_DIR:-${HOME-}/.pi/agent}}"
}

acct_dir() { # <name> -> path, or exit 1
  local n="${1-}"
  [[ "$n" =~ $ACCT_NAME_RE ]] || return 1
  # ~/.claude is loggedIn:false on this machine; a blessed name for it would
  # pass a directory check and fail at the first API call. See spec fact 5.
  [ "$n" = "default" ] && return 1
  # No HOME means no valid account directory -- without this, an unset
  # HOME silently yields a root-anchored path like /.claude-work, which
  # resolve_account would then accept as real. Fail the name instead.
  [ -n "${HOME-}" ] || return 1
  printf '%s/.claude-%s\n' "${HOME-}" "$n"
}

acct_list() { # valid names whose directory exists; directories only
  local d n
  for d in "${HOME-}"/.claude-*; do
    [ -d "$d" ] || continue          # skips .claude.json, .claude.json.backup, *.recovery
    n="${d##*/.claude-}"
    [[ "$n" =~ $ACCT_NAME_RE ]] || continue
    printf '%s\n' "$n"
  done
}

acct_json() { # <name> <field> -> value ('' if unavailable)
  local dir; dir="$(acct_dir "$1")" || return 1
  CLAUDE_CONFIG_DIR="$dir" claude auth status --json 2>/dev/null | python3 -c '
import json,sys
# Note: .get(field, "") or "" collapses all falsy values (false, 0, "", null) to ""
try: print(json.load(sys.stdin).get(sys.argv[1], "") or "")
except Exception: print("")
' "$2"
}

acct_logged_in() { [ "$(acct_json "$1" loggedIn)" = "True" ]; }

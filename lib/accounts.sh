#!/usr/bin/env bash
# The single source of "which accounts exist". The shim, pi-acct set and
# pi-acct status all call this; three copies is what review finding #8 was.
. "$(dirname "${BASH_SOURCE[0]}")/claude.sh"   # claude_real_bin, claude_child_env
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
  #
  # Review finding 9: pi canonicalizes PI_CODING_AGENT_DIR (getAgentDir ->
  # normalizePath in pi 1.5.2): "~" becomes HOME and "~/x" becomes HOME/x.
  # Any other value stays as written, so a relative one resolves against
  # pi's own startup cwd, which the shim (run from a lane) cannot know.
  # The kit mirrors the tilde expansion and refuses everything that is
  # still not absolute (rc 1, nothing printed; pi_agent_dir_error says why).
  # Without this, install and pi-acct wrote to a literal ./~ directory.
  if [ -n "${PI_HARNESS_TEST_AGENT_DIR:-}" ]; then
    printf '%s\n' "$PI_HARNESS_TEST_AGENT_DIR"; return 0
  fi
  local d="${PI_CODING_AGENT_DIR:-}"
  if [ -z "$d" ]; then
    [ -n "${HOME-}" ] || return 1
    printf '%s\n' "${HOME-}/.pi/agent"; return 0
  fi
  case "$d" in
    "~"|"~/"*) [ -n "${HOME-}" ] || return 1; d="${HOME-}${d#\~}" ;;
  esac
  case "$d" in
    /*) printf '%s\n' "$d" ;;
    *)  return 1 ;;
  esac
}

pi_agent_dir_error() { # -> one line naming why pi_agent_dir failed (the one place this text lives)
  if [ -n "${PI_CODING_AGENT_DIR:-}" ]; then
    printf 'PI_CODING_AGENT_DIR=%s is not an absolute path or ~/ path (pi would resolve it against its own startup directory); set it to an absolute path\n' \
      "$PI_CODING_AGENT_DIR"
  else
    printf 'HOME is unset, so the agent directory ~/.pi/agent cannot be located; set HOME or PI_CODING_AGENT_DIR\n'
  fi
}

acct_path() { # <name> -> computed path for that name, WITHOUT checking it exists
  # Pure name->path formula, one fact one place: acct_dir (below) uses this
  # for the existence-checked lookup, and resolve.sh's failure-message
  # composer uses it too, to name the missing directory for causes (c)/(d)
  # -- without this split, that composer would have had to re-derive
  # "$HOME/.claude-$n" itself, a second copy of the same formula.
  local n="${1-}"
  [[ "$n" =~ $ACCT_NAME_RE ]] || return 1
  # ~/.claude is loggedIn:false on this machine; a blessed name for it would
  # pass a directory check and fail at the first API call. See spec fact 5.
  [ "$n" = "default" ] && return 1
  # No HOME means no valid account directory -- without this, an unset
  # HOME silently yields a root-anchored path like /.claude-work, which
  # resolve_account would then accept as real. Fail the name instead.
  [ -n "${HOME-}" ] || return 1
  printf '%s\n' "${HOME-}/.claude-$n"
}

acct_dir() { # <name> -> path, or exit 1 (bad name, no HOME, or no such directory)
  local dir
  dir="$(acct_path "${1-}")" || return 1
  # Critical 2: the directory must actually EXIST, not merely be a
  # well-formed name. Without this, a typo'd pointer or a lane pin
  # naming a ghost account resolved successfully (sentinel ran, exit 0)
  # -- and on the owner's real disk, caused `claude` to CREATE the ghost
  # directory on first use. One check, here, so every caller (both
  # resolve_account tiers, and pi-acct set) gets it for free -- "one
  # fact, one place" instead of a second `[ -d ]` duplicated at each
  # call site.
  [ -d "$dir" ] || return 1
  printf '%s\n' "$dir"
}

acct_name_of_dir() { # <folder> -> account name; rc 1 when it is not ~/.claude-<valid name>
  # The inverse of acct_path. limitswap answers with a folder, and the
  # model-access store (lib/model-access.sh) keys on the name.
  local d="${1-}" n
  [ -n "${HOME-}" ] && [ "${d%/*}" = "${HOME-}" ] || return 1
  n="${d##*/.claude-}"
  [ "$n" != "$d" ] && [[ "$n" =~ $ACCT_NAME_RE ]] && [ "$n" != "default" ] || return 1
  printf '%s\n' "$n"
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
  # Asks the same binary, under the same environment, that the shim execs
  # (lib/claude.sh). Review finding 1: a bare `claude` here could be the
  # shim itself, which ignores CLAUDE_CONFIG_DIR, and an inherited token
  # (stripped by the shim) could report a login the shim never uses.
  local dir real; dir="$(acct_dir "$1")" || return 1
  real="$(claude_real_bin)" || { printf '\n'; return 0; }
  claude_child_env "$dir"
  env -i "${CLAUDE_ENVARGS[@]}" "$real" auth status --json 2>/dev/null | python3 -c '
import json,sys
# Note: .get(field, "") or "" collapses all falsy values (false, 0, "", null) to ""
try: print(json.load(sys.stdin).get(sys.argv[1], "") or "")
except Exception: print("")
' "$2"
}

acct_logged_in() { [ "$(acct_json "$1" loggedIn)" = "True" ]; }

#!/usr/bin/env bash
# Resolution is two tiers, both read from disk. PI_ACCOUNT was removed by
# review: an env var does not reach pi-actors' tmux-pane children, which is
# the exact silent environment-dependence this design exists to remove.
PIN_RE='^[[:space:]]*(export[[:space:]]+)?LANE_ACCOUNT=["'"'"']?([A-Za-z0-9][A-Za-z0-9_-]*)["'"'"']?[[:space:]]*$'
PIN_ANY='^[[:space:]]*(export[[:space:]]+)?LANE_ACCOUNT='

lane_pin_parse() { # <file> -> name | 1 absent | 2 "ambiguous"/"malformed"/"unreadable" on stdout, rc 2
  local f="${1-}" n matches grc
  [ -f "$f" ] || return 1
  # grep -c exits 0 (matches), 1 (no match, prints 0) or 2 (error). Review
  # finding 3: `|| true` used to fold an unreadable file into "0 matches",
  # so the walk climbed past a pin it could not read. A file that exists
  # but cannot be read is an error, the same as an ambiguous one.
  matches="$(grep -cE "$PIN_ANY" "$f" 2>/dev/null)"; grc=$?
  if [ "$grc" -gt 1 ]; then printf 'unreadable\n'; return 2; fi
  [ "${matches:-0}" -eq 0 ] && return 1
  if [ "$matches" -gt 1 ]; then printf 'ambiguous\n'; return 2; fi  # ambiguity is an error
  n="$(sed -nE "s/$PIN_RE/\2/p" "$f")"
  if [ -z "$n" ]; then printf 'malformed\n'; return 2; fi          # present but malformed, e.g. ../../etc
  printf '%s\n' "$n"
}

# IS THIS LANE OURS? repo-gates' scripts/lane.sh puts its worktrees at the same
# <parent>/<repo>-<lane> path and writes a .lane-env there too, with
# `export LANE=<name>` like ours. The proof is the account line, which
# `bin/lane new` always writes and lane.sh never does. Any account line counts, even a
# malformed one: that is our lane with a bad pin, not another tool's lane.
# Removing another tool's lane here would skip its own teardown, so
# `bin/lane rm` and `pin` refuse it by name, `list` marks it, and `bin/prepare`
# never reuses it.
lane_owned() { # <dir> -> 0 when this kit made the lane
  [ -f "$1/.lane-env" ] && grep -qE "$PIN_ANY" "$1/.lane-env" 2>/dev/null
}

lane_pin_find() { # <startdir> -> path of nearest .lane-env declaring a pin, OR (rc 2) "path<TAB>ambiguous|malformed|unreadable"; rc: 0 found, 1 absent, 2 unusable pin, 3 startdir cannot be resolved
  # pwd -P: cc-sessions.ts resolves with realpathSync, so a symlinked lane
  # would otherwise be two different cwds to the two components.
  # Review finding 3: a start directory that cannot be resolved (deleted,
  # or not searchable) may sit inside a pinned lane, so it is rc 3, never
  # rc 1 ("absent"), which would let tier 2 bill the pointer's account.
  local d; d="$(cd "${1-$PWD}" 2>/dev/null && pwd -P)" || return 3
  # An empty/unset HOME must not become "wherever we happen to be standing":
  # cd "" is a no-op, so cd-ing an unset HOME would silently make the walk
  # bound equal cwd, stopping the walk dead right where it started. Leave
  # the bound empty instead -- a physical path is never "", so the loop's
  # own "!= /" term is what terminates it.
  local home=''
  if [ -n "${HOME-}" ]; then home="$(cd "${HOME-}" 2>/dev/null && pwd -P)" || home="${HOME-}"; fi
  local rc problem
  while [ -n "$d" ] && [ "$d" != "/" ] && [ "$d" != "$home" ]; do
    # Review finding 5: the HOME bound holds only when cwd is under HOME.
    # Outside it, the walk would read .lane-env from directories other
    # users can write (such as /tmp), where a planted pin could switch the
    # account or block the lane. So the walk also stops at the first
    # directory that we do not own or that group or other users can write
    # to, and never reads a pin there. `-O` is bash 3.2-safe; `find -perm
    # -0020 -o -perm -0002` (either write bit) is the portable mode test, since
    # stat flags differ between BSD and GNU.
    [ -O "$d" ] || return 1
    [ -z "$(find "$d" -maxdepth 0 \( -perm -0020 -o -perm -0002 \) 2>/dev/null)" ] || return 1
    problem="$(lane_pin_parse "$d/.lane-env" 2>/dev/null)"
    rc=$?
    if [ "$rc" -eq 0 ]; then
      printf '%s\n' "$d/.lane-env"; return 0
    elif [ "$rc" -eq 2 ]; then
      # Ambiguity/malformation is an error, not "absent" -- it must STOP
      # the walk here and propagate, never be swallowed into "keep
      # climbing" (rc=1's behaviour). Falling through to a parent's pin
      # (or to tier 2) would silently resolve a DIFFERENT lane's account
      # through a file that named no account unambiguously. Critical 1.
      # Carry the file path AND which problem it was (not just rc=2) so
      # resolve_account can tell an operator the real cause instead of a
      # hardcoded guess -- see resolve_failure_cause below.
      printf '%s\t%s\n' "$d/.lane-env" "$problem"
      return 2
    fi
    d="$(dirname "$d")"
  done
  return 1
}

resolve_account() { # <startdir> -> name<TAB>tier<TAB>source | 78, with ONE reason line on
                     # stdout on failure: REASON<TAB>detail... -- this is the only channel
                     # that survives a caller's `RESOLVED="$(resolve_account ...)"` command
                     # substitution, since that runs in a subshell and a global var set in
                     # here would never reach the caller. See resolve_failure_cause/_fix.
  local start="${1-$PWD}" pin name rc acctpath
  # `local x="$(...)"` would hide the exit status, so declare first.
  local agent
  agent="$(pi_agent_dir)" || { printf 'AGENT_DIR_INVALID\n'; return 78; }   # review finding 9
  pin="$(lane_pin_find "$start")"; rc=$?
  if [ "$rc" -eq 0 ]; then
    name="$(lane_pin_parse "$pin")" || {
      printf 'LANE_PIN_RACE\t%s\n' "$pin"; return 78
    }
    if ! acct_dir "$name" >/dev/null; then
      acctpath="$(acct_path "$name" 2>/dev/null)" || acctpath="(cannot compute: invalid name or HOME unset)"
      printf 'LANE_ACCOUNT_MISSING_DIR\t%s\t%s\t%s\n' "$name" "$acctpath" "lane"
      return 78
    fi
    printf '%s\t%s\t%s\n' "$name" "lane" "$pin"; return 0
  elif [ "$rc" -eq 2 ]; then
    # $pin is "path<TAB>ambiguous|malformed" from lane_pin_find above.
    printf 'AMBIGUOUS_PIN\t%s\n' "$pin"
    return 78   # ambiguous/malformed/unreadable nearest pin: refuse, never fall through to tier 2 (Critical 1)
  elif [ "$rc" -eq 3 ]; then
    printf 'UNRESOLVABLE_CWD\t%s\n' "$start"
    return 78   # review finding 3: cannot tell whether a lane pin applies, so refuse
  fi
  if [ -r "$agent/account" ]; then
    name="$(head -1 "$agent/account" | tr -d '[:space:]')"
    if [ -z "$name" ]; then
      printf 'POINTER_EMPTY\t%s\n' "$agent/account"
      return 78
    fi
    if ! acct_dir "$name" >/dev/null; then
      acctpath="$(acct_path "$name" 2>/dev/null)" || acctpath="(cannot compute: invalid name or HOME unset)"
      printf 'POINTER_ACCOUNT_MISSING_DIR\t%s\t%s\t%s\n' "$name" "$acctpath" "pointer"
      return 78
    fi
    printf '%s\t%s\t%s\n' "$name" "pointer" "$agent/account"; return 0
  fi
  # Canonicalize for the message the same way lane_pin_find's own walk
  # does (cd + pwd -P): $start as handed in may be a logical/symlinked
  # path, and the message should name the directory the walk actually
  # climbed from, not an accident of how the caller spelled it.
  local startdir; startdir="$(cd "$start" 2>/dev/null && pwd -P)" || startdir="$start"
  printf 'NO_PIN_NO_POINTER\t%s\t%s\n' "$startdir" "$agent/account"
  return 78
}

resolve_fixed_account() { # <startdir> <name> -> name<TAB>fixed<TAB>pin-path-or-dash | 78 + one reason line
  # The account is fixed by the caller (claude-for-pi --account <name>, from a claude-acct/<name>/ model).
  # Only a lane pin can contradict it: the pointer file is not used. A pin that cannot be
  # read refuses, as in resolve_account, so a work lane can never run on another account.
  local start="${1-$PWD}" want="${2-}" pin rc name acctpath
  pin="$(lane_pin_find "$start")"; rc=$?
  if [ "$rc" -eq 2 ]; then printf 'AMBIGUOUS_PIN\t%s\n' "$pin"; return 78; fi
  if [ "$rc" -eq 3 ]; then printf 'UNRESOLVABLE_CWD\t%s\n' "$start"; return 78; fi
  if [ "$rc" -eq 0 ]; then
    name="$(lane_pin_parse "$pin")" || { printf 'LANE_PIN_RACE\t%s\n' "$pin"; return 78; }
    if [ "$name" != "$want" ]; then
      printf 'FIXED_PIN_CONFLICT\t%s\t%s\t%s\n' "$want" "$name" "$pin"; return 78
    fi
  else
    pin=""
  fi
  if ! acct_dir "$want" >/dev/null; then
    acctpath="$(acct_path "$want" 2>/dev/null)" || acctpath="(cannot compute: invalid name or HOME unset)"
    printf 'FIXED_ACCOUNT_MISSING_DIR\t%s\t%s\n' "$want" "$acctpath"; return 78
  fi
  printf '%s\tfixed\t%s\n' "$want" "${pin:--}"
}

resolve_failure_cause() { # <line from a failed resolve_account> -> one or more human lines (no trailing "fix")
  local line="${1-}" token
  token="$(printf '%s' "$line" | cut -f1)"
  case "$token" in
    NO_PIN_NO_POINTER)
      local dir ptr; dir="$(printf '%s' "$line" | cut -f2)"; ptr="$(printf '%s' "$line" | cut -f3)"
      printf '  tier 1:  no .lane-env declaring LANE_ACCOUNT between %s and the home directory\n' "$dir"
      printf '  tier 2:  no readable %s\n' "$ptr"
      ;;
    AMBIGUOUS_PIN)
      # Named pinfile, not path: in zsh (unlike bash), `path` is tied to
      # $PATH, so a `local path="/some/.lane-env"` here would clobber the
      # shell's own command search path for the rest of this function --
      # harmless under the bash shebang every caller actually uses, but a
      # landmine for anyone who sources lib/resolve.sh interactively.
      local pinfile problem; pinfile="$(printf '%s' "$line" | cut -f2)"; problem="$(printf '%s' "$line" | cut -f3)"
      case "$problem" in
        ambiguous)  printf '  cause:   %s declares LANE_ACCOUNT more than once (ambiguous pin)\n' "$pinfile" ;;
        unreadable) printf '  cause:   %s exists but cannot be read (unreadable pin)\n' "$pinfile" ;;
        *)          printf '  cause:   %s has a malformed LANE_ACCOUNT value\n' "$pinfile" ;;
      esac
      ;;
    AGENT_DIR_INVALID)
      printf '  cause:   %s\n' "$(pi_agent_dir_error)"
      ;;
    UNRESOLVABLE_CWD)
      printf '  cause:   the working directory %s cannot be resolved (deleted or not searchable), so its lane pin cannot be checked\n' \
        "$(printf '%s' "$line" | cut -f2)"
      ;;
    LANE_ACCOUNT_MISSING_DIR|POINTER_ACCOUNT_MISSING_DIR)
      local name dir tiernum
      name="$(printf '%s' "$line" | cut -f2)"; dir="$(printf '%s' "$line" | cut -f3)"
      tiernum=1; [ "$token" = "POINTER_ACCOUNT_MISSING_DIR" ] && tiernum=2
      printf '  cause:   tier %s chose account "%s", but %s does not exist\n' "$tiernum" "$name" "$dir"
      ;;
    POINTER_EMPTY)
      local ptr; ptr="$(printf '%s' "$line" | cut -f2)"
      printf '  cause:   %s is empty\n' "$ptr"
      ;;
    FIXED_PIN_CONFLICT)
      printf '  cause:   the model fixes account "%s", but %s pins this folder to "%s"\n' \
        "$(printf '%s' "$line" | cut -f2)" "$(printf '%s' "$line" | cut -f4)" "$(printf '%s' "$line" | cut -f3)"
      ;;
    FIXED_ACCOUNT_MISSING_DIR)
      printf '  cause:   the model fixes account "%s", but %s does not exist\n' \
        "$(printf '%s' "$line" | cut -f2)" "$(printf '%s' "$line" | cut -f3)"
      ;;
    LANE_PIN_RACE)
      printf '  cause:   %s changed while being read; re-run\n' "$(printf '%s' "$line" | cut -f2)"
      ;;
    *)
      printf '  cause:   unknown\n'
      ;;
  esac
}

resolve_failure_fix() { # <line from a failed resolve_account> -> exactly one line: the fix
  local line="${1-}" token
  token="$(printf '%s' "$line" | cut -f1)"
  case "$token" in
    AMBIGUOUS_PIN)
      local pinfile problem; pinfile="$(printf '%s' "$line" | cut -f2)"  # not "path" -- see cause branch above
      problem="$(printf '%s' "$line" | cut -f3)"
      if [ "$problem" = "unreadable" ]; then
        printf 'make %s readable by you (or remove it), then re-run\n' "$pinfile"
      else
        printf 'edit %s to declare LANE_ACCOUNT exactly once, with a valid account name\n' "$pinfile"
      fi
      ;;
    AGENT_DIR_INVALID)
      printf 'set PI_CODING_AGENT_DIR to an absolute path (or ~/...) that matches what pi uses\n'
      ;;
    UNRESOLVABLE_CWD)
      printf 're-run from a directory that exists and that you can enter\n'
      ;;
    LANE_ACCOUNT_MISSING_DIR|POINTER_ACCOUNT_MISSING_DIR|FIXED_ACCOUNT_MISSING_DIR)
      local name; name="$(printf '%s' "$line" | cut -f2)"
      printf 'account "%s" must exist and be logged in (pi-acct status lists valid names)\n' "$name"
      ;;
    FIXED_PIN_CONFLICT)
      printf 'use claude-acct/%s/<model> in this folder, or run from a folder that is not pinned\n' \
        "$(printf '%s' "$line" | cut -f3)"
      ;;
    *)
      printf 'pi-acct set <name>     (pi-acct status lists valid names)\n'
      ;;
  esac
}

#!/usr/bin/env bash
# The status line is the hub's ENTIRE view of a lane. pi-actors delivers a
# child's full answer to its parent cut at 16K characters, so a verbose
# builder would otherwise cost the hub 16K per lane; this contract makes it
# cost one row. Validation happens at the WRITE boundary so a malformed line
# never reaches the board.
# Returns: 0 success, 2 invalid input, 3 I/O failure
STATUS_VERDICTS='GREEN RED PARKED-LIMIT LOST'
STATUS_COUNTS_RE='^[0-9]+ of [0-9]+$'

# The cwd-derived default is for the HUB and for test fixtures only: the hub
# runs from the repo root, so ${PWD}/lanes is the board's own directory. A
# BUILDER must never rely on it -- its cwd is the sibling lane worktree, so
# ${PWD}/lanes would resolve inside the lane and the board would never look
# there (the measured Critical-1b defect). A builder passes status_write an
# explicit ABSOLUTE path instead, the one the hub computed into its brief's
# `Status:` field. One rule for every path crossing the hub<->builder
# boundary: absolute, computed by the hub, carried in the brief or the task.
status_dir() { printf '%s\n' "${PI_HARNESS_LANES_DIR:-${PWD}/lanes}"; }

status_valid_verdict() { # <text>
  local v w
  for w in $STATUS_VERDICTS; do [ "${1-}" = "$w" ] && return 0; done
  return 1
}

status_valid_counts() { [[ "${1-}" =~ $STATUS_COUNTS_RE ]]; }

status_valid_fields() { # <lane> <verdict> <counts> <report> <model> <account> -> 0 valid | 2 invalid
  local lane="${1-}" verdict="${2-}" counts="${3-}" report="${4-}" model="${5-}" acct="${6-}"
  [ -n "$lane" ] || return 2
  status_valid_verdict "$verdict" || return 2
  status_valid_counts "$counts" || return 2
  [ -n "$report" ] && [ -n "$model" ] && [ -n "$acct" ] || return 2
  # Reject fields containing TAB or newline (would corrupt the line or truncate at parse time)
  [[ "$lane" != *$'\t'* ]] && [[ "$lane" != *$'\n'* ]] || return 2
  [[ "$verdict" != *$'\t'* ]] && [[ "$verdict" != *$'\n'* ]] || return 2
  [[ "$counts" != *$'\t'* ]] && [[ "$counts" != *$'\n'* ]] || return 2
  [[ "$report" != *$'\t'* ]] && [[ "$report" != *$'\n'* ]] || return 2
  [[ "$model" != *$'\t'* ]] && [[ "$model" != *$'\n'* ]] || return 2
  [[ "$acct" != *$'\t'* ]] && [[ "$acct" != *$'\n'* ]] || return 2
  return 0
}

# The 7th argument is how a BUILDER names its target: the absolute path from
# its brief's `Status:` field. Omitted (hub, test fixtures) it falls back to
# status_dir()/<lane>.status. A relative 7th argument is REFUSED rather than
# resolved against the caller's cwd -- resolving it is precisely how the
# builder's status file landed where the board never looks.
status_write() { # <lane> <verdict> <counts> <report> <model> <account> [abs-status-file] -> 0 written | 2 invalid | 3 I/O failure
  local lane="${1-}" verdict="${2-}" counts="${3-}" report="${4-}" model="${5-}" acct="${6-}" target="${7-}"
  status_valid_fields "$lane" "$verdict" "$counts" "$report" "$model" "$acct" || return 2
  local dir out
  if [ -n "$target" ]; then
    case "$target" in
      /*) ;;
      *) printf 'status_write: status path must be absolute, got %q\n' "$target" >&2; return 2 ;;
    esac
    dir="$(dirname "$target")"; out="$target"
  else
    dir="$(status_dir)"; out="$dir/$lane.status"
  fi
  if ! mkdir -p "$dir" 2>/dev/null; then
    printf 'status_write: cannot write %s (I/O failure)\n' "$dir" >&2
    return 3
  fi
  # Check directory is writable before attempting writes
  if [ ! -w "$dir" ]; then
    printf 'status_write: cannot write %s (not writable)\n' "$dir" >&2
    return 3
  fi
  local tmp="$dir/.$(basename "$out").$$"
  # Capture stderr for race conditions; genuine errors must surface
  local err; err="$(printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$lane" "$verdict" "$counts" "$report" "$model" "$acct" > "$tmp" 2>&1)" || {
    rm -f "$tmp"
    if [ -n "$err" ]; then
      printf 'status_write: cannot write %s (I/O failure)\n' "$dir" >&2
      printf '%s\n' "$err" >&2
    else
      printf 'status_write: cannot write %s (I/O failure)\n' "$dir" >&2
    fi
    return 3
  }
  # Move temp to final location; capture stderr for race conditions
  err="$(mv -f "$tmp" "$out" 2>&1)" || {
    rm -f "$tmp"
    if [ -n "$err" ]; then
      printf 'status_write: cannot write %s (I/O failure)\n' "$dir" >&2
      printf '%s\n' "$err" >&2
    else
      printf 'status_write: cannot write %s (I/O failure)\n' "$dir" >&2
    fi
    return 3
  }
}

status_parse() { # <file> -> six TAB fields | 1 absent | 2 malformed
  local f="${1-}"
  [ -f "$f" ] || return 1
  local linecount; linecount="$(wc -l <"$f")"
  [ "$linecount" -eq 1 ] || return 2
  local line; line="$(cat "$f")"
  local n; n="$(awk -F'\t' '{print NF}' <<<"$line")"
  [ "${n:-0}" -eq 6 ] || return 2
  local lane verdict counts report model acct
  lane="$(cut -f1 <<<"$line")"
  verdict="$(cut -f2 <<<"$line")"
  counts="$(cut -f3 <<<"$line")"
  report="$(cut -f4 <<<"$line")"
  model="$(cut -f5 <<<"$line")"
  acct="$(cut -f6 <<<"$line")"
  status_valid_fields "$lane" "$verdict" "$counts" "$report" "$model" "$acct" || return 2
  printf '%s\n' "$line"
}

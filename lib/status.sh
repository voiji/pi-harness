#!/usr/bin/env bash
# The status line is the hub's ENTIRE view of a lane. pi-actors delivers a
# child's full answer to its parent cut at 16K characters, so a verbose
# builder would otherwise cost the hub 16K per lane; this contract makes it
# cost one row. Validation happens at the WRITE boundary so a malformed line
# never reaches the board.
# Returns: 0 success, 2 invalid input, 3 I/O failure
STATUS_VERDICTS='GREEN RED PARKED-LIMIT LOST'
STATUS_COUNTS_RE='^[0-9]+ of [0-9]+$'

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

status_write() { # <lane> <verdict> <counts> <report> <model> <account> -> 0 written | 2 invalid | 3 I/O failure
  local lane="${1-}" verdict="${2-}" counts="${3-}" report="${4-}" model="${5-}" acct="${6-}"
  status_valid_fields "$lane" "$verdict" "$counts" "$report" "$model" "$acct" || return 2
  local dir; dir="$(status_dir)"
  if ! mkdir -p "$dir" 2>/dev/null; then
    printf 'status_write: cannot write %s (I/O failure)\n' "$dir" >&2
    return 3
  fi
  # Check directory is writable before attempting writes
  if [ ! -w "$dir" ]; then
    printf 'status_write: cannot write %s (not writable)\n' "$dir" >&2
    return 3
  fi
  local tmp="$dir/.$lane.status.$$"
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
  err="$(mv -f "$tmp" "$dir/$lane.status" 2>&1)" || {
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

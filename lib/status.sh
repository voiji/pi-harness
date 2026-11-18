#!/usr/bin/env bash
# The status line is the hub's ENTIRE view of a lane. pi-actors delivers a
# child's full answer to its parent cut at 16K characters, so a verbose
# builder would otherwise cost the hub 16K per lane; this contract makes it
# cost one row. Validation happens at the WRITE boundary so a malformed line
# never reaches the board.
STATUS_VERDICTS='GREEN RED PARKED-LIMIT LOST'
STATUS_COUNTS_RE='^[0-9]+ of [0-9]+$'

status_dir() { printf '%s\n' "${PI_HARNESS_LANES_DIR:-${PWD}/lanes}"; }

status_valid_verdict() { # <text>
  local v w
  for w in $STATUS_VERDICTS; do [ "${1-}" = "$w" ] && return 0; done
  return 1
}

status_valid_counts() { [[ "${1-}" =~ $STATUS_COUNTS_RE ]]; }

status_write() { # <lane> <verdict> <counts> <report> <model> <account>
  local lane="${1-}" verdict="${2-}" counts="${3-}" report="${4-}" model="${5-}" acct="${6-}"
  [ -n "$lane" ] || return 2
  status_valid_verdict "$verdict" || return 2
  status_valid_counts "$counts" || return 2
  [ -n "$report" ] && [ -n "$model" ] && [ -n "$acct" ] || return 2
  local dir; dir="$(status_dir)"; mkdir -p "$dir" || return 2
  local tmp="$dir/.$lane.status.$$"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$lane" "$verdict" "$counts" "$report" "$model" "$acct" > "$tmp" \
    && mv -f "$tmp" "$dir/$lane.status"
}

status_parse() { # <file> -> six TAB fields | 1 absent | 2 malformed
  local f="${1-}"
  [ -f "$f" ] || return 1
  local line; line="$(head -1 "$f")"
  local n; n="$(awk -F'\t' '{print NF}' <<<"$line")"
  [ "${n:-0}" -eq 6 ] || return 2
  local verdict counts
  verdict="$(cut -f2 <<<"$line")"; counts="$(cut -f3 <<<"$line")"
  status_valid_verdict "$verdict" || return 2
  status_valid_counts "$counts" || return 2
  printf '%s\n' "$line"
}

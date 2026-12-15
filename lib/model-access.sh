#!/usr/bin/env bash
# Which account may run which model: the one place both routes read.
#
# An account can be logged in and under its usage limit and still refuse a
# model. Measured 2026-12-15: the work account answers "Fable 5.2 requires
# usage credits." for claude-fable-5-1 and claude-fable-5-2, and personal runs
# both. limitswap knows usage only, so it can move a request onto an account
# that refuses the model.
#
# The store is learned, not written by hand. extensions/claude-acct.ts calls
# access_deny when the bridge returns that refusal before any output, and
# bin/claude-for-pi --model <id> reads access_denied before it settles on an
# account. Each row expires after PI_HARNESS_ACCESS_TTL seconds (default one
# day), because the organization can turn on usage credits at any time.
#
# File: <agent dir>/model-access, one row per pair: account<TAB>model<TAB>epoch.
# Needs lib/accounts.sh (pi_agent_dir) loaded first.

access_file() { # -> path of the store; rc 1 when the agent folder cannot be located
  local agent; agent="$(pi_agent_dir)" || return 1
  printf '%s/model-access\n' "$agent"
}

access_ttl() { # -> seconds a denial stays valid
  local t="${PI_HARNESS_ACCESS_TTL:-86400}"
  [[ "$t" =~ ^[0-9]+$ ]] || t=86400
  printf '%s\n' "$t"
}

access_denied() { # <account> <model>: rc 0 when a denial for this pair is still valid
  local acct="${1-}" model="${2-}" file now ttl a m t
  [ -n "$acct" ] && [ -n "$model" ] || return 1
  file="$(access_file)" || return 1
  [ -r "$file" ] || return 1
  now="$(date +%s)"; ttl="$(access_ttl)"
  while IFS=$'\t' read -r a m t; do
    [ "$a" = "$acct" ] && [ "$m" = "$model" ] || continue
    [[ "$t" =~ ^[0-9]+$ ]] || continue
    [ $((now - t)) -lt "$ttl" ] && return 0
  done < "$file"
  return 1
}

access_deny() { # <account> <model>: records the denial now; drops expired rows and any older row for the pair
  local acct="${1-}" model="${2-}" file tmp now ttl a m t
  [[ "$acct" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]] || return 1
  [[ "$model" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return 1
  file="$(access_file)" || return 1
  mkdir -p "$(dirname "$file")" || return 1
  now="$(date +%s)"; ttl="$(access_ttl)"
  # Atomic, as pi-acct set writes the pointer: a temp file in the same folder,
  # then a rename. Two pi processes that deny at once can lose one row; the
  # next refusal writes it again, so no lock.
  tmp="$file.tmp$$"
  {
    if [ -r "$file" ]; then
      while IFS=$'\t' read -r a m t; do
        [ -n "$a" ] && [[ "$t" =~ ^[0-9]+$ ]] || continue
        [ "$a" = "$acct" ] && [ "$m" = "$model" ] && continue
        [ $((now - t)) -lt "$ttl" ] || continue
        printf '%s\t%s\t%s\n' "$a" "$m" "$t"
      done < "$file"
    fi
    printf '%s\t%s\t%s\n' "$acct" "$model" "$now"
  } > "$tmp" || { rm -f "$tmp" 2>/dev/null; return 1; }
  mv -f "$tmp" "$file" || { rm -f "$tmp" 2>/dev/null; return 1; }
}

limitswap_full_accounts() { # -> one account name per line that limitswap reads at 100% of a limit; nothing when it cannot tell
  # Hot (over limitswap's threshold) is still usable for a model only one
  # account can run. Full is not. --cached: this runs on a request, so it
  # never calls the usage endpoint. Any failure prints nothing, so the
  # account stays a candidate and a real limit shows as the bridge's error.
  [ "${LIMITSWAP_DISABLE:-0}" != 1 ] && command -v limitswap >/dev/null 2>&1 || return 0
  limitswap status --json --cached 2>/dev/null | python3 -c '
import json, sys
try:
    rows = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for r in rows if isinstance(rows, list) else []:
    try:
        if max(float(r.get("pct") or 0), float(r.get("weekly_pct") or 0)) >= 100:
            print(r["account"])
    except Exception:
        pass
' 2>/dev/null
  return 0
}

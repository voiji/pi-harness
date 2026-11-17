#!/usr/bin/env bash
# Item 8: moved here from test/unit/shim.test.sh so this bash
# 3.2/macOS-portable timeout (no dependency on `timeout`/`gtimeout`;
# coreutils is not guaranteed present) is one fact, one place for any
# suite that needs it, not just shim.test.sh's own self-exclusion check.
#
# A self-exclusion regression in the shim can make it `exec` into itself
# through a symlink, recursing forever without ever forking a new
# process (exec replaces the image in place) -- without this wrapper
# that failure mode hangs the whole suite instead of failing it legibly.
#
# MARKER only gets created if the watchdog actually fires its kill --
# i.e. the command was still running when the deadline hit. If the
# command finishes first, the watchdog is killed while still asleep and
# MARKER is never created, so its presence afterward is an unambiguous
# "this is why not" for a captured timeout.
run_with_timeout() { # <seconds> <code-string> -> stdout+stderr of code; return 124 on timeout, else code's own exit status
  local secs="$1" code="$2" out marker rc
  out="$(mktemp)"; marker="$(mktemp)"; rm -f "$marker"
  ( eval "$code" ) > "$out" 2>&1 &
  local cmd_pid=$!
  # The watchdog's own stdout/stderr must be redirected away explicitly:
  # left inherited, it (and, if it fires, the orphaned `sleep` left behind
  # by killing it) holds the *caller's* $(...) pipe open, so a fast,
  # successful command still blocks for the full timeout waiting on that
  # pipe to reach EOF -- measured directly: without this redirect, a
  # command finishing in under 20ms still made the enclosing capture take
  # the entire timeout window.
  ( sleep "$secs" && kill -9 "$cmd_pid" 2>/dev/null && : > "$marker" ) >/dev/null 2>&1 &
  local watchdog_pid=$!
  wait "$cmd_pid" 2>/dev/null
  rc=$?
  kill "$watchdog_pid" 2>/dev/null; wait "$watchdog_pid" 2>/dev/null
  cat "$out"; rm -f "$out"
  if [ -e "$marker" ]; then rm -f "$marker"; return 124; fi
  return "$rc"
}

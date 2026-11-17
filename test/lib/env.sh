#!/usr/bin/env bash
# python3 on this machine is an asdf shim that picks its interpreter by
# walking UP from $PWD looking for a .tool-versions file -- it does NOT
# consult $HOME. Every unit test redirects HOME to a mktemp(1) fixture;
# that redirect is NOT what breaks resolution (the shim never looks at
# $HOME). What breaks it is running from a cwd whose upward walk never
# reaches a .tool-versions file -- e.g. a scratch copy of this repo under
# /tmp. Measured: pi-acct.test.sh drops from 9/9 (run from inside the repo,
# under $HOME) to 5/9 (same files, copied to /tmp, run from there) with the
# only difference being cwd. See task-6-report.md for the full before/after
# across all five suites.
#
# Fix: resolve the asdf-selected interpreter's real, absolute binary path
# ONCE, here, by asking for it from the real $HOME -- which carries the
# .tool-versions the shim's walk needs -- captured before any test
# redirects HOME to its own fixture. `cd`-ing into $HOME to ask is what
# makes this independent of wherever the caller's cwd happens to be.
# Resolving sys.executable (not just `command -v python3`) matters: a
# plain `command -v python3` just hands back the shim's own path again,
# which still re-resolves by cwd on every later call; sys.executable is
# the real interpreter binary underneath it, which needs no .tool-versions
# lookup at all once called directly. A wrapper directory holding a
# `python3` symlink to that real binary is then put first on PATH, so
# every later bare `python3` -- including the one inside
# lib/accounts.sh's acct_json -- execs the pinned interpreter directly,
# no matter what HOME or PWD become afterward.
#
# This must be sourced BEFORE a test file redirects HOME to its fixture.
pi_harness_pin_python3() {
  local real_home="${HOME-}" real_py wrapdir
  [ -n "$real_home" ] || return 0   # nothing to pin against; leave PATH alone
  real_py="$(cd "$real_home" 2>/dev/null && python3 -c 'import sys; print(sys.executable)' 2>/dev/null)" || return 0
  [ -n "$real_py" ] && [ -x "$real_py" ] || return 0
  wrapdir="$(mktemp -d)" || return 0
  ln -s "$real_py" "$wrapdir/python3" 2>/dev/null || return 0
  PATH="$wrapdir:$PATH"
  export PATH
}
pi_harness_pin_python3

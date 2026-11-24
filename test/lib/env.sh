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
#
# Item 11: the wrapdir used to be a mktemp(1) directory that nothing ever
# removed -- one leaked per suite run, measured 11 per full offline sweep
# (and 1307 already accumulated on this machine by the time it was fixed).
# Two parts to not leaking it:
#
#  1. REUSE an inherited wrapdir instead of making a second one. smoke.sh
#     sources this file and then runs 11 suites that each source it again,
#     so the sweep made 12 where 1 would do.
#  2. Only the process that CREATED it may remove it. A child suite that
#     deleted an inherited wrapdir would unpin python3 for every suite the
#     sweep had not yet run -- a cleanup that breaks the thing it cleans up
#     after. Hence the OWNER pid check in pi_harness_rm_wrapdir.
#
# bash EXIT traps replace rather than chain, and all 11 suites set their own
# trap after sourcing this file, so a trap registered HERE would simply be
# clobbered. The suites therefore call pi_harness_rm_wrapdir from their own
# trap; the logic stays one fact in one place, only the call site repeats.
pi_harness_pin_python3() {
  local real_home="${HOME-}" real_py wrapdir tdir
  # Already pinned by a parent process (smoke.sh): adopt it, make nothing new.
  if [ -n "${PI_HARNESS_PY_WRAPDIR-}" ] && [ -x "${PI_HARNESS_PY_WRAPDIR}/python3" ]; then
    case ":$PATH:" in
      *":${PI_HARNESS_PY_WRAPDIR}:"*) ;;
      *) PATH="${PI_HARNESS_PY_WRAPDIR}:$PATH"; export PATH ;;
    esac
    return 0
  fi
  [ -n "$real_home" ] || return 0   # nothing to pin against; leave PATH alone
  real_py="$(cd "$real_home" 2>/dev/null && python3 -c 'import sys; print(sys.executable)' 2>/dev/null)" || return 0
  [ -n "$real_py" ] && [ -x "$real_py" ] || return 0
  # Explicit template, not bare `mktemp -d`: on macOS the bare form ignores
  # $TMPDIR (it uses the per-user dir from confstr), and smoke.sh's
  # "tmp hygiene" row measures a child's wrapdir in a private TMPDIR -- which
  # would silently measure nothing if the wrapdir landed somewhere else.
  tdir="${TMPDIR:-/tmp}"; tdir="${tdir%/}"
  wrapdir="$(mktemp -d "$tdir/tmp.XXXXXXXXXX")" || return 0
  ln -s "$real_py" "$wrapdir/python3" 2>/dev/null || { rm -rf "$wrapdir"; return 0; }
  PATH="$wrapdir:$PATH"
  export PATH
  PI_HARNESS_PY_WRAPDIR="$wrapdir";   export PI_HARNESS_PY_WRAPDIR
  PI_HARNESS_PY_WRAPDIR_OWNER="$$";   export PI_HARNESS_PY_WRAPDIR_OWNER
}

# Call this from the sourcing suite's own EXIT trap. A no-op in a process
# that inherited the wrapdir rather than creating it.
pi_harness_rm_wrapdir() {
  [ -n "${PI_HARNESS_PY_WRAPDIR-}" ] || return 0
  [ "${PI_HARNESS_PY_WRAPDIR_OWNER-}" = "$$" ] || return 0
  rm -rf "$PI_HARNESS_PY_WRAPDIR"
}

pi_harness_pin_python3

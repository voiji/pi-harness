#!/usr/bin/env bash
# Poll instead of sleeping a fixed margin. A fixed `sleep N` before "the
# process must have exited by now" has to be sized for the slowest machine
# it will ever run on -- which wastes N seconds every time and still flakes
# the day the machine is busier than N allowed for (a parallel sweep makes
# that day today). Polling returns the moment the thing happens and gives a
# slow machine a deadline far above anything a healthy run needs, while the
# assertion that follows is unchanged: it still reads the process's state
# with kill -0, and it still goes red if the process is alive at the deadline.
#
# The deadline must stay well under whatever OTHER bound would also end the
# process (e.g. a sidecar's HEARTBEAT_MAX), or a broken first bound would be
# masked by the second -- the caller picks both.

wait_until_dead() { # <pid> <max-seconds> -> 0 once the process is gone, 1 if still alive at the deadline
  local pid="$1" ticks=$(( $2 * 10 ))
  while [ "$ticks" -gt 0 ]; do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1; ticks=$((ticks-1))
  done
  kill -0 "$pid" 2>/dev/null && return 1
  return 0
}

wait_until_grows() { # <command-printing-a-number> <above> <max-seconds> -> 0 once the number exceeds <above>, 1 at the deadline
  local cmd="$1" above="$2" ticks=$(( $3 * 10 )) v
  while [ "$ticks" -gt 0 ]; do
    v="$(eval "$cmd")"; [ "$v" -gt "$above" ] 2>/dev/null && return 0
    sleep 0.1; ticks=$((ticks-1))
  done
  v="$(eval "$cmd")"; [ "$v" -gt "$above" ] 2>/dev/null
}

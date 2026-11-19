#!/usr/bin/env bash
# The lease is the kit's job, not the builder's.
#
# The lease TTL is 300s (spec fact 24) and a builder is a language model: it
# would refresh only when it chose to run the command, and it will not do so
# during a ten-minute test run. A 300s TTL against a silent step that long
# means LOST fires on healthy work -- which is the pdfleap incident (six
# lanes, load 72.89, a 600s watchdog killing five of six agents) wearing a
# different costume.
#
# bin/dispatch only PRINTS spawn arguments -- the hub performs the spawn --
# so there is no builder process the kit can attach to, and "tied to the
# process lifetime" is not implementable. This is therefore a hub-driven
# timer BOUNDED BY STATE: it exits when the issue leaves in_progress (closed,
# unclaimed or deferred, by anyone), or at HEARTBEAT_MAX. Both bounds matter
# -- without the first, an orphaned sidecar keeps a dead builder's lease
# alive and LOST can never fire.
HEARTBEAT_INTERVAL_DEFAULT=120     # comfortably inside the measured 300s TTL
HEARTBEAT_MAX_DEFAULT=3600

HEARTBEAT_INTERVAL="${PI_HARNESS_HEARTBEAT_INTERVAL:-$HEARTBEAT_INTERVAL_DEFAULT}"
HEARTBEAT_MAX="${PI_HARNESS_HEARTBEAT_MAX:-$HEARTBEAT_MAX_DEFAULT}"

# Runtime state, not repo state: pidfiles live under TMPDIR so a lane leaves
# no dirt in the checkout and nothing has to be gitignored.
heartbeat_run_dir() {
  printf '%s\n' "${PI_HARNESS_RUN_DIR:-${TMPDIR:-/tmp}/pi-harness-run-$(id -u)}"
}
heartbeat_pidfile() { printf '%s/%s.pid\n' "$(heartbeat_run_dir)" "${1-}"; }

#!/usr/bin/env bash
# Run INDEPENDENT sections of one suite concurrently, then merge them back
# into the suite's own verdict. Source after test/lib/assert.sh.
#
# A section is a plain `( ... ) &` block at the call site. Nothing is
# rewritten: the section's code is the same code, in the same order, it was
# when it ran inline -- it just runs in a forked subshell, so it must not
# depend on a variable an EARLIER SECTION set (the parent's state up to the
# fork is inherited; nothing flows back). A suite may only use this where its
# sections work in their own fixture (their own bd rig, their own files).
#
#   sect_init                      once, before the first section
#   ( sect_open
#     ...assertions...
#     sect_close NAME ) > "$SECT_DIR/NAME.out" 2>&1 &
#   sect_join NAME [NAME...]       in the parent, in the order the sections'
#                                  output should appear
#
# What sect_join guarantees (this is the whole of the "nothing is lost"
# contract): it waits for every section, prints each one's output in the
# order named -- never completion order -- and adds each section's pass /
# fail / skip counts to the parent's, so the suite's final `N of M passed`
# has the same denominator as the inline version. A section that dies before
# sect_close (an unbound variable under `set -u`, a killed process, a syntax
# error) leaves no count file; sect_join then counts it as ONE FAILURE and
# still prints whatever it had written, so a dying section is red, never
# silently absent from the denominator.

sect_init() { SECT_DIR="$(mktemp -d)"; }

# First line inside the section subshell: it counts only its own assertions.
sect_open() { ASSERT_PASS=0; ASSERT_FAIL=0; ASSERT_SKIP=0; }

# Last line inside the section subshell.
sect_close() { # <name>
  printf '%s %s %s\n' "$ASSERT_PASS" "$ASSERT_FAIL" "$ASSERT_SKIP" > "$SECT_DIR/$1.counts.tmp" \
    && mv "$SECT_DIR/$1.counts.tmp" "$SECT_DIR/$1.counts"
}

sect_join() { # <name>...
  local n p f s
  wait
  for n in "$@"; do
    [ -f "$SECT_DIR/$n.out" ] && cat "$SECT_DIR/$n.out"
    if [ -f "$SECT_DIR/$n.counts" ]; then
      read -r p f s < "$SECT_DIR/$n.counts"
      ASSERT_PASS=$((ASSERT_PASS+p)); ASSERT_FAIL=$((ASSERT_FAIL+f)); ASSERT_SKIP=$((ASSERT_SKIP+s))
    else
      ASSERT_FAIL=$((ASSERT_FAIL+1))
      printf '  FAIL section "%s" died before finishing (no assertion counts were reported)\n' "$n"
    fi
  done
  rm -rf "$SECT_DIR"
}

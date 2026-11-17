#!/usr/bin/env bash
# Item 8: finds $HOME uses in lib/*.sh and bin/* that are not already
# guarded by the house-style ${HOME-} spelling. Lives here (not inlined
# in test/unit/accounts.test.sh) so "what counts as unguarded" is one
# fact, one place -- see test/unit/accounts.test.sh for the finding
# history (rounds 1-4) that grew this lint one accident at a time.
#
# Widened to also catch the braced ${HOME} form, which the original
# bare-$HOME-only pattern let straight through: a planted
# FOO="${HOME}/x" passed 11 of 11 green before this fix. Still just ONE
# general exception (comment-only lines) plus the ${HOME-} exclusion --
# no per-line exception list, by design (see the finding-10 note in
# accounts.test.sh: a per-line/per-spelling exception is exactly what
# let the previous three rounds of unguarded $HOME each slip past this
# suite and get caught only by a human in review).
pi_harness_lint_unguarded_home() { # <root> -> "file:line:content" per unguarded use, nothing if clean
  local root="${1:?pi_harness_lint_unguarded_home: root required}" f hit
  for f in "$root"/lib/*.sh "$root"/bin/*; do
    [ -f "$f" ] || continue
    hit="$(sed -E 's/\$\{HOME-\}//g' "$f" | grep -nE '\$\{?HOME\b' | grep -vE '^[0-9]+:[[:space:]]*#' || true)"
    [ -z "$hit" ] && continue
    while IFS= read -r line; do
      printf '%s:%s\n' "$f" "$line"
    done <<< "$hit"
  done
}

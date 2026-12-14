#!/usr/bin/env bash
# The core set takes pi-claude-bridge from the owner's fork (pispec.SAME_PACKAGE):
# 0.13.3 plus PR #316 (CLAUDE_CONFIG_DIR per request) and PR #317
# (provider.disableAllHooks). This check goes red when the newest npm release has
# both, so the fork is no longer needed: then put npm:pi-claude-bridge@<that version>
# back into policy/pi-packages.core.json and drop the SAME_PACKAGE row.
#
# It needs the network, so test/smoke.sh does not run it. Run it by hand, or from a
# scheduled job. Exit 0: the fork is still needed. Exit 1: switch back. Exit 2: it
# could not tell (no network, npm missing).
set -uo pipefail
command -v npm >/dev/null 2>&1 || { echo "bridge-fork: npm is missing" >&2; exit 2; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

ver="$(npm view pi-claude-bridge version 2>/dev/null)" || { echo "bridge-fork: npm view failed" >&2; exit 2; }
(cd "$TMP" && npm pack -q "pi-claude-bridge@$ver" >/dev/null 2>&1) || { echo "bridge-fork: npm pack failed" >&2; exit 2; }
tar -xzf "$TMP"/pi-claude-bridge-*.tgz -C "$TMP" || exit 2

# Each change leaves a name in the published source: #316 the ccConfigDir function,
# #317 the disableAllHooks setting that reaches Claude Code.
have316=no; have317=no
grep -rqs 'export function ccConfigDir' "$TMP/package/src" && have316=yes
grep -rqs 'disableAllHooks' "$TMP/package/src" && have317=yes
echo "pi-claude-bridge $ver on npm: #316 $have316, #317 $have317"
if [ "$have316" = yes ] && [ "$have317" = yes ]; then
  echo "bridge-fork: npm has both; switch policy/pi-packages.core.json back to npm:pi-claude-bridge@$ver"
  exit 1
fi
echo "bridge-fork: the fork is still needed"

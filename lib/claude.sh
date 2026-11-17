#!/usr/bin/env bash
# The single source of "how this kit runs the real claude". The shim execs
# it for pi; acct_json (lib/accounts.sh) asks it `auth status` for the
# login gate and for pi-acct status. Review finding 1: the probe used to
# run a bare `claude` with the caller's whole environment, so it could
# reach the shim itself, or see a token the shim strips, and answer for a
# login the shim never uses. Both callers now share these two functions.

claude_real_bin() { # -> path of the real claude, or rc 1 if none
  # PI_HARNESS_CLAUDE_BIN wins outright. Otherwise take the first claude on
  # PATH that is not this kit's shim. `-ef` compares resolved device+inode
  # (following symlinks on both sides), so it recognizes the shim when it
  # is reached through a symlink (a PATH entry literally named `claude`) or
  # a relative path, where a name comparison would not.
  #
  # Inside a function, BASH_SOURCE[0] names the file that DEFINES the
  # function (this lib file), never the script that called it, so the
  # shim's path is derived from this file's own location. Both callers
  # source this file through a path that already resolved symlinks.
  local shim cand
  shim="$(dirname "${BASH_SOURCE[0]}")/../bin/claude-for-pi"
  if [ -n "${PI_HARNESS_CLAUDE_BIN:-}" ]; then
    [ -x "$PI_HARNESS_CLAUDE_BIN" ] || return 1
    printf '%s\n' "$PI_HARNESS_CLAUDE_BIN"; return 0
  fi
  while IFS= read -r cand; do
    [ -x "$cand" ] || continue
    [ "$cand" -ef "$shim" ] && continue
    printf '%s\n' "$cand"; return 0
  done < <(type -ap claude)
  return 1
}

claude_child_env() { # <config dir> -> sets the global array CLAUDE_ENVARGS
  # Allowlist, not denylist. Built from empty so variables nobody has
  # thought of yet are dropped by construction. Review finding #5.
  local dir="${1-}" v k
  local allow=(HOME PATH TERM TMPDIR USER SHELL LANG)
  CLAUDE_ENVARGS=()
  for v in "${allow[@]}"; do
    [ -n "${!v:-}" ] && CLAUDE_ENVARGS+=("$v=${!v}")
  done
  # Review finding 4: walk the NAMES of exported variables (`compgen -e`),
  # never the text of `env`. A multi-line value split on newlines used to
  # yield a "name" that is not set, and `${!k}` then aborted the shim under
  # set -u. `compgen -e` still lists names that are not valid identifiers
  # (e.g. MCP_A-B, measured on bash 3.2). bash 3.2 reads them through
  # ${!k}, but later bash versions reject them as invalid names, so the
  # regex drops them to keep one behavior on every bash.
  while IFS= read -r k; do
    [[ "$k" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    case "$k" in
      # Credential and billing-routing overrides match a trusted prefix
      # (CLAUDE_*/ANTHROPIC_*) but must never cross: each one can bill or
      # authenticate against something other than the account in
      # CLAUDE_CONFIG_DIR. This is still an allowlist (anything outside
      # the prefixes below is dropped by construction); these families
      # are the bounded exception inside two trusted prefixes.
      #   *_API_KEY, *_API_KEY_*    API-key billing (ANTHROPIC_API_KEY,
      #     ANTHROPIC_FOUNDRY_API_KEY, CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR)
      #   *_OAUTH_*, *_AUTH_TOKEN   another login (CLAUDE_CODE_OAUTH_TOKEN,
      #     CLAUDE_CODE_OAUTH_REFRESH_TOKEN, ANTHROPIC_AUTH_TOKEN)
      #   *_FILE_DESCRIPTOR         a credential passed through an fd
      #   *_TOKEN, *_TOKEN_FILE       any other bearer or session token
      #     (CLAUDE_CODE_GATEWAY_TOKEN, ANTHROPIC_IDENTITY_TOKEN_FILE, ...)
      #   *_CLIENT_KEY, *_CLIENT_KEY_*  a client certificate key
      #   *_BASE_URL, *_PROXY_URL, *_CUSTOM_HEADERS  redirect or tamper
      #     with traffic (ANTHROPIC_BASE_URL, CLAUDE_CODE_PROXY_URL, ...)
      #   CLAUDE_CODE_USE_<provider>, CLAUDE_CODE_SKIP_*_AUTH  switch the
      #     cloud provider away from the subscription this kit bills against
      # Review finding 7: an exact list of eight names let the rest of each
      # family through. The families come from the names the installed
      # claude binary reads (audited with `strings`), not from a guess.
      # The suffixes are anchored on purpose: a loose *TOKEN* match would
      # also drop MAX_MCP_OUTPUT_TOKENS and CLAUDE_CODE_MAX_OUTPUT_TOKENS,
      # and a blanket CLAUDE_CODE_USE_* would drop feature flags such as
      # CLAUDE_CODE_USE_POWERSHELL_TOOL. test/unit/shim.test.sh keeps all
      # three as positive controls.
      CLAUDE_*API_KEY|CLAUDE_*API_KEY_*|ANTHROPIC_*API_KEY|ANTHROPIC_*API_KEY_*| \
      CLAUDE_*_OAUTH_*|ANTHROPIC_*_OAUTH_*|CLAUDE_*_TOKEN|ANTHROPIC_*_TOKEN| \
      CLAUDE_*_TOKEN_FILE|ANTHROPIC_*_TOKEN_FILE| \
      CLAUDE_*_FILE_DESCRIPTOR|ANTHROPIC_*_FILE_DESCRIPTOR| \
      CLAUDE_*_CLIENT_KEY|CLAUDE_*_CLIENT_KEY_*| \
      CLAUDE_*_BASE_URL|ANTHROPIC_*BASE_URL|CLAUDE_*_PROXY_URL|ANTHROPIC_*CUSTOM_HEADERS| \
      CLAUDE_CODE_USE_BEDROCK|CLAUDE_CODE_USE_VERTEX|CLAUDE_CODE_USE_FOUNDRY| \
      CLAUDE_CODE_USE_MANTLE|CLAUDE_CODE_USE_GATEWAY|CLAUDE_CODE_USE_ANTHROPIC_*| \
      CLAUDE_CODE_SKIP_*_AUTH) ;;
      # Everything else matching CLAUDE_*/ANTHROPIC_*/DISABLE_*/MAX_MCP_*/
      # MCP_* -- e.g. CLAUDE_AGENT_SDK_CLIENT_APP, CLAUDE_CODE_ENTRYPOINT,
      # DISABLE_AUTO_COMPACT, MAX_MCP_OUTPUT_TOKENS -- is configuration the
      # child needs and must still pass through.
      LC_*|CLAUDE_*|ANTHROPIC_*|DISABLE_*|MAX_MCP_*|MCP_*) CLAUDE_ENVARGS+=("$k=${!k}") ;;
    esac
  done < <(compgen -e)
  # CLAUDE_CONFIG_DIR is always set here, from the resolved account, never
  # from whatever was inherited above -- so CLAUDE_ENVARGS always gains at
  # least this one entry and is never empty when a caller expands it.
  # That matters on bash 3.2: "${arr[@]}" on a truly empty array errors
  # under `set -u` on this version ("unbound variable"), so the guarantee
  # has to hold by construction, not by an extra runtime check.
  CLAUDE_ENVARGS+=("CLAUDE_CONFIG_DIR=$dir")
}

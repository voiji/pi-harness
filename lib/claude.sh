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
      # This is a bounded, NAMED exception list, not a denylist in disguise:
      # the allowlist below still rejects every variable it doesn't
      # recognize, by construction (build-from-empty). These eight names
      # happen to match an allowed prefix (CLAUDE_*/ANTHROPIC_*) but are
      # specific credential or billing-routing overrides, so they must
      # never cross even though their prefix is otherwise trusted:
      #   CLAUDE_CODE_OAUTH_TOKEN                  overrides the config-dir
      #     login; can bill an account no tier selected.
      #   ANTHROPIC_API_KEY, ANTHROPIC_AUTH_TOKEN  move traffic from
      #     subscription billing to API-key billing outright.
      #   ANTHROPIC_BASE_URL, ANTHROPIC_CUSTOM_HEADERS  redirect or tamper
      #     with subscription traffic the same way the proxy vars do.
      #   CLAUDE_CODE_USE_BEDROCK, CLAUDE_CODE_USE_VERTEX,
      #     CLAUDE_CODE_USE_FOUNDRY  switch the cloud provider entirely,
      #     away from the subscription this kit exists to bill against.
      # Everything else matching CLAUDE_*/ANTHROPIC_*/DISABLE_*/MAX_MCP_*/
      # MCP_* below -- e.g. CLAUDE_AGENT_SDK_CLIENT_APP, CLAUDE_CODE_ENTRYPOINT,
      # DISABLE_AUTO_COMPACT, MAX_MCP_OUTPUT_TOKENS -- is legitimate
      # configuration the child needs and must still pass through.
      CLAUDE_CODE_OAUTH_TOKEN|ANTHROPIC_BASE_URL|ANTHROPIC_CUSTOM_HEADERS| \
      ANTHROPIC_API_KEY|ANTHROPIC_AUTH_TOKEN|CLAUDE_CODE_USE_BEDROCK| \
      CLAUDE_CODE_USE_VERTEX|CLAUDE_CODE_USE_FOUNDRY) ;;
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

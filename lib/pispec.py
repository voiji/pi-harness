"""The one parser for pi package specs in policy/pi-packages.json.

install.sh, bin/pi-setup, lib/packages.sh, lib/admission.sh and lib/pisetup.py import it, so they
cannot disagree on what a package's name or pinned version is.

Two kinds of source are understood: npm:<name>@<version> and git:<host>/<path>@<ref>.
"""

# A git source that is another build of an npm package. pi-setup treats the two as one
# package: a user who already has the npm one keeps it. The fork is pi-claude-bridge 0.13.3
# with PRs #316 and #317; drop this row and go back to npm when a bridge release has both
# (test/online/bridge-fork.sh says when).
SAME_PACKAGE = {"git:github.com/voiji/pi-claude-bridge": "npm:pi-claude-bridge"}


def source(entry):
    """A manifest or settings.json entry is a string or an object with "source"."""
    return entry["source"] if isinstance(entry, dict) else entry


def _git(src):
    """git:github.com/o/r@ref -> ("github.com/o/r", "ref"). No ref -> (path, None)."""
    path, _, ref = src[4:].partition("@")
    return path, (ref or None)


def split(src):
    """npm:@scope/pkg@1.2.3 -> ("@scope/pkg", "1.2.3"). No version -> (name, None).
    git:github.com/o/repo@ref -> ("repo", "ref"). Another source -> (src, None)."""
    if isinstance(src, str) and src.startswith("git:"):
        path, ref = _git(src)
        return path.rsplit("/", 1)[-1], ref
    if not isinstance(src, str) or not src.startswith("npm:"):
        return src, None
    spec = src[4:]
    at = spec.find("@", 1)  # skip the scope's leading "@"
    return (spec, None) if at < 0 else (spec[:at], spec[at + 1:])


def key(entry):
    """The identity of a package across versions, refs and filters: npm:@scope/pkg, or
    git:<host>/<path> (pi also identifies a git package without its ref)."""
    src = source(entry)
    if isinstance(src, str) and src.startswith("git:"):
        k = "git:" + _git(src)[0]
        return SAME_PACKAGE.get(k, k)
    name, _ = split(src)
    return "npm:" + name if isinstance(src, str) and src.startswith("npm:") else src


def install_dir(src):
    """Where pi puts the package, relative to the agent dir; None if pi does not copy it."""
    if isinstance(src, str) and src.startswith("git:"):
        return "git/" + _git(src)[0]
    if isinstance(src, str) and src.startswith("npm:"):
        return "npm/node_modules/" + split(src)[0]
    return None

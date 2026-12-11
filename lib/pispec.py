"""The one parser for pi package specs in policy/pi-packages.json.

install.sh, lib/packages.sh, lib/admission.sh and lib/pisetup.py import it, so they
cannot disagree on what a package's name or pinned version is.
"""


def source(entry):
    """A manifest or settings.json entry is a string or an object with "source"."""
    return entry["source"] if isinstance(entry, dict) else entry


def split(src):
    """npm:@scope/pkg@1.2.3 -> ("@scope/pkg", "1.2.3"). No version -> (name, None).
    A source that is not npm -> (src, None)."""
    if not isinstance(src, str) or not src.startswith("npm:"):
        return src, None
    spec = src[4:]
    at = spec.find("@", 1)  # skip the scope's leading "@"
    return (spec, None) if at < 0 else (spec[:at], spec[at + 1:])


def key(entry):
    """The identity of a package across versions and filters: npm:@scope/pkg."""
    src = source(entry)
    name, _ = split(src)
    return "npm:" + name if isinstance(src, str) and src.startswith("npm:") else src

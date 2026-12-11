"""Add-only setup of a pi package set into a pi agent dir, with a record and an undo.

    pisetup.py apply <manifest.json> <agent dir> [--dry-run]
    pisetup.py undo <agent dir> [--dry-run]

apply adds to <agent dir>/settings.json what the manifest lists and the file does not have:
  - a package whose name has no entry yet (pispec.key). An entry for the same package with
    another version or filter is the user's choice: it stays, and the run says so.
  - a key under the manifest's "settings" that has no value yet. defaultProvider and
    defaultModel are one choice: when either is set, neither is written.
Each addition goes into <agent dir>/pi-harness-setup.json. A second run adds to the record.

undo removes each recorded item that still has the recorded value, and leaves an item the
user changed since (it says which). It deletes settings.json only when apply created it and
nothing else is left in it. Then it deletes the record.

Exit codes: 0 done (or nothing to do), 1 an input file cannot be used (nothing was written).
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pispec  # noqa: E402

RECORD = "pi-harness-setup.json"
PAIRS = [("defaultProvider", "defaultModel")]


def fail(msg):
    print(f"pi-setup: {msg} Nothing was changed.", file=sys.stderr)
    sys.exit(1)


def load_object(path, what):
    if not os.path.exists(path):
        return None
    try:
        with open(path) as f:
            data = json.load(f)
    except Exception as e:
        fail(f"{path} is not valid JSON ({e}); fix or move it, then re-run.")
    if not isinstance(data, dict):
        fail(f"{path} is valid JSON but not an object ({what}); fix or move it, then re-run.")
    return data


def write_json(path, data):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(tmp, path)


def label(entry):
    src = pispec.source(entry)
    return src + (" (filtered)" if isinstance(entry, dict) else "")


def apply(manifest_path, agent, dry):
    manifest = load_object(manifest_path, "a package manifest")
    if manifest is None:
        fail(f"{manifest_path} does not exist.")
    settings_path = os.path.join(agent, "settings.json")
    record_path = os.path.join(agent, RECORD)
    cfg = load_object(settings_path, "pi settings")
    record = load_object(record_path, "the setup record") or {"version": 1, "items": []}
    created = cfg is None
    cfg = {} if created else cfg
    if created:
        record["settingsCreated"] = True

    packages = cfg.get("packages", [])
    if not isinstance(packages, list):
        fail(f"{settings_path} has a \"packages\" value that is not a list; fix it, then re-run.")
    if "packages" not in cfg and not record.get("packagesKeyCreated"):
        record["packagesKeyCreated"] = True

    added, kept, same = [], [], []
    for want in manifest.get("packages", []):
        mine = [e for e in packages if pispec.key(e) == pispec.key(want)]
        if not mine:
            packages.append(want)
            record["items"].append({"kind": "package", "value": want})
            added.append(f"added package {label(want)}")
        elif want in mine:
            same.append(pispec.key(want))
        else:
            kept.append(f"kept your {label(mine[0])}; this set pins {label(want)}")
    cfg["packages"] = packages

    wanted = {k: v for k, v in manifest.get("settings", {}).items() if not k.startswith("_")}
    had = set(cfg)  # the user's keys before this run: a pair is skipped on those only
    for k, v in wanted.items():
        pair = next((p for p in PAIRS if k in p), (k,))
        if any(x in had for x in pair):
            if k == pair[0] or len(pair) == 1:
                kept.append(f"kept your {'/'.join(str(cfg.get(x)) for x in pair if x in cfg)} for {'/'.join(pair)}")
            continue
        cfg[k] = v
        record["items"].append({"kind": "setting", "key": k, "value": v})
        added.append(f"set {k} = {json.dumps(v)}")

    for line in added + kept:
        print(line)
    if same:
        print(f"already there: {', '.join(same)}")
    if not added:
        print("nothing to add")
        return 0
    if dry:
        print("dry run: nothing written")
        return 0
    os.makedirs(agent, exist_ok=True)
    write_json(settings_path, cfg)
    write_json(record_path, record)
    print(f"recorded in {record_path}; undo with: pi-setup undo")
    return 0


def undo(agent, dry):
    settings_path = os.path.join(agent, "settings.json")
    record_path = os.path.join(agent, RECORD)
    record = load_object(record_path, "the setup record")
    if record is None:
        print("nothing to undo: no setup record")
        return 0
    cfg = load_object(settings_path, "pi settings")
    if cfg is None:
        print("settings.json is gone; removing the record")
        if not dry:
            os.remove(record_path)
        return 0

    packages = cfg.get("packages", [])
    for item in record.get("items", []):
        if item.get("kind") == "package":
            v = item["value"]
            if isinstance(packages, list) and v in packages:
                packages.remove(v)
                print(f"removed package {label(v)}")
            else:
                print(f"left package {pispec.key(v)}: it is gone or you changed it")
        elif item.get("kind") == "setting":
            k = item["key"]
            if k in cfg and cfg[k] == item["value"]:
                del cfg[k]
                print(f"removed {k}")
            else:
                print(f"left {k}: it is gone or you changed it")
    if isinstance(packages, list) and not packages and record.get("packagesKeyCreated"):
        cfg.pop("packages", None)

    if dry:
        print("dry run: nothing written")
        return 0
    if record.get("settingsCreated") and not cfg:
        os.remove(settings_path)
        print("removed settings.json (setup created it)")
    else:
        write_json(settings_path, cfg)
    os.remove(record_path)
    print(f"pi keeps the downloaded package files under {os.path.join(agent, 'npm')}; they no longer load")
    return 0


def main(argv):
    dry = "--dry-run" in argv
    args = [a for a in argv if a != "--dry-run"]
    if len(args) == 3 and args[0] == "apply":
        return apply(args[1], args[2], dry)
    if len(args) == 2 and args[0] == "undo":
        return undo(args[1], dry)
    print(__doc__.split("\n\n")[1], file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

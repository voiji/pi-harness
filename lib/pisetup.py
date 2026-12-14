"""Add-only setup of a pi package set into a pi agent dir, with a record and an undo.

    pisetup.py apply <manifest.json> <agent dir> [--dry-run]
    pisetup.py add <goodies.json> <pins.json> <agent dir> <goodie or profile>... [--dry-run]
    pisetup.py list <goodies.json> <pins.json> <agent dir>
    pisetup.py undo <agent dir> [--dry-run]

apply adds to <agent dir>/settings.json what the manifest lists and the file does not have:
  - a package whose name has no entry yet (pispec.key). An entry for the same package with
    another version or filter is the user's choice: it stays, and the run says so.
  - a key under the manifest's "settings" that has no value yet. defaultProvider and
    defaultModel are one choice: when either is set, neither is written.
  - under the manifest's "files", a dotted key ("provider.disableAllHooks") in another JSON
    file of the agent dir (claude-bridge.json) that has no value yet.
Each addition goes into <agent dir>/pi-harness-setup.json. A second run adds to the record.

undo removes each recorded item that still has the recorded value, and leaves an item the
user changed since (it says which). It deletes settings.json only when apply created it and
nothing else is left in it. Then it deletes the record.

add takes goodies (policy/goodies.json): each names packages, and the pinned entry of each
comes from <pins.json> (policy/pi-packages.json), so a pin lives in one place. It then adds
them exactly as apply does, into the same record. A goodie may also name "kit" parts: files
of this kit's own extensions/. They load from one settings.json entry, the kit checkout as a
local package ({"source": <kit dir>, "extensions": [...]}), and each part is recorded on its
own, so undo takes out only the parts setup added. A part that install.sh already links into
<agent dir>/extensions is skipped: pi would load it twice.

Exit codes: 0 done (or nothing to do), 1 an input file or a goodie name cannot be used
(nothing was written).
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pispec  # noqa: E402

RECORD = "pi-harness-setup.json"
PROG = "pi-setup"  # the command named in error messages; install.sh sets "install"
PAIRS = [("defaultProvider", "defaultModel")]


def fail(msg):
    print(f"{PROG}: {msg} Nothing was changed.", file=sys.stderr)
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


def load_manifest(path, what):
    data = load_object(path, what)
    if data is None:
        fail(f"{path} does not exist.")
    return data


def apply(manifest_path, agent, dry):
    return apply_manifest(load_manifest(manifest_path, "a package manifest"), agent, dry)


def goodie_set(goodies, names):
    """Goodie and profile names -> goodie names, in order, without repeats."""
    known, profiles, out = goodies.get("goodies", {}), goodies.get("profiles", {}), []
    for n in names:
        if n in profiles:
            expanded = profiles[n]
        elif n in known:
            expanded = [n]
        else:
            fail(f"no goodie or profile named {n!r} (see: pi-setup list).")
        out += [g for g in expanded if g not in out]
    return out


def pinned(pins, pkg):
    """The owner set's entry for an npm package name (pin and filter included)."""
    hits = [e for e in pins.get("packages", []) if pispec.key(e) == "npm:" + pkg]
    if len(hits) != 1:
        fail(f"{pkg} has {len(hits)} entries in the pinned set, not one.")
    return hits[0]


def kit_root(goodies_path):
    """The kit checkout: policy/goodies.json sits one level below it."""
    return os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(goodies_path)), ".."))


def linked_by_install(agent, part):
    """install.sh links extensions/<x>.ts as <agent>/extensions/pi-harness-<x>.ts."""
    return os.path.lexists(os.path.join(agent, "extensions", "pi-harness-" + os.path.basename(part)))


def kit_entry(packages, root):
    return next((e for e in packages if pispec.key(e) == pispec.key(root)), None)


def add(goodies_path, pins_path, agent, names, dry):
    goodies = load_manifest(goodies_path, "the goodies list")
    pins = load_manifest(pins_path, "the pinned package set")
    chosen = goodie_set(goodies, names)
    if not chosen:
        fail("name at least one goodie (see: pi-setup list).")
    manifest = {"packages": []}
    for g in chosen:
        spec = goodies["goodies"][g]
        manifest["packages"] += [pinned(pins, p) for p in spec.get("packages", [])]
        for part in spec.get("kit", []):
            if linked_by_install(agent, part):
                print(f"skipped {part} ({g}): install.sh already loads it from {os.path.join(agent, 'extensions')}")
            elif part not in manifest.setdefault("kit", []):
                manifest["kit"].append(part)
        if spec.get("trial") != "bridge":
            print(f"note: {g} is not trialed on pi-claude-bridge yet (trial: {spec.get('trial')})")
    if manifest.get("kit"):
        manifest["kitRoot"] = kit_root(goodies_path)
    return apply_manifest(manifest, agent, dry)


def list_goodies(goodies_path, pins_path, agent):
    goodies = load_manifest(goodies_path, "the goodies list")
    pins = load_manifest(pins_path, "the pinned package set")
    cfg = load_object(os.path.join(agent, "settings.json"), "pi settings") or {}
    have = {pispec.key(e) for e in cfg.get("packages", []) if isinstance(cfg.get("packages"), list)}
    for g, spec in goodies.get("goodies", {}).items():
        keys = [pispec.key(pinned(pins, p)) for p in spec.get("packages", [])]
        entry = kit_entry(cfg.get("packages", []) if isinstance(cfg.get("packages"), list) else [], kit_root(goodies_path))
        kit_in = all(linked_by_install(agent, part) or (entry is not None and (
            not isinstance(entry, dict) or part in entry.get("extensions", [part]))) for part in spec.get("kit", []))
        mark = "added" if all(k in have for k in keys) and kit_in else "-"
        trial = "" if spec.get("trial") == "bridge" else "  (not trialed on the bridge)"
        print(f"{g:<14} {mark:<6} {spec.get('about', '')}{trial}")
    for name, members in goodies.get("profiles", {}).items():
        print(f"profile {name}: {' '.join(members)}")
    return 0


def fill_files(manifest, agent, added, kept):
    """Fill the dotted keys under manifest["files"] that each agent-dir JSON file lacks.

    Returns ({file name: new content} for the files to write, the record items). Appends
    one line per change to `added` and per different user value to `kept`. Writes nothing.
    """
    file_writes, items = {}, []
    for fname, keys in manifest.get("files", {}).items():
        if fname.startswith("_"):
            continue
        fpath = os.path.join(agent, fname)
        data = load_object(fpath, fname)
        fcreated = data is None
        data = {} if fcreated else data
        for dotted, v in keys.items():
            node, parts, made = data, dotted.split("."), []
            for i, part in enumerate(parts[:-1]):
                if part not in node:
                    node[part] = {}
                    made.append(".".join(parts[: i + 1]))
                if not isinstance(node[part], dict):
                    fail(f"{fpath} has a {'.'.join(parts[: i + 1])} value that is not an object; fix it, then re-run.")
                node = node[part]
            if parts[-1] in node:
                if node[parts[-1]] != v:
                    kept.append(f"kept your {fname} {dotted} = {json.dumps(node[parts[-1]])}")
                continue
            node[parts[-1]] = v
            items.append({"kind": "file-key", "file": fname, "key": dotted, "value": v,
                          "createdParents": made, "fileCreated": fcreated and fname not in file_writes})
            added.append(f"set {dotted} = {json.dumps(v)} in {fname}")
            file_writes[fname] = data
    return file_writes, items


def apply_manifest(manifest, agent, dry):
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
    if manifest.get("kit"):
        root, entry = manifest["kitRoot"], kit_entry(packages, manifest["kitRoot"])
        if entry is None:
            entry = {"source": root, "extensions": []}
            packages.append(entry)
            record["items"].append({"kind": "kit-entry", "source": root})
        if not isinstance(entry, dict) or "extensions" not in entry:
            kept.append(f"kept your {label(entry)}: it loads every kit extension its package.json lists")
        else:
            for part in manifest["kit"]:
                if part in entry["extensions"]:
                    same.append(part)
                    continue
                entry["extensions"].append(part)
                record["items"].append({"kind": "kit-extension", "source": root, "value": part})
                added.append(f"added kit extension {part} (from {root})")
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

    file_writes, items = fill_files(manifest, agent, added, kept)
    record["items"].extend(items)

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
    for fname, data in file_writes.items():
        write_json(os.path.join(agent, fname), data)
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
        elif item.get("kind") == "kit-extension":
            entry = kit_entry(packages if isinstance(packages, list) else [], item["source"])
            if isinstance(entry, dict) and item["value"] in entry.get("extensions", []):
                entry["extensions"].remove(item["value"])
                print(f"removed kit extension {item['value']}")
            else:
                print(f"left kit extension {item['value']}: it is gone or you changed it")
        elif item.get("kind") == "setting":
            k = item["key"]
            if k in cfg and cfg[k] == item["value"]:
                del cfg[k]
                print(f"removed {k}")
            else:
                print(f"left {k}: it is gone or you changed it")
    for item in record.get("items", []):
        if item.get("kind") == "kit-entry" and isinstance(packages, list):
            entry = kit_entry(packages, item["source"])
            if isinstance(entry, dict) and not entry.get("extensions"):
                packages.remove(entry)
                print(f"removed the kit package entry ({item['source']})")
    files = {}
    for item in record.get("items", []):
        if item.get("kind") != "file-key":
            continue
        fname, parts = item["file"], item["key"].split(".")
        if fname not in files:
            files[fname] = [load_object(os.path.join(agent, fname), fname), False]
        data = files[fname][0]
        node = data
        for part in parts[:-1]:
            node = node.get(part) if isinstance(node, dict) else None
        if isinstance(node, dict) and parts[-1] in node and node[parts[-1]] == item["value"]:
            del node[parts[-1]]
            print(f"removed {item['key']} from {fname}")
            # Parents this setup created go too, deepest first, while they are empty.
            for parent in reversed(item.get("createdParents", [])):
                ps, holder = parent.split("."), data
                for part in ps[:-1]:
                    holder = holder.get(part, {})
                if holder.get(ps[-1]) == {}:
                    del holder[ps[-1]]
        else:
            print(f"left {item['key']} in {fname}: it is gone or you changed it")
        files[fname][1] = files[fname][1] or item.get("fileCreated", False)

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
    for fname, (data, fcreated) in files.items():
        if data is None:
            continue
        if fcreated and not data:
            os.remove(os.path.join(agent, fname))
            print(f"removed {fname} (setup created it)")
        else:
            write_json(os.path.join(agent, fname), data)
    os.remove(record_path)
    print(f"pi keeps the downloaded package files under {os.path.join(agent, 'npm')}; they no longer load")
    return 0


def main(argv):
    dry = "--dry-run" in argv
    args = [a for a in argv if a != "--dry-run"]
    if len(args) == 3 and args[0] == "apply":
        return apply(args[1], args[2], dry)
    if len(args) >= 4 and args[0] == "add":
        return add(args[1], args[2], args[3], args[4:], dry)
    if len(args) == 4 and args[0] == "list":
        return list_goodies(args[1], args[2], args[3])
    if len(args) == 2 and args[0] == "undo":
        return undo(args[1], dry)
    print(__doc__.split("\n\n")[1], file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

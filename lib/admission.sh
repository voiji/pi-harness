#!/usr/bin/env bash
# The pi package admission scan (policy/ADMISSION.md). One function, so the
# real run and the fixture self-test in test/unit/admission.test.sh share one
# code path. Written for bash 3.2: no associative arrays, no mapfile.
#
#   admission_scan <manifest.json> <agent dir> <exceptions.tsv>
#
# Prints one tab-separated record per line:
#   SCANNED   <pkg>  <installed version>  <pinned version>
#   ABSENT    <pkg>  <expected dir>
#   HIT       <pkg>  <signal>  <file>:<line>   allowlisted hit
#   VIOLATION <pkg>  <signal>  <file>:<line>   hit with no allowlist row
#   STALE     <pkg>  <signal>  <reason>        allowlist row that matched nothing
#   UNRESOLVED <pkg> tool|command  <expression>
#   OWNER     tool|command  <name>  <pkg>
#
# Signals: system-prompt, system-prompt-options, set-active-tools, context-handler, pi-ai-complete,
# duplicate-tool:<name>, duplicate-command:<name>. The allowlist keys on
# (package, signal), never on a file or line, because src/ and dist/ copies
# of one call would otherwise need two rows.

# admission_manifest <manifest> -> "<name>\t<pin>\t<dir>\t<filter1>\t<filter2>..."
# <pin> is an npm version or a git ref; <dir> is where pi installs it, relative to the
# agent dir, or the absolute path of a local package (no pin).
admission_manifest() {
  python3 - "$1" "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[2]); from pispec import source, split, install_dir, is_local
for p in json.load(open(sys.argv[1]))["packages"]:
    src = source(p)
    rel = src.rstrip("/") if is_local(src) else install_dir(src)
    if rel is None:
        continue
    name, ver = split(src)
    ver = ver or ""
    filt = [] if isinstance(p, str) else p.get("extensions", [])
    print("\t".join([name, ver, rel] + filt))
PY
}

# admission_files <pkg dir> [filter...] -> the source files to scan, one per line.
# With a filter, pi loads only those leaf files, so the scan starts there and
# follows relative imports ("./x", "../x") until no new file turns up. A bare
# import of another package (for example @cc-mem/core) is not followed.
admission_files() {
  local dir="$1"; shift
  if [ "$#" -eq 0 ]; then
    # Run find from inside the package: the package itself sits under a
    # node_modules directory, so an absolute path would match the exclusion.
    (cd "$dir" && find . -type f \( -name '*.ts' -o -name '*.tsx' -o -name '*.mts' -o -name '*.cts' \
        -o -name '*.js' -o -name '*.mjs' -o -name '*.cjs' \) \
      -not -path '*/node_modules/*' -not -name '*.d.ts' -not -name '*.d.mts' \
      -not -path '*/test/*' -not -path '*/tests/*' -not -path '*/__tests__/*' \
      -not -name '*.test.*' -not -name '*.spec.*') | sed "s|^\\./|$dir/|" | sort
    return 0
  fi
  local todo="" seen="" f rel base cand c
  # The caller may split the filter on tabs. Restore the default here, or the
  # import list below stays one word and no import is followed.
  local IFS=' 	
'
  for f in "$@"; do todo="$todo$dir/$f
"; done
  while [ -n "$todo" ]; do
    f="${todo%%
*}"; todo="${todo#*
}"
    [ -f "$f" ] || continue
    case "
$seen" in *"
$f
"*) continue ;; esac
    seen="$seen$f
"
    base="$(dirname "$f")"
    for rel in $(perl -ne 'while(/(?:from|import)\s*\(?\s*["\x27](\.{1,2}\/[^"\x27]+)["\x27]/g){print "$1\n"}' "$f"); do
      cand=""
      # TypeScript ESM imports "./x.js" for the file x.ts, so try the .ts name too.
      for c in "$base/$rel" "$base/${rel%.js}.ts" "$base/${rel%.mjs}.mts" "$base/$rel.ts" "$base/$rel.js" \
               "$base/$rel/index.ts" "$base/$rel/index.js"; do
        [ -f "$c" ] && { cand="$c"; break; }
      done
      [ -n "$cand" ] && todo="$todo$(cd "$(dirname "$cand")" && pwd)/$(basename "$cand")
"
    done
  done
  printf '%s' "$seen" | sort
}

# admission_signals <file>... -> "<file>\t<signal>\t<line>" for signals 2-6.
admission_signals() {
  perl -0777 -ne '
    my $t = $_;
    my $f = $ARGV;
    sub ln { my ($s, $p) = @_; return 1 + (substr($s, 0, $p) =~ tr/\n//); }
    # A match on a line that starts a // or /* */ comment is prose: skip it.
    sub incomment { my ($s, $p) = @_; my $b = rindex($s, "\n", $p - 1) + 1;
      my $pre = substr($s, $b, $p - $b); return $pre =~ m{^\s*(?://|/\*|\*)}; }
    # 2. a returned systemPrompt, across lines: `return { systemPrompt: x }`,
    # `return { ...e, systemPrompt }` and the arrow form `=> ({ systemPrompt })`.
    while ($t =~ /(?:\breturn\s*|=>\s*\(\s*)\{[^{}]*?\bsystemPrompt\s*[:,}]/g) { next if incomment($t, $-[0]); print "$f\tsystem-prompt\t", ln($t, $-[0]), "\n" }
    # 6. a write to systemPromptOptions (customPrompt, sections), which changes the
    # system prompt without returning one: an assignment, a delete, or a local
    # bound to the options or their sections object (written through later).
    while ($t =~ /systemPromptOptions(?:\s*\??\.\s*[\w\$]+|\s*\[[^\]]*\])*\s*\+?=(?![=>])/g) { next if incomment($t, $-[0]); print "$f\tsystem-prompt-options\t", ln($t, $-[0]), "\n" }
    while ($t =~ /\bdelete\s+[\w\$.?\[\]]*systemPromptOptions/g) { next if incomment($t, $-[0]); print "$f\tsystem-prompt-options\t", ln($t, $-[0]), "\n" }
    while ($t =~ /(?<![=!<>])=\s*[\w\$.?]*\bsystemPromptOptions(?:\s*\??\.\s*sections)?\s*(?:;|\n|,)/g) { next if incomment($t, $-[0]); print "$f\tsystem-prompt-options\t", ln($t, $-[0]), "\n" }
    # 3. a call to setActiveTools; a `typeof x.setActiveTools` probe is not a call.
    while ($t =~ /\bsetActiveTools\s*(?:\?\.\s*)?\(/g) { next if incomment($t, $-[0]); print "$f\tset-active-tools\t", ln($t, $-[0]), "\n" }
    # 4. a context or context_with_system handler on pi.
    while ($t =~ /\.on\(\s*["\x27`](?:context|context_with_system)["\x27`]/g) { next if incomment($t, $-[0]); print "$f\tcontext-handler\t", ln($t, $-[0]), "\n" }
    # 5. a pi-ai complete or completeSimple call, in a file that imports pi-ai.
    if ($t =~ /(?:\bfrom\s*|\bimport\s*\(\s*|\brequire\s*\(\s*)["\x27][^"\x27]*pi-ai(?:\/[^"\x27]*)?["\x27]/) {
      # A method definition (`complete() {`, `complete(a: T): U {`) is not a call.
      while ($t =~ /(?<![\w\$])(?<!function )complete(?:Simple)?\s*\((?![^()]*\)\s*(?::[^{};=()]*)?\{)/g) { next if incomment($t, $-[0]); print "$f\tpi-ai-complete\t", ln($t, $-[0]), "\n" }
    }
  ' "$@"
}

# admission_owners <file>... -> "tool|command\t<name>" or "unresolved-tool|unresolved-command\t<expr>".
# A name given as a constant is looked up once in the same package's files.
admission_owners() {
  perl -0777 -e '
    my $all = ""; my @texts;
    for my $f (@ARGV) { open(my $h, "<", $f) or next; local $/; my $x = <$h>; push @texts, $x; $all .= $x . "\n"; }
    my %out;
    sub resolve {
      my ($expr) = @_;
      my ($last) = $expr =~ /([A-Za-z_\$][\w\$]*)$/;
      return undef unless defined $last;
      return $1 if $all =~ /\b\Q$last\E\s*[:=]\s*["\x27`]([\w.:\/-]+)["\x27`]/;
      return undef;
    }
    for my $t (@texts) {
      while ($t =~ /registerTool\s*\(\s*(?:\w+\s*\(\s*)?(\{.{0,600}?\bname\s*:\s*(?:["\x27`]([\w.:\/-]+)["\x27`]|([A-Za-z_\$][\w\$.]*))|[A-Za-z_\$][\w\$.]*)/sg) {
        if (defined $2) { $out{"tool\t$2"} = 1 }
        elsif (defined $3) { my $r = resolve($3); $out{defined $r ? "tool\t$r" : "unresolved-tool\t$3"} = 1 }
        else { my $e = $1; $e =~ s/\s+/ /g; $out{"unresolved-tool\t$e"} = 1 }
      }
      while ($t =~ /registerCommand\s*\(\s*(?:["\x27`]([\w.:\/-]+)["\x27`]|([A-Za-z_\$][\w\$.]*))/g) {
        if (defined $1) { $out{"command\t$1"} = 1 }
        else { my $r = resolve($2); $out{defined $r ? "command\t$r" : "unresolved-command\t$2"} = 1 }
      }
    }
    print "$_\n" for sort keys %out;
  ' "$@"
}

# admission_compose <manifest A> <manifest B> -> one manifest on stdout: every
# package of both, in A's order then B's new ones. A package in both keeps A's
# pin and takes the union of both "extensions" filters; when either side lists
# it unfiltered, it stays unfiltered. This is the set a user gets who installs
# B (the core set) on top of A.
admission_compose() {
  python3 - "$1" "$2" "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[3]); from pispec import source, split
a = json.load(open(sys.argv[1]))["packages"]
b = json.load(open(sys.argv[2]))["packages"]
name = lambda p: split(source(p))[0]
bmap = {name(p): p for p in b}
out = []
for p in a:
    q = bmap.get(name(p))
    if q is None:
        out.append(p)
    elif isinstance(p, dict) and isinstance(q, dict):
        merged = dict(p)
        merged["extensions"] = sorted(set(p.get("extensions", [])) | set(q.get("extensions", [])))
        out.append(merged)
    else:
        out.append(source(p))
names = {name(p) for p in a}
out += [p for p in b if name(p) not in names]
json.dump({"packages": out}, sys.stdout, indent=1)
PY
}

admission_scan() { # <manifest> <agent dir> <exceptions.tsv>
  local manifest="$1" agent="$2" allow="$3"
  local line name pin rel rest dir inst sig loc kind val f ownout sigout files
  local -a farr
  local hits="" owners="" seenpkgs=""
  local tab="	"
  local mlist
  mlist="$(admission_manifest "$manifest")"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    name="${line%%$tab*}"; rest="${line#*$tab}"; pin="${rest%%$tab*}"; rest="${rest#*$tab}"
    rel="${rest%%$tab*}"
    if [ "$rest" = "$rel" ]; then rest=""; else rest="${rest#*$tab}"; fi
    case "$rel" in /*) dir="$rel" ;; *) dir="$agent/$rel" ;; esac
    if [ ! -d "$dir" ]; then printf 'ABSENT\t%s\t%s\n' "$name" "$dir"; continue; fi
    # A git package is pinned to a ref, so report the commit pi checked out. A git or
    # local package is the whole repository (tests, dev tools) where an npm tarball holds
    # only the published files, so with no filter the scan starts from the extensions
    # its package.json declares to pi, as a filter would.
    if [ "${rel%%/*}" = git ] || [ "${rel#/}" != "$rel" ]; then
      if [ "${rel%%/*}" = git ]; then
        inst="$(git -C "$dir" rev-parse HEAD 2>/dev/null)"
        case "$inst" in "$pin"*) inst="$pin" ;; esac
      else
        inst="local"; pin="local"
      fi
      [ -n "$rest" ] || rest="$(python3 -c '
import json, sys
ext = json.load(open(sys.argv[1])).get("pi", {}).get("extensions", [])
print("\t".join(e[2:] if e.startswith("./") else e for e in ext))' "$dir/package.json" 2>/dev/null)"
    else
      inst="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("version",""))' "$dir/package.json" 2>/dev/null)"
    fi
    printf 'SCANNED\t%s\t%s\t%s\n' "$name" "$inst" "$pin"
    seenpkgs="$seenpkgs$name
"
    # shellcheck disable=SC2086
    if [ -n "$rest" ]; then
      files="$(IFS="$tab"; admission_files "$dir" $rest)"
    else
      files="$(admission_files "$dir")"
    fi
    [ -n "$files" ] || continue
    farr=()
    while IFS= read -r f; do farr+=("$f"); done <<< "$files"
    # Strings and here-strings only: bash 3.2 leaks a descriptor for each
    # process substitution in a loop, and the scan ran out of them.
    sigout="$(admission_signals "${farr[@]}")"
    while IFS="$tab" read -r f sig loc; do
      [ -n "$sig" ] && hits="$hits$name$tab$sig$tab$name/${f#"$dir"/}:$loc
"
    done <<< "$sigout"
    ownout="$(admission_owners "${farr[@]}")"
    while IFS="$tab" read -r kind val; do
      [ -n "$kind" ] || continue
      case "$kind" in
        unresolved-*) printf 'UNRESOLVED\t%s\t%s\t%s\n' "$name" "${kind#unresolved-}" "$val" ;;
        *) owners="$owners$kind$tab$val$tab$name
" ;;
      esac
    done <<< "$ownout"
  done <<< "$mlist"

  # Signal 1: one owner per tool name and per command, across manifest packages.
  printf '%s' "$owners" | sort -u | while IFS="$tab" read -r kind val name; do
    [ -n "$kind" ] && printf 'OWNER\t%s\t%s\t%s\n' "$kind" "$val" "$name"
  done
  hits="$hits$(printf '%s' "$owners" | sort -u | awk -F'\t' '
    { k=$1 FS $2; n[k]++; who[k]=who[k] (who[k]?",":"") $3; pk[k, n[k]]=$3 }
    END { for (k in n) if (n[k] > 1) { split(k, a, FS); for (i=1;i<=n[k];i++) printf "%s\tduplicate-%s:%s\t%s\n", pk[k,i], a[1], a[2], "owners " who[k] } }')
"

  # Verdict per hit, then the allowlist rows that matched nothing.
  local allowkeys
  allowkeys="$(grep -v '^#' "$allow" 2>/dev/null | awk -F'\t' 'NF>=2 && $1!="" {print $1 "\t" $2}')"
  printf '%s' "$hits" | sort -u | while IFS="$tab" read -r name sig loc; do
    [ -n "$name" ] || continue
    if printf '%s\n' "$allowkeys" | grep -qxF "$name$tab$sig"; then
      printf 'HIT\t%s\t%s\t%s\n' "$name" "$sig" "$loc"
    else
      printf 'VIOLATION\t%s\t%s\t%s\n' "$name" "$sig" "$loc"
    fi
  done
  grep -v '^#' "$allow" 2>/dev/null | while IFS="$tab" read -r name sig reason; do
    [ -n "$name" ] && [ -n "$sig" ] || continue
    printf '%s' "$seenpkgs" | grep -qxF "$name" || {
      printf '%s' "$(admission_manifest "$manifest" | cut -f1)" | grep -qxF "$name" ||
        printf 'STALE\t%s\t%s\t%s\n' "$name" "$sig" "package is not in the manifest"
      continue
    }
    printf '%s' "$hits" | cut -f1,2 | grep -qxF "$name$tab$sig" ||
      printf 'STALE\t%s\t%s\t%s\n' "$name" "$sig" "no hit for this row any more"
  done
}

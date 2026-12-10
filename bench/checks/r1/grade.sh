# grade <repo> <rundir>: prints key=value lines.
grade() {
  local repo=$1 out=$2 C=${0:A:h}
  local C=$(cd "$(dirname "$out")/../checks/r1" && pwd)
  cd $repo
  echo "commits=$(git rev-list --count 66d9fe6..HEAD 2>/dev/null)"
  echo "dirty=$(git status --porcelain | wc -l | tr -d ' ')"
  echo "files=$(git diff --name-only 66d9fe6 HEAD | tr '\n' ' ')"
  echo "diffstat=$(git diff --shortstat 66d9fe6 HEAD)"
  local g=$out/grade-copy
  rm -rf $g && cp -cR $repo $g && cd $g
  git stash -q -u 2>/dev/null   # grade the committed work only
  bun run verify < /dev/null > $out/verify.log 2>&1; echo "verify=$?"
  cp $C/zz-hidden.test.ts src/domain/
  BASE_BLOCKS=$C/base-blocks.json bun --bun x vitest run src/domain/zz-hidden.test.ts < /dev/null > $out/hidden.log 2>&1; echo "hidden=$?"
  grep -E 'Tests ' $out/hidden.log | tail -1
  cd $out && rm -rf $g
}

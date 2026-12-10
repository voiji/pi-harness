# grade <repo> <rundir>: prints key=value lines. Needs C and task.env values from run.sh.
grade() {
  local repo=$1 out=$2
  cd $repo
  echo "commits=$(git rev-list --count $BASE_SHA..HEAD 2>/dev/null)"
  echo "dirty=$(git status --porcelain | wc -l | tr -d ' ')"
  echo "files=$(git diff --name-only $BASE_SHA HEAD | tr '\n' ' ')"
  echo "diffstat=$(git diff --shortstat $BASE_SHA HEAD)"
  local g=$out/grade-copy
  rm -rf $g && cp -cR $repo $g && cd $g
  git stash -q -u 2>/dev/null   # grade the committed work only
  # The agent's own tests, run before the hidden file replaces them.
  eval "$FULL_CMD" < /dev/null > $out/full.log 2>&1; echo "full=$?"
  cp $C/hidden/$HIDDEN_FILE $HIDDEN_FILE
  eval "$HIDDEN_CMD" < /dev/null > $out/hidden.log 2>&1; echo "hidden=$?"
  grep -E '^ *(Tests |[0-9]+ pass|[0-9]+ fail)' $out/hidden.log | tail -2
  cd $out && rm -rf $g
}

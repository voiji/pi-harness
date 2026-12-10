#!/bin/zsh
# Usage: run.sh <task> <tool: claude|pi> <rep>
# One isolated headless run, then grading. Results go to runs/<task>-<tool>-<rep>/.
set -u
B=${0:A:h}
task=$1 tool=$2 rep=$3
id=$task-$tool-$rep
R=$B/runs/$id
C=$B/checks/$task
source $C/task.env   # BASE_DIR, BASE_SHA, GRADE (a function file)
rm -rf $R && mkdir -p $R
cp -cR $B/$BASE_DIR $R/repo
prompt=$(cat $C/prompt.txt)
cd $R/repo
start=$(date +%s)
if [[ $tool == claude ]]; then
  claude -p "$prompt" --model claude-opus-5-5 --effort high \
    --dangerously-skip-permissions --output-format json \
    --settings '{"enabledPlugins":{"learning-output-style@claude-plugins-official":false,"simple-english@simple-english":false}}' \
    < /dev/null > $R/out.json 2> $R/err.txt
  echo $? > $R/exit
else
  PI_CLAUDE_SDK_DEBUG=$R/route.log pi --approve --model claude-sdk/claude-opus-5-5 --thinking high \
    --session-dir $R/sessions -p "$prompt" < /dev/null > $R/out.txt 2> $R/err.txt
  echo $? > $R/exit
fi
echo $(( $(date +%s) - start )) > $R/seconds
# Grading runs on a copy so that the agent's tree stays as it left it.
source $C/grade.sh
grade $R/repo $R > $R/grade.txt 2>&1
cat $R/grade.txt

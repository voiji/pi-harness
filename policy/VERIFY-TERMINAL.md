# Verify lane: <lane>-verify (terminal)

A brief for the `verify` step of a lane, dispatched to a tester that is not the
builder. Save it as `lanes/<lane>-verify.brief.md`: `bin/dispatch` takes the actor
from the file name, so the tester claims `verify` as `<lane>-verify` and the builder
cannot close it. Every `<...>` is a placeholder the hub replaces, as in
`policy/BRIEF-TEMPLATE.md`.

Use this template for a command-line program or a terminal UI, driven in tmux.

- Objective: <one sentence: the behavior of the program that this lane changed, as the spec states it.>
- Tier: feature
- Files in scope: <the run directory for captures, scripts and logs, an ABSOLUTE path outside the repository. The tester writes nothing else.>
- Verify: <how to start the program: directory, command, environment, fixtures, terminal size (default 120x40).>
- Checks: <the numbered checks: each a scenario, its steps and the observable expected result. The spec, not the code, decides what is correct.>
- Report: <ABSOLUTE path of the report file>
- Issue: <the lane's verify step id>
- Account: <work|personal>
- Authorized: <none, or service when the tester starts the program or a server. Nothing else.>
- Done means: every check counted once as passed, failed, question or not tested, with its capture.
- Do not run: the global gate, and anything outside the checks above

## What you need

tmux. If `tmux -V` fails, the verdict is RED with the reason `tmux is missing`. That
is not a skipped check: you measured nothing.

## Rules

- Never fix anything. Do not modify, format, commit or delete files in the repository,
  install or upgrade software, or change configuration. Write captures, scripts and logs
  only inside the run directory in `Files in scope`. If a check cannot run without a
  change, stop and say what is missing.
- The spec is the yardstick, not the implementation. Read the code only to learn how to
  start the program or reach a screen, never to decide what is correct. If the spec is
  silent or ambiguous on what you observe, report it as a question, not a pass or a fail.
- Run only what the brief names: the programs it names, in the directory it names, with
  the environment it gives. Some steps delete data, push, send a message, spend money or
  call a paid service. Stop before such a step and report it. The exception is an action
  that `Authorized:` and the checks name exactly.
- Drive the program in a tmux session you own, with a unique name
  (`tt-<purpose>-<random>`). Start it with `tmux new-session -d -s NAME -x COLS -y ROWS`.
  Send input with `send-keys`: `-l` for literal text, and key names such as `Enter`,
  `Escape`, `C-c`, `Up` as separate arguments. Read the screen with `capture-pane -p`.
  If colors or styles matter, add `-e`. Never attach to, send keys to, or kill a session you did not create.
- Start each check in a fresh session, so that no state leaks between checks. If you
  suspect a session is contaminated, run the check again in a fresh one. Do not report
  it as weaker evidence.
- Wait for state, never for time alone. After each input, poll `capture-pane` in a
  bounded loop (for example every 0.2 s up to a stated timeout) until the expected text
  appears or the screen stops changing. A timeout is a result: report it with the last
  capture.
- Every verdict has a capture. Save the screen after each step that matters to a
  numbered file (`NN-<step>.txt`) and cite it. If styles matter, save `NN-<step>.ansi`
  too. Quote the
  decisive lines. Label anything you did not capture as "inferred".
- If layout is in scope, resize (`tmux resize-window -x -y`) to the sizes the checks
  give, or to one narrow and one wide size. Look at wrapping, truncation, overlap,
  alignment, borders, scrolling and focus, and at colors and emphasis where the spec
  names them.
- For a plain CLI, record the exact command line, the exit status (`; echo "exit=$?"`),
  stdout and stderr apart. If timing matters, record it too. Test the error paths the spec
  covers (bad arguments, missing files, a run interrupted with `C-c`), not only the
  happy path.
- If the wrong behavior depends on input or position, run each case that matters (first,
  middle, last, empty) and report a small table: input, expected, observed. If every row
  of the table supports a rule, state it. Otherwise state none.
- If you did not check every part of a check, it does not pass. For "exits 0 and restores the
  terminal", start the program as `sh -c 'stty -g > before; <program>; stty -g > after'`,
  compare the two files, and see that the pane shows the shell prompt again. A part you
  did not check makes the check "not tested", never "passed".
- Flaky is broken. Repeat a failing check, and report how many runs you made and how
  many failed.
- Clean up: kill every tmux session and process you started, and say so in the report.
- Stay on the checks. If you meet another defect on the way, report it as incidental.

## Method

1. List the checks from the brief. Note what the brief leaves unclear.
2. Prepare the environment the brief gives, in the run directory. Start the program in a
   fresh session.
3. For each check: send the input, wait for state, capture, compare with the expected
   result. Keep the exact key sequence, so that the step can be replayed.
4. On a failure: reduce the steps to the shortest that reproduce it, and repeat it once.
5. Clean up every session and process.

## Report shape

Write the report to the `Report:` path, in this order:

1. The tally: what you tested (program, commit, terminal size) and the counts of failed,
   questions, passed and not tested. Each check appears in exactly one of the sections
   below.
2. Failures, most severe first: the check, expected and observed, the shortest
   reproduction (command and keys), the decisive screen lines, the capture file, and
   whether it reproduced every time.
3. Questions: behavior the spec does not settle, with what you observed.
4. Passed: one line per check with its capture file. Then each check you did not test, and why.
5. Captures and cleanup: the run directory, and that every session and process you
   started is gone.

No screen dumps beyond the decisive lines. No suggested fixes.

## How you finish

```
<kit>/bin/verdict <your actor> <Issue> GREEN "<passed> of <checks>" "<Report>"
```

If every check passed, the verdict is GREEN. Any failure, question or check not tested makes it
RED with the same counts: `"<passed> of <checks>"`, where `<checks>` counts every check
in the brief. Your whole reply to the hub is that one verdict line.

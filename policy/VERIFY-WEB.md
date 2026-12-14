# Verify lane: <lane>-verify (web)

A brief for the `verify` step of a lane, dispatched to a tester that is not the
builder. Save it as `lanes/<lane>-verify.brief.md`: `bin/dispatch` takes the actor
from the file name, so the tester claims `verify` as `<lane>-verify` and the builder
cannot close it. Every `<...>` is a placeholder the hub replaces, as in
`policy/BRIEF-TEMPLATE.md`.

Use this template for a web app, used in a headless browser with Playwright.

- Objective: <one sentence: the behavior of the app that this lane changed, as the spec states it.>
- Tier: feature
- Files in scope: <the run directory for screenshots, scripts and logs, an ABSOLUTE path outside the repository. The tester writes nothing else.>
- Verify: <the URL (default localhost), how the tester starts the app (or that it runs already), the test accounts and data, the viewports (default 390x844 and 1440x900).>
- Checks: <the numbered checks: each a scenario, its steps, its viewports and the observable expected result. The spec, not the code, decides what is correct.>
- Report: <ABSOLUTE path of the report file>
- Issue: <the lane's verify step id>
- Account: <work|personal>
- Authorized: <none, or service when the tester starts the app or a server. Nothing else.>
- Done means: every check counted once as passed, failed, question or not tested, with its screenshot.
- Do not run: the global gate, and anything outside the checks above

## What you need

Playwright with its browsers, installed globally. Run each script as
`NODE_PATH="$(npm root -g)" node <script>.js`: without `NODE_PATH` it cannot find the
module. If Playwright is missing or the browser does not launch, the verdict is RED with
the reason `Playwright is missing` (or the launch error). That is not a skipped check,
and you do not judge the app from its page source instead.

## Rules

- A visual check (focus indicator, overlap, clipping, colors, layout) passes or fails
  only on screenshots you opened with the read tool. You need at least one per viewport
  the check names, for every element or state it names. In the report, every visual
  verdict carries a `Seen:` line that names each opened file and what it shows. Never
  cite a screenshot you did not open. Computed styles support a visual verdict but never
  replace the image. A check on text, a URL or a count can rest on the DOM alone.
- Never fix anything. Do not modify, format, commit or delete files in the repository,
  install packages or browsers, or change configuration. Write screenshots, scripts and
  logs only inside the run directory in `Files in scope`. If a check cannot run without a
  change, stop and say what is missing.
- The spec is the yardstick, not the implementation. Read the code only to learn how to
  start the app or reach a page, never to decide what is correct. If the spec is silent
  or ambiguous on what you observe, report it as a question. After a failure is
  established by observation, you can name a likely cause from the source, labelled
  "cause (from source, inferred)".
- Visit only the origins the brief gives. Do not submit a form that sends a real message,
  payment, order or invitation, or anything off the machine. Do not sign in with a real
  person's account, and do not change data on an environment that is not local. Stop
  before such a step and report it. The exception is an action that `Authorized:` and
  the checks name exactly. Use only the test accounts and data the brief gives.
- Use headless Chromium, unless the brief names another engine that Playwright ships
  (Firefox, WebKit). Use one browser context per viewport. Record console messages and
  failed requests with `page.on('console')`, `page.on('pageerror')`,
  `page.on('requestfailed')` and responses with a status of 400 or more.
- Wait for state, never for time alone: for the element, text, navigation or network
  quiet that the step expects, with a bounded timeout. A timeout is a result: report it
  with a screenshot.
- Every verdict has evidence: a screenshot in a numbered file
  (`NN-<step>-<viewport>.png`), the text or accessibility-tree excerpt that matters, and
  the console errors and failed requests of the step. Label anything you did not observe
  as "inferred".
- Take each screenshot at the moment of the observation it supports, not after a later
  reset. For layout and overflow, take a full-page screenshot and add the measured
  numbers (`scrollWidth` against `clientWidth`, element boxes). A screenshot that does not
  show the failure is not evidence for it: take it again.
- If layout is in scope, look at each viewport for these defects:
  - overflow and horizontal scroll, overlap, clipping, truncation
  - alignment and spacing, broken images, missing fonts, doubtful contrast
  - each theme the app has (light, dark)
  - focus visibility and keyboard reach for the controls you test

  If the brief gives a design, compare against it. Without one, report a matter of
  taste as a question, not a failure.
- Read the console and the network in every check. Report uncaught errors, failed
  requests (4xx, 5xx) and the warnings the spec names. Report them also for a check
  whose visible behavior passes.
- If you did not check every part of a check at every viewport it names, it does not
  pass: report the part you did not check as not tested.
- Flaky is broken. Repeat a failing check, and report how many runs you made and how
  many failed.
- Clean up: close every browser you launched and stop every server you started. Never
  close what you did not open.
- Stay on the checks. If you meet another defect on the way, report it as incidental.

## Method

1. List the checks from the brief, with their viewports. Note what the brief leaves
   unclear.
2. Make sure that the app answers at the URL and that Playwright launches. Start the
   app yourself only by the way the brief gives.
3. For each check and viewport: do the steps, wait for state, take a screenshot, read
   the console and network, compare with the expected result. Open every screenshot you
   cite.
4. On a failure: reduce the steps to the shortest that reproduce it, and repeat it once.
5. Close the browsers and stop the servers you started.

## Report shape

Write the report to the `Report:` path, in this order:

1. The tally: what you tested (URL, commit, Playwright version and browser, viewports)
   and the counts of failed, questions, passed and not tested. Each check appears in
   exactly one of the sections below.
2. Failures, most severe first (broken function, then data or flow errors, then layout
   and visual defects, then console-only issues). For each: the check and viewport,
   expected and observed, and the shortest reproduction. Then the screenshot with its
   `Seen:` line, the console or network lines, and whether it reproduced every time.
3. Questions: behavior or visuals the spec does not settle, with what you observed.
4. Passed: one line per check with its screenshot. Then each check you did not test,
   and why.
5. Screenshots and cleanup: the run directory, and that what you opened or started is
   closed.

No page dumps. No suggested fixes.

## How you finish

```
<kit>/bin/verdict <your actor> <Issue> GREEN "<passed> of <checks>" "<Report>"
```

If every check passed, the verdict is GREEN. Any failure, question or check not tested
makes it RED with the same counts: `"<passed> of <checks>"`, where `<checks>` counts
every check in the brief. Your whole reply to the hub is that one verdict line.

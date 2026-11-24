# pi-claude-subscription: resume at an older anchor drops assistant messages

Upstream: https://github.com/jkeskikangas/pi-claude-subscription/issues/7
Seen on: v0.2.4, with pi-lens 4.5.2 context injection on. Measured 2026-11-24.

## Symptom

The model answers a user message without having seen its own previous replies. It receives
the last several user messages merged into one turn.

## Cause

`attach()` in `src/provider.ts` walks back to the longest transcript prefix that has an anchor,
then sends `t.messages.slice(prefix)` through `userTurnBlocks()`. That function renders user,
tool-result and system messages only, so any assistant message in the tail is dropped without
an error. The live route already refuses such a tail (`tail.some((m) => m.role === "assistant")`);
the resume route does not.

The newest anchor goes missing whenever a request carried a message that is not in pi's
transcript. pi-lens does this from its `context` hook (`[pi-lens automated check ...]`): the
chain hash saved after that response includes the injected text, and the next request, built
from pi's transcript, never reproduces it.

## Fix (applied by `install.sh`; re-run it after `pi update`, which rewrites the package)

```diff
 			if (t.messages[k - 1].role !== "assistant") continue;
+			// The tail is sent as one user turn, which cannot carry assistant messages: an older
+			// anchor would silently drop them. Fall through to the synthesized session instead.
+			if (t.messages.slice(k).some((m) => m.role === "assistant")) break;
 			const a = this.registry.get(t.chain[k]);
```

Cost: such a turn replays the whole history through a synthesized session, so it misses the
prompt cache. Check: transcript u,a,u,a,u with an anchor only after the first assistant
message must route `synth` with prefix 4 (it routed `resume` with prefix 2 before the fix);
with an anchor after the second it must still route `resume`. 2 of 2 passed, and the first
assertion fails with the line removed.

## Workaround

`~/.pi-lens/config.json`: `{ "contextInjection": { "retain": true } }` makes pi-lens re-send
its injections unchanged, so the chain stays stable and the anchor is found. `install.sh` sets it
where the key is absent.

Remove the guard step from `install.sh` once the upstream issue ships in a release.

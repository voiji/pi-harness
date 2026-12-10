// @vitest-environment jsdom
/**
 * DOES THE EDITOR ACTUALLY BIND TO THE SECOND DOCUMENT? (PR #98 review, F1 follow-up)
 *
 * F1 made a second `openFile` null `pristineDoc` for the whole Phase A→B window,
 * so the drop-never-corrupt guards stop answering "same document" about a
 * document that is gone. That closed the corruption direction and opened a
 * functional one, because `EditCanvasOverlay`'s doc-adopt `$effect` latched on
 * `session.viewerBytes`: Phase A publishes document B's bytes in the same block
 * that nulls the token, so the effect spent its one re-run inside the window
 * where `adoptSessionDoc` can only throw, and `viewerBytes` does not move again
 * at Phase B for a document that needs no augmentation. One toast, and the Edit
 * tool stayed bound to document A for the rest of that document's life.
 *
 * WHY THE ORACLE IS HERE AND NOT AT `ensureTool`. `instant-open-phases.test.ts`
 * already asserts the host's rebuild DECISION, one layer above this. That layer
 * was green through the whole regression — the host did rebuild, and the overlay
 * still never adopted. This repo has shipped three fixes dead at runtime behind
 * exactly that shape, so this suite mounts the REAL `EditCanvasOverlay` over a
 * REAL `DocumentSession` on real pdfium and drives it the way a user does:
 * activate Edit with a document open, then open a second document in place
 * (drag-drop / TopBar Open, no capability switch). The assertion is the binding
 * the user depends on — `editUi.tool.pristineDoc === session.pristineDoc` — plus
 * the absence of the failure `runAction` logs when an adopt rejects.
 *
 * ONLY THE TOOL IS FAKED. `createSessionEditState` is mocked (a real
 * `EditTextState` needs a live worker; same precedent as
 * edit-canvas-overlay-dirty.test.ts and edit-text-capability-save.test.ts), but
 * `adoptSessionDoc` is the REAL one — its precondition throw and its
 * already-adopted guard are both part of what is under test here.
 */
import { render } from '@testing-library/svelte';
import { tick } from 'svelte';
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';

import { CanvasViewport } from '../../src/workspace/canvas-state.svelte';
import { DocumentSession } from '../../src/workspace/document-session.svelte';
import EditCanvasOverlay from '../../src/workspace/EditCanvasOverlay.svelte';
import { editTextCapability, editUi } from '../../src/workspace/edit-text-capability.svelte';
import type { ViewportTransform } from '../../src/workspace/viewport-transform';
import { initPdfiumNode } from '../lib/pdf-engine/edit-engine/_pdfium-node';
import { FakeEditTool } from './_fake-edit-tool.svelte';
import { NodeEngine } from './node-engine-double';
import { onePageDoc } from './one-page-doc';

const { createSessionEditStateMock } = vi.hoisted(() => ({
	createSessionEditStateMock: vi.fn(),
}));
vi.mock('../../src/workspace/session-edit-state', async (importOriginal) => ({
	// The REAL `adoptSessionDoc` (and everything else) — see the header: its
	// precondition and its re-adopt guard are part of the subject.
	...(await importOriginal<typeof import('../../src/workspace/session-edit-state')>()),
	createSessionEditState: createSessionEditStateMock,
}));

type Module = Awaited<ReturnType<typeof initPdfiumNode>>;
let mod: Module;
beforeAll(async () => {
	mod = await initPdfiumNode();
}, 120_000);

function fileOf(bytes: ArrayBuffer, name: string): File {
	return new File([bytes], name, { type: 'application/pdf' });
}

/** A real `CanvasViewport` over an empty page list — see
 *  edit-canvas-overlay-dirty.test.ts for why the real class, not a stub:
 *  `placed` stays empty so no `RawPageCanvas`/`EditOverlay` (which need a real
 *  pdfium-backed tool) ever mounts. */
function makeViewport(): ViewportTransform {
	return new CanvasViewport({ pages: () => [], gapPt: 16, overscanPx: 0 });
}

/** The effect fires `adoptSessionDoc` through `runAction`, which defers it onto
 *  its own promise chain — so a plain `tick()` is not enough to see the result. */
async function settle(): Promise<void> {
	for (let i = 0; i < 5; i++) {
		await tick();
		await Promise.resolve();
	}
}

describe('editCanvasOverlay doc-adopt effect', () => {
	let created: FakeEditTool[] = [];
	let errors: unknown[][] = [];
	let consoleError: ReturnType<typeof vi.spyOn>;

	beforeEach(() => {
		created = [];
		errors = [];
		createSessionEditStateMock.mockImplementation(() => {
			const tool = new FakeEditTool();
			created.push(tool);
			return tool;
		});
		// `runAction` logs `[runAction] action failed:` on every rejected action.
		// That log IS the regression's signature (`adoptSessionDoc: session has no
		// open document`), so it is captured rather than silenced.
		consoleError = vi.spyOn(console, 'error').mockImplementation((...args: unknown[]) => {
			errors.push(args);
		});
	});
	afterEach(() => {
		consoleError.mockRestore();
		editTextCapability.dispose?.();
	});

	it('binds the editor to a SECOND document opened in place, with Edit never deactivated', async () => {
		const session = new DocumentSession({ engine: new NodeEngine(mod) });
		await session.openFile(fileOf(onePageDoc(400), 'a.pdf'));
		await session.whenEditable();
		const docA = session.pristineDoc;
		expect(docA, 'document A is parsed before Edit is activated').not.toBeNull();

		const { unmount } = render(EditCanvasOverlay, { session, viewport: makeViewport() });
		await settle();

		// Premise: without this, "adopted B" below could pass on a build that never
		// adopts anything and simply reports the session's own token.
		expect(editUi.tool?.pristineDoc, 'Edit adopts the open document on activation').toBe(docA);
		expect(created.at(-1)?.adopted, 'exactly one adopt so far, of document A').toEqual([docA]);

		// The user drags a second PDF onto the workspace. No capability switch: the
		// overlay stays mounted the whole time, so its component-local latch is the
		// only thing standing between the tool and document B.
		await session.openFile(fileOf(onePageDoc(500), 'b.pdf'));
		await session.whenEditable();
		await settle();

		const docB = session.pristineDoc;
		expect(docB, 'document B is parsed').not.toBeNull();
		expect(docB, 'and is a different document from A').not.toBe(docA);
		expect(session.pages[0].width, 'the session describes document B').toBe(500);

		// THE assertion: the editor is bound to the document that is on screen.
		// Red before the fix with `null` (the overlay rebuilt the tool at Phase
		// A and then never adopted into it) — not with a wrong document, because F1
		// already stopped the stale-token reuse that would have corrupted one.
		expect(
			editUi.tool?.pristineDoc,
			'the Edit tool must hold document B, not document A and not nothing',
		).toBe(docB);
		expect(created.at(-1)?.adopted, 'and it adopted B exactly once').toEqual([docB]);
		expect(errors, 'and no adopt was attempted in a window where it could only throw').toEqual([]);

		unmount();
	}, 180_000);

	it('does not re-adopt on a docVersion bump that leaves the document alone', async () => {
		// `notifyLiveMutation` bumps `docVersion` without reloading, and a page op
		// bumps it twice. Re-adopting the SAME document runs `finishLoadedDoc`,
		// which clears pendingEdits/history/focus — silent loss of the very edit
		// the capability is durable across switches to preserve.
		const session = new DocumentSession({ engine: new NodeEngine(mod) });
		await session.openFile(fileOf(onePageDoc(400), 'a.pdf'));
		await session.whenEditable();
		const docA = session.pristineDoc;

		const { unmount } = render(EditCanvasOverlay, { session, viewport: makeViewport() });
		await settle();
		expect(created.at(-1)?.adopted).toEqual([docA]);

		session.notifyLiveMutation();
		await settle();

		expect(created.at(-1)?.adopted, 'still one adopt — the document did not change').toEqual([
			docA,
		]);
		expect(errors, 'and nothing failed').toEqual([]);

		unmount();
	}, 180_000);

	it('keeps the focused span across a docVersion bump that leaves the document alone', async () => {
		// A save from Edit text composes the pending edit into the worker document
		// and bumps `docVersion` (review F1 of spec 2 Task 4), with `pristineDoc`
		// unchanged. Re-running `ensureTool` on that bump takes its reuse path,
		// which clears the UI fields, so the toolbar lost its target span and a
		// second edit after a save could not reach the font picker
		// (`workspace-edit-save-edit-save.spec.ts`, measured).
		const session = new DocumentSession({ engine: new NodeEngine(mod) });
		await session.openFile(fileOf(onePageDoc(400), 'a.pdf'));
		await session.whenEditable();

		const { unmount } = render(EditCanvasOverlay, { session, viewport: makeViewport() });
		await settle();
		editUi.focusedSpanId = 's0';
		editUi.lastFocusedSpanId = 's0';

		session.notifyLiveMutation();
		await settle();

		expect(editUi.lastFocusedSpanId, 'a same-document bump cleared the last focused span').toBe(
			's0',
		);
		expect(editUi.focusedSpanId, 'a same-document bump cleared the focused span').toBe('s0');
		expect(created, 'and no second tool was built').toHaveLength(1);

		unmount();
	}, 180_000);
});

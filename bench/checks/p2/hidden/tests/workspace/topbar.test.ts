// @vitest-environment jsdom
/**
 * The workspace top bar (chrome v2 plan Task 3, spec 2026-12-04 4.2): document
 * identity, the one undo/redo pair with the toolbar guards (owner ruling
 * 2026-12-04, `historyGuard`), and the theme control behind a settings menu.
 *
 * The enabled-while-unguarded path needs journal entries, which this jsdom double
 * cannot make cheaply: `tests/e2e/undo-journal.spec.ts` is its oracle.
 */
import { render } from '@testing-library/svelte';
import { tick } from 'svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { CanvasViewport } from '../../src/workspace/canvas-state.svelte';
import { documentMeta } from '../../src/workspace/document-meta.svelte';
import { DocumentSession, type SessionEngine } from '../../src/workspace/document-session.svelte';
import { historyGuard } from '../../src/workspace/history-guard.svelte';
import TopBar from '../../src/workspace/TopBar.svelte';

function makeSession(): DocumentSession {
	const engine: SessionEngine = {
		warm: () => {},
		// `null`: this double has NO geometry to offer. `[]` is a DIFFERENT answer:
		// pdfium saying "this document has no pages", which disagrees with the libpdf
		// parse and is DISCLOSED as a fallback naming every page (see `SessionEngine.open`).
		// Typed, so the compiler holds the mock to that contract instead of erasing it.
		open: vi.fn<SessionEngine['open']>().mockResolvedValue(null),
		commit: vi.fn().mockResolvedValue(new Uint8Array()),
		dispose: () => {},
		rawCtl: null,
		client: null,
		viewEngine: () => null,
	};
	return new DocumentSession({ engine });
}

function mountBar(session: DocumentSession) {
	return render(TopBar, {
		session,
		viewport: new CanvasViewport({ pages: () => [] }),
		activeTitle: 'Pages',
		onOpenFile: () => {},
		onSave: () => {},
	});
}

describe('topBar — identity and history', () => {
	afterEach(() => {
		documentMeta.clear();
		historyGuard.report('edit-text', null);
		historyGuard.report('pages', null);
	});

	it('links the wordmark home and keeps the active title as a live status', () => {
		const session = makeSession();
		const { container } = mountBar(session);
		const home = container.querySelector('[data-testid="workspace-home"]');
		expect(home?.tagName).toBe('A');
		expect(home?.getAttribute('href')).toBe('/');
		expect(home?.textContent?.trim()).toBe('PDFLeap');
		const title = container.querySelector('[data-testid="active-capability-title"]');
		expect(title?.textContent).toBe('Pages');
		expect(title?.getAttribute('aria-live')).toBe('polite');
		expect(title?.classList.contains('ui-visually-hidden')).toBe(true);
		session.close();
	});

	it('shows no document identity with no document open', () => {
		const session = makeSession();
		const { container } = mountBar(session);
		expect(container.querySelector('[data-testid="workspace-doc-name"]')).toBeNull();
		expect(container.querySelector('[data-testid="workspace-page-count"]')).toBeNull();
		session.close();
	});

	it('offers one undo and one redo, disabled with their reason, before any edit', async () => {
		const session = makeSession();
		const { container } = mountBar(session);
		await tick();
		const undo = container.querySelector<HTMLButtonElement>('[data-testid="workspace-undo"]');
		const redo = container.querySelector<HTMLButtonElement>('[data-testid="workspace-redo"]');
		expect(undo?.disabled).toBe(true);
		expect(redo?.disabled).toBe(true);
		expect(undo?.getAttribute('aria-label')).toBe('Undo');
		expect(redo?.getAttribute('aria-label')).toBe('Redo');
		// The reason sits on the wrapper, because a disabled button never shows
		// its own title (`disabled:pointer-events-none` on the kit Button).
		expect(
			container.querySelector('[data-testid="workspace-undo-hint"]')?.getAttribute('title'),
		).toBe('Nothing to undo');
		expect(
			container.querySelector('[data-testid="workspace-redo-hint"]')?.getAttribute('title'),
		).toBe('Nothing to redo');
		session.close();
	});

	it('shows a reported guard as the reason on both buttons, and drops it on clear', async () => {
		const session = makeSession();
		const { container } = mountBar(session);
		historyGuard.report('pages', 'Wait for the page operation to finish');
		await tick();
		for (const which of ['undo', 'redo'] as const) {
			expect(
				container.querySelector<HTMLButtonElement>(`[data-testid="workspace-${which}"]`)?.disabled,
			).toBe(true);
			expect(
				container.querySelector(`[data-testid="workspace-${which}-hint"]`)?.getAttribute('title'),
			).toBe('Wait for the page operation to finish');
		}
		historyGuard.report('pages', null);
		await tick();
		expect(
			container.querySelector('[data-testid="workspace-undo-hint"]')?.getAttribute('title'),
		).toBe('Nothing to undo');
		session.close();
	});

	for (const which of ['undo', 'redo'] as const) {
		const can = which === 'undo' ? 'canUndo' : 'canRedo';

		it(`refuses ${which} in the handler while a guard is reported, not only in the attribute`, async () => {
			const session = makeSession();
			// The double has no journal, so `canUndo`/`canRedo` is stubbed true: the
			// guard must then be the only reason the click does nothing.
			vi.spyOn(session, can, 'get').mockReturnValue(true);
			const spy = vi.spyOn(session, which).mockResolvedValue();
			const { container } = mountBar(session);
			historyGuard.report('edit-text', 'Wait for the current text edit to finish');
			await tick();
			const button = container.querySelector<HTMLButtonElement>(
				`[data-testid="workspace-${which}"]`,
			);
			expect(button?.disabled, 'the attribute refuses').toBe(true);
			// `disabled` is stripped first: the browser swallows a click on a disabled
			// button before any listener runs, which would make this arm a restatement
			// of the line above.
			button?.removeAttribute('disabled');
			button?.click();
			await Promise.resolve();
			await Promise.resolve();
			expect(spy, 'a guarded click must never reach the session').not.toHaveBeenCalled();
			// THE POSITIVE CONTROL: the same click through the same element reaches the
			// session once the guard clears. Without it the arm passes against a button
			// that is not wired at all.
			historyGuard.report('edit-text', null);
			await tick();
			expect(button?.disabled).toBe(false);
			button?.click();
			await Promise.resolve();
			await Promise.resolve();
			expect(spy).toHaveBeenCalledTimes(1);
			session.close();
		});

		it(`refuses a second ${which} click while the first is still running`, async () => {
			const session = makeSession();
			vi.spyOn(session, can, 'get').mockReturnValue(true);
			// The first walk does not settle until the test says so, which is the
			// window a fast double click lands in (review F2).
			let settle: () => void = () => {};
			const spy = vi.spyOn(session, which).mockImplementation(
				() =>
					new Promise<void>((resolve) => {
						settle = resolve;
					}),
			);
			const { container } = mountBar(session);
			await tick();
			const button = container.querySelector<HTMLButtonElement>(
				`[data-testid="workspace-${which}"]`,
			);
			const hint = container.querySelector(`[data-testid="workspace-${which}-hint"]`);
			expect(button?.disabled).toBe(false);
			// Two clicks in the same task: `disabled` cannot have re-rendered between
			// them, so only the handler's own flag can refuse the second.
			button?.click();
			button?.click();
			await Promise.resolve();
			await Promise.resolve();
			await tick();
			expect(spy, 'two rapid clicks walk the journal once').toHaveBeenCalledTimes(1);
			expect(button?.disabled, 'the pair is refused while a walk runs').toBe(true);
			expect(hint?.getAttribute('title')).toBe('Wait for the current undo or redo to finish');
			// Once the walk settles the refusal clears and the next click goes through.
			settle();
			await vi.waitFor(() => expect(button?.disabled).toBe(false));
			expect(hint?.getAttribute('title')).not.toBe('Wait for the current undo or redo to finish');
			button?.click();
			await Promise.resolve();
			await Promise.resolve();
			expect(spy).toHaveBeenCalledTimes(2);
			settle();
			session.close();
		});
	}

	it('puts the theme control behind one settings trigger', async () => {
		const session = makeSession();
		const { container } = mountBar(session);
		const trigger = container.querySelector<HTMLButtonElement>(
			'[data-testid="workspace-settings"]',
		);
		expect(trigger).not.toBeNull();
		expect(trigger?.getAttribute('aria-label')).toBe('Settings');
		expect(document.querySelector('[data-testid="workspace-theme-toggle"]')).toBeNull();
		expect(trigger?.getAttribute('aria-expanded')).toBe('false');
		// THE CLICK ARRIVES BEFORE THE MODULE (review F1): nothing hovered or
		// focused the trigger first, so no prefetch ran. The click must still open
		// the menu once the lazy chunk lands, not be swallowed by the load.
		trigger?.click();
		await tick();
		expect(trigger?.getAttribute('aria-expanded'), 'the click is recorded at once').toBe('true');
		// The popover content is portalled to <body>.
		const theme = await vi.waitFor(() => {
			const el = document.querySelector('[data-testid="workspace-theme-toggle"]');
			expect(el).not.toBeNull();
			return el;
		});
		expect(theme?.getAttribute('data-theme-setting')).not.toBeNull();
		// The content has its own accessible name (review F4).
		const content = theme?.closest('[data-popover-content]');
		expect(content?.getAttribute('aria-label')).toBe('Settings');
		session.close();
	});
});

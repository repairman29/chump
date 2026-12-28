import { expect, type Locator } from '@playwright/test';

// Snapshot geometry must not depend on the machine running the test. Element
// screenshots are sized by their text, and toHaveScreenshot() rejects any size
// mismatch outright (maxDiffPixelRatio does not apply), so a host with different
// installed fonts or fontconfig hinting fails every time. We therefore ship the
// font (fixtures/visual-font.css) and switch host-configured hinting off.
export const VISUAL_FONT = 'Chump Visual Sans';

/** Pass to `test.use()` at the top level of each visual spec. */
export const visualUse = {
  launchOptions: { args: ['--font-render-hinting=none', '--disable-lcd-text'] },
};

/**
 * Force the bundled font on `component` and everything in its shadow root.
 * Setting it on <body> is not enough: `:host { font }` overrides it and
 * <button> does not inherit fonts. Adopted sheets survive innerHTML re-renders.
 */
export async function pinFonts(component: Locator): Promise<void> {
  const unpinned = await component.evaluate(async (host, family) => {
    const faces = await Promise.all(
      ['400', '700'].map((weight) => document.fonts.load(`${weight} 12px "${family}"`)),
    );
    if (faces.some((loaded) => loaded.length === 0)) return ['bundled font did not load'];

    const css = `:host, * { font-family: "${family}" !important; }`;
    const sheet = new CSSStyleSheet();
    sheet.replaceSync(css);
    const root = host.shadowRoot ?? document;
    root.adoptedStyleSheets = [...root.adoptedStyleSheets, sheet];

    return [host, ...(host.shadowRoot ?? host).querySelectorAll('*:not(style)')]
      .filter((el) => getComputedStyle(el).fontFamily !== `"${family}"`)
      .map((el) => `${el.localName}: ${getComputedStyle(el).fontFamily}`);
  }, VISUAL_FONT);
  expect(unpinned, 'elements still using a host-dependent font').toEqual([]);
}

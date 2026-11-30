// Copy buttons: `[data-copy]` inside `div.code` copies the text of the
// `<pre>` after it. Without a clipboard the buttons are hidden.

import type { Doc } from './dom.ts';

export const SHOWN_MS = 1500;

export interface CopyEnv {
  doc: Doc;
  writeText?: ((text: string) => Promise<void>) | undefined;
  later: (fn: () => void, ms: number) => unknown;
}

export function attachCopy(env: CopyEnv): void {
  for (const button of Array.from(env.doc.querySelectorAll('[data-copy]'))) {
    const write = env.writeText;
    if (write === undefined) {
      button.hidden = true;
      continue;
    }
    const label = button.textContent ?? 'Copy';
    const say = (text: string): void => {
      button.textContent = text;
      env.later(() => {
        button.textContent = label;
      }, SHOWN_MS);
    };
    button.addEventListener('click', () => {
      const pre = button.parentElement?.querySelector('pre') ?? null;
      if (pre === null) return;
      write(pre.textContent ?? '').then(
        () => say('Copied'),
        () => say('Copy failed'),
      );
    });
  }
}

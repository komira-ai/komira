// The examples page's filters: a text box and one button per category over the
// entries `[data-example]`, each with its `data-category` and, as `data-words`,
// the words of its example's code. The page lists every entry, with its
// preview, without it.

import type { Doc } from './dom.ts';

/** The category a `#category=<percent-encoded>` fragment picks; "" for all,
 * also for a fragment that names none or is not valid percent-encoding. */
export function categoryOf(hash: string): string {
  const m = /^#category=(.*)$/.exec(hash);
  if (m === null) return '';
  try {
    return decodeURIComponent(m[1] ?? '');
  } catch {
    return '';
  }
}

/** Whether an entry of `category` and `text` is shown: it is in the category
 * (all when empty) and its text, the question and the words of the code,
 * holds every word of `query`, ignoring case. */
export function visible(row: { category: string; text: string }, category: string, query: string): boolean {
  if (category !== '' && row.category !== category) return false;
  const text = row.text.toLowerCase();
  return query
    .toLowerCase()
    .split(/\s+/)
    .every((w) => text.includes(w));
}

/** Wires the filters of /examples/; a page without entries is left alone. */
export function attachFilters(doc: Doc, hash: string): void {
  const rows = Array.from(doc.querySelectorAll('[data-example]'));
  const input = doc.querySelector('[data-filter]');
  const chips = Array.from(doc.querySelectorAll('[data-filters] button[data-category]'));
  if (rows.length === 0 || input === null) return;
  const wanted = categoryOf(hash);
  let category = chips.some((c) => c.dataset['category'] === wanted) ? wanted : '';
  const apply = (): void => {
    for (const row of rows) {
      row.hidden = !visible({ category: row.dataset['category'] ?? '', text: `${row.textContent ?? ''} ${row.dataset['words'] ?? ''}` }, category, input.value);
    }
    for (const chip of chips) chip.setAttribute('aria-pressed', String((chip.dataset['category'] ?? '') === category));
  };
  input.addEventListener('input', apply);
  for (const chip of chips) {
    chip.addEventListener('click', () => {
      category = chip.dataset['category'] ?? '';
      apply();
    });
  }
  apply();
}

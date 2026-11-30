// The catalogue's filters: a text box and one button per category over the
// rows of `table[data-catalogue]`. The page lists every task without it.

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

/** Whether a row of `category` and `text` is shown: it is in the category
 * (all when empty) and its text holds every word of `query`, ignoring case. */
export function visible(row: { category: string; text: string }, category: string, query: string): boolean {
  if (category !== '' && row.category !== category) return false;
  const text = row.text.toLowerCase();
  return query
    .toLowerCase()
    .split(/\s+/)
    .every((w) => text.includes(w));
}

/** Wires the filters of /tasks/; a page without the table is left alone. */
export function attachFilters(doc: Doc, hash: string): void {
  const rows = Array.from(doc.querySelectorAll('table[data-catalogue] tr[data-category]'));
  const input = doc.querySelector('[data-filter]');
  const chips = Array.from(doc.querySelectorAll('[data-filters] button[data-category]'));
  if (rows.length === 0 || input === null) return;
  const wanted = categoryOf(hash);
  let category = chips.some((c) => c.dataset['category'] === wanted) ? wanted : '';
  const apply = (): void => {
    for (const row of rows) {
      row.hidden = !visible({ category: row.dataset['category'] ?? '', text: row.textContent ?? '' }, category, input.value);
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

// Search over /search.json: the examples' questions and the reference's names,
// found as the reader types, with Ctrl K or Cmd K to reach the box. The page
// reads in full without it.

import type { Doc, Evt, Reply } from './dom.ts';

export interface Entry {
  label: string;
  url: string;
  kind: 'example' | 'reference';
}

export const MAX_RESULTS = 8;

function strings(v: unknown, labelKey: string): { label: string; url: string }[] {
  if (!Array.isArray(v)) return [];
  const out: { label: string; url: string }[] = [];
  for (const item of v as unknown[]) {
    if (typeof item !== 'object' || item === null) continue;
    const rec = item as Record<string, unknown>;
    const label = rec[labelKey];
    const url = rec['url'];
    if (typeof label === 'string' && typeof url === 'string') out.push({ label, url });
  }
  return out;
}

/** The entries of a search.json document, examples first; anything that is not
 * a `{question, url}` or `{name, url}` of strings is dropped. */
export function parseIndex(doc: unknown): Entry[] {
  if (typeof doc !== 'object' || doc === null) return [];
  const rec = doc as Record<string, unknown>;
  return [
    ...strings(rec['examples'], 'question').map((e): Entry => ({ ...e, kind: 'example' })),
    ...strings(rec['reference'], 'name').map((e): Entry => ({ ...e, kind: 'reference' })),
  ];
}

/** The entries whose label holds every word of `query` (ignoring case), the
 * word nearest the start of the label first, examples before reference names at
 * the same distance, at most MAX_RESULTS. A query of no words finds none. */
export function rank(entries: readonly Entry[], query: string): Entry[] {
  const words = query.toLowerCase().split(/\s+/).filter((w) => w !== '');
  if (words.length === 0) return [];
  const scored: { entry: Entry; score: number; order: number }[] = [];
  entries.forEach((entry, order) => {
    const label = entry.label.toLowerCase();
    let score = 0;
    for (const w of words) {
      const at = label.indexOf(w);
      if (at < 0) return;
      score += at;
    }
    scored.push({ entry, score, order });
  });
  scored.sort((a, b) => a.score - b.score || a.order - b.order);
  return scored.slice(0, MAX_RESULTS).map((s) => s.entry);
}

export interface SearchEnv {
  doc: Doc;
  fetch: (url: string) => Promise<Reply>;
  assign: (url: string) => void;
}

/** Wires `[data-search]` and `[data-search-results]`. The index is fetched
 * once, when the box first gets focus or a key; a failed fetch leaves the
 * results hidden. */
export function attachSearch(env: SearchEnv): void {
  const input = env.doc.querySelector('[data-search]');
  const list = env.doc.querySelector('[data-search-results]');
  if (input === null || list === null) return;
  let loaded: Promise<Entry[]> | null = null;
  const load = (): Promise<Entry[]> => {
    loaded ??= env
      .fetch('/search.json')
      .then((r) => (r.ok ? r.json() : null))
      .then(parseIndex, () => []);
    return loaded;
  };
  let shown: Entry[] = [];
  const show = (found: Entry[]): void => {
    shown = found;
    list.replaceChildren(
      ...found.map((e) => {
        const li = env.doc.createElement('li');
        const a = env.doc.createElement('a');
        a.href = e.url;
        a.textContent = e.label;
        li.appendChild(a);
        return li;
      }),
    );
    list.hidden = found.length === 0;
  };
  const update = (): void => {
    const query = input.value;
    void load().then((entries) => {
      if (input.value === query) show(rank(entries, query));
    });
  };
  input.addEventListener('focus', () => void load());
  input.addEventListener('input', update);
  input.addEventListener('keydown', (e: Evt) => {
    if (e.key === 'Escape') {
      input.value = '';
      show([]);
    } else if (e.key === 'Enter' && shown[0] !== undefined) {
      e.preventDefault();
      env.assign(shown[0].url);
    }
  });
  env.doc.addEventListener('keydown', (e: Evt) => {
    if ((e.ctrlKey === true || e.metaKey === true) && e.key?.toLowerCase() === 'k') {
      e.preventDefault();
      input.focus();
    }
  });
}

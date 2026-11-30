// Starts the three features on a page, each only where the browser gives it
// what it needs; a page that is not in a browser (no `document`) is left as
// it is.

import type { Globals } from './dom.ts';
import { attachCopy } from './copy.ts';
import { attachFilters } from './filter.ts';
import { attachSearch } from './search.ts';

export function boot(g: Globals): void {
  const doc = g.document;
  if (doc === undefined) return;
  const loc = g.location;
  attachFilters(doc, loc?.hash ?? '');
  const clipboard = g.navigator?.clipboard;
  const setTimer = g.setTimeout;
  attachCopy({
    doc,
    writeText: clipboard === undefined ? undefined : (t) => clipboard.writeText(t),
    later: (fn, ms) => (setTimer === undefined ? undefined : setTimer(fn, ms)),
  });
  const fetcher = g.fetch;
  if (fetcher !== undefined) {
    attachSearch({
      doc,
      fetch: (u) => fetcher(u),
      assign: (u) => loc?.assign(u),
    });
  }
}

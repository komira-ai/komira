// The syntax tabs of "See it work": one choice for the page, shown in the URL
// as `?syntax=<name>` and kept in the browser's storage. A group is
// `[data-tabs]`, holding `button[data-tab=<name>]` and the panels
// `[data-tab-panel=<name>]`. Without this script every panel is shown, in
// order; with it, the chosen panel alone.

import type { Doc, Elem } from './dom.ts';

export const PARAM = 'syntax';
export const STORAGE_KEY = 'komira.syntax';

/** The part of the browser's storage the tabs read and write. */
export interface StorageLike {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
}

/** The syntax a query string (`?syntax=sql`) names; "" when it names none. */
export function syntaxOf(search: string): string {
  return new URLSearchParams(search).get(PARAM) ?? '';
}

/** `pathname`, `search` and `hash` with the syntax set to `name`, the rest of
 * the query kept. */
export function withSyntax(loc: { pathname: string; search: string; hash: string }, name: string): string {
  const params = new URLSearchParams(loc.search);
  params.set(PARAM, name);
  return `${loc.pathname}?${params.toString()}${loc.hash}`;
}

/** The syntax kept in storage, "" when there is none or storage cannot be
 * read (a private window, blocked site data). */
export function readSaved(storage: () => StorageLike | undefined): string {
  try {
    return storage()?.getItem(STORAGE_KEY) ?? '';
  } catch {
    return '';
  }
}

/** Keeps `name` in storage; a storage that cannot be written is left alone. */
export function writeSaved(storage: () => StorageLike | undefined, name: string): void {
  try {
    storage()?.setItem(STORAGE_KEY, name);
  } catch {
    // The choice is then kept for this page only.
  }
}

export interface TabsEnv {
  doc: Doc;
  location: { pathname: string; search: string; hash: string };
  storage: () => StorageLike | undefined;
  replaceUrl: (url: string) => void;
}

function select(group: Elem, want: string): void {
  const buttons = Array.from(group.querySelectorAll('button[data-tab]'));
  const names = buttons.map((b) => b.dataset['tab'] ?? '');
  const active = names.includes(want) ? want : (names[0] ?? '');
  for (const b of buttons) b.setAttribute('aria-selected', String((b.dataset['tab'] ?? '') === active));
  for (const p of Array.from(group.querySelectorAll('[data-tab-panel]'))) p.hidden = (p.dataset['tabPanel'] ?? '') !== active;
}

/** Wires every `[data-tabs]` group: the syntax of the URL, else the saved
 * one, else the group's first tab is shown; a click shows that syntax in every
 * group that has it and records it in the URL and in storage. */
export function attachTabs(env: TabsEnv): void {
  const groups = Array.from(env.doc.querySelectorAll('[data-tabs]'));
  if (groups.length === 0) return;
  const choose = (name: string): void => {
    for (const g of groups) select(g, name);
  };
  choose(syntaxOf(env.location.search) || readSaved(env.storage));
  for (const g of groups) {
    for (const b of Array.from(g.querySelectorAll('button[data-tab]'))) {
      b.addEventListener('click', () => {
        const name = b.dataset['tab'] ?? '';
        choose(name);
        writeSaved(env.storage, name);
        env.replaceUrl(withSyntax(env.location, name));
      });
    }
  }
}

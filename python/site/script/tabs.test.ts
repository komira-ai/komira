import assert from 'node:assert/strict';
import test from 'node:test';

import { FakeDoc, FakeElem } from './fake_dom.ts';
import { attachTabs, PARAM, readSaved, STORAGE_KEY, syntaxOf, withSyntax, writeSaved, type StorageLike } from './tabs.ts';

test('syntaxOf reads the syntax of a query string, "" when it has none', () => {
  assert.equal(PARAM, 'syntax');
  assert.equal(syntaxOf('?syntax=polars'), 'polars');
  assert.equal(syntaxOf('?a=1&syntax=sql'), 'sql');
  assert.equal(syntaxOf('?a=1'), '');
  assert.equal(syntaxOf(''), '');
});

test('withSyntax sets the syntax, keeps the rest of the query and the fragment', () => {
  assert.equal(withSyntax({ pathname: '/', search: '', hash: '' }, 'sql'), '/?syntax=sql');
  assert.equal(withSyntax({ pathname: '/install/', search: '?a=1&syntax=sql', hash: '#top' }, 'pandas'), '/install/?a=1&syntax=pandas#top');
});

function memory(): { store: StorageLike; kept: Map<string, string> } {
  const kept = new Map<string, string>();
  return { kept, store: { getItem: (k) => kept.get(k) ?? null, setItem: (k, v) => void kept.set(k, v) } };
}

test('readSaved and writeSaved keep the syntax under one key', () => {
  const { store, kept } = memory();
  assert.equal(readSaved(() => store), '');
  writeSaved(() => store, 'pandas');
  assert.equal(kept.get(STORAGE_KEY), 'pandas');
  assert.equal(readSaved(() => store), 'pandas');
});

test('without storage, or with storage that throws, nothing is read and nothing is written', () => {
  assert.equal(readSaved(() => undefined), '');
  writeSaved(() => undefined, 'sql');
  const broken = (): StorageLike => {
    throw new Error('blocked');
  };
  assert.equal(readSaved(broken), '');
  writeSaved(broken, 'sql');
  const failing: StorageLike = {
    getItem: () => {
      throw new Error('denied');
    },
    setItem: () => {
      throw new Error('full');
    },
  };
  assert.equal(readSaved(() => failing), '');
  writeSaved(() => failing, 'sql');
});

function group(doc: FakeDoc, names: string[]): { buttons: FakeElem[]; panels: FakeElem[] } {
  const g = doc.add(new FakeElem(['[data-tabs]']));
  const buttons = names.map((n) => {
    const b = doc.add(new FakeElem(['button[data-tab]'], 'button'), g);
    b.dataset['tab'] = n;
    return b;
  });
  const panels = names.map((n) => {
    const p = doc.add(new FakeElem(['[data-tab-panel]']), g);
    p.dataset['tabPanel'] = n;
    return p;
  });
  return { buttons, panels };
}

const open = (panels: FakeElem[]): boolean[] => panels.map((p) => !p.hidden);
const selected = (buttons: FakeElem[]): (string | undefined)[] => buttons.map((b) => b.attributes['aria-selected']);
const LOC = { pathname: '/', search: '', hash: '' };

test('the first tab is shown when the URL and storage name none', () => {
  const doc = new FakeDoc();
  const { buttons, panels } = group(doc, ['sql', 'pandas', 'polars']);
  attachTabs({ doc, location: LOC, storage: () => undefined, replaceUrl: () => assert.fail('no click') });
  assert.deepEqual(open(panels), [true, false, false]);
  assert.deepEqual(selected(buttons), ['true', 'false', 'false']);
});

test('the URL picks the tab, before storage', () => {
  const doc = new FakeDoc();
  const { panels } = group(doc, ['sql', 'pandas', 'polars']);
  const { store } = memory();
  writeSaved(() => store, 'pandas');
  attachTabs({ doc, location: { ...LOC, search: '?syntax=polars' }, storage: () => store, replaceUrl: () => undefined });
  assert.deepEqual(open(panels), [false, false, true]);
});

test('storage picks the tab when the URL names none', () => {
  const doc = new FakeDoc();
  const { panels } = group(doc, ['sql', 'pandas', 'polars']);
  const { store } = memory();
  writeSaved(() => store, 'pandas');
  attachTabs({ doc, location: LOC, storage: () => store, replaceUrl: () => undefined });
  assert.deepEqual(open(panels), [false, true, false]);
});

test('a syntax the group does not have shows its first tab', () => {
  const doc = new FakeDoc();
  const { panels } = group(doc, ['sql', 'pandas']);
  attachTabs({ doc, location: { ...LOC, search: '?syntax=cobol' }, storage: () => undefined, replaceUrl: () => undefined });
  assert.deepEqual(open(panels), [true, false]);
});

test('a click shows that tab in every group that has it, and records it in the URL and storage', () => {
  const doc = new FakeDoc();
  const one = group(doc, ['sql', 'pandas', 'polars']);
  const two = group(doc, ['sql', 'polars']);
  const { store, kept } = memory();
  const urls: string[] = [];
  attachTabs({ doc, location: { pathname: '/install/', search: '?x=1', hash: '#a' }, storage: () => store, replaceUrl: (u) => void urls.push(u) });
  one.buttons[2]?.fire('click');
  assert.deepEqual(open(one.panels), [false, false, true]);
  assert.deepEqual(open(two.panels), [false, true]);
  assert.deepEqual(selected(one.buttons), ['false', 'false', 'true']);
  assert.equal(kept.get(STORAGE_KEY), 'polars');
  assert.deepEqual(urls, ['/install/?x=1&syntax=polars#a']);
  one.buttons[1]?.fire('click');
  assert.deepEqual(open(one.panels), [false, true, false]);
  assert.deepEqual(open(two.panels), [true, false]);
});

test('a tab with no name and a panel with no name count as ""', () => {
  const doc = new FakeDoc();
  const g = doc.add(new FakeElem(['[data-tabs]']));
  const b = doc.add(new FakeElem(['button[data-tab]'], 'button'), g);
  const p = doc.add(new FakeElem(['[data-tab-panel]']), g);
  const urls: string[] = [];
  attachTabs({ doc, location: LOC, storage: () => undefined, replaceUrl: (u) => void urls.push(u) });
  assert.equal(p.hidden, false);
  b.fire('click');
  assert.deepEqual(urls, ['/?syntax=']);
});

test('a group with no tabs shows nothing and a page with no group is left alone', () => {
  const none = new FakeDoc();
  attachTabs({ doc: none, location: LOC, storage: () => undefined, replaceUrl: () => undefined });
  assert.equal(none.root.children.length, 0);
  const empty = new FakeDoc();
  empty.add(new FakeElem(['[data-tabs]']));
  attachTabs({ doc: empty, location: LOC, storage: () => undefined, replaceUrl: () => undefined });
});

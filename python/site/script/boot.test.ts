import assert from 'node:assert/strict';
import test from 'node:test';

import { boot } from './boot.ts';
import type { Globals } from './dom.ts';
import { evt, FakeDoc, FakeElem, settle } from './fake_dom.ts';

function page(): { doc: FakeDoc; input: FakeElem; list: FakeElem; button: FakeElem; row: FakeElem } {
  const doc = new FakeDoc();
  const input = doc.add(new FakeElem(['[data-search]'], 'input'));
  const list = doc.add(new FakeElem(['[data-search-results]'], 'ul'));
  const code = doc.add(new FakeElem(['div.code']));
  const button = doc.add(new FakeElem(['[data-copy]'], 'button'), code);
  button.textContent = 'Copy';
  doc.add(new FakeElem([], 'pre'), code).textContent = 'code';
  doc.add(new FakeElem(['[data-filter]'], 'input'));
  const row = doc.add(new FakeElem(['[data-example]'], 'tr'));
  row.dataset['category'] = 'Read';
  const chip = doc.add(new FakeElem(['[data-filters] button[data-category]'], 'button'));
  chip.dataset['category'] = 'Write';
  return { doc, input, list, button, row };
}

const INDEX = { examples: [{ question: 'How do I read a CSV file?', url: '/examples/read-csv-file/' }], reference: [] };

test('boot does nothing without a document', () => {
  boot({});
});

test('boot wires search, copy and the filters on the browser globals', async () => {
  const { doc, input, list, button, row } = page();
  const written: string[] = [];
  const assigned: string[] = [];
  const due: (() => void)[] = [];
  const fetched: string[] = [];
  const g: Globals = {
    document: doc,
    fetch: (u) => (fetched.push(u), Promise.resolve({ ok: true, json: () => Promise.resolve(INDEX) })),
    navigator: { clipboard: { writeText: (t) => (written.push(t), Promise.resolve()) } },
    setTimeout: (fn) => due.push(fn),
    location: { hash: '#category=Write', pathname: '/', search: '', assign: (u) => void assigned.push(u) },
  };
  boot(g);
  assert.equal(row.hidden, true);
  input.value = 'csv';
  input.fire('input');
  await settle();
  assert.equal(list.children.length, 1);
  input.fire('keydown', evt('Enter'));
  assert.deepEqual(assigned, ['/examples/read-csv-file/']);
  assert.deepEqual(fetched, ['/search.json']);
  button.fire('click');
  await settle();
  assert.deepEqual(written, ['code']);
  assert.equal(button.textContent, 'Copied');
  due[0]?.();
  assert.equal(button.textContent, 'Copy');
});

test('boot leaves off what the browser cannot do: no fetch, no clipboard, no timer, no location', async () => {
  const { doc, input, button, row } = page();
  boot({ document: doc, navigator: {} });
  assert.equal(input.listeners.size, 0);
  assert.equal(button.hidden, true);
  assert.equal(row.hidden, false);
  const again = page();
  boot({ document: again.doc, navigator: { clipboard: { writeText: () => Promise.resolve() } } });
  again.button.fire('click');
  await settle();
  assert.equal(again.button.textContent, 'Copied');
});

test('Enter in the search box goes nowhere when the browser has no location', async () => {
  const { doc, input } = page();
  boot({ document: doc, fetch: () => Promise.resolve({ ok: true, json: () => Promise.resolve(INDEX) }) });
  input.value = 'csv';
  input.fire('input');
  await settle();
  const e = evt('Enter');
  input.fire('keydown', e);
  assert.equal(e.prevented, 1);
});

function tabsPage(): { doc: FakeDoc; buttons: FakeElem[]; panels: FakeElem[] } {
  const doc = new FakeDoc();
  const g = doc.add(new FakeElem(['[data-tabs]']));
  const buttons = ['sql', 'pandas'].map((n) => {
    const b = doc.add(new FakeElem(['button[data-tab]'], 'button'), g);
    b.dataset['tab'] = n;
    return b;
  });
  const panels = ['sql', 'pandas'].map((n) => {
    const p = doc.add(new FakeElem(['[data-tab-panel]']), g);
    p.dataset['tabPanel'] = n;
    return p;
  });
  return { doc, buttons, panels };
}

test('boot wires the syntax tabs to the URL, the history and the storage', () => {
  const { doc, buttons, panels } = tabsPage();
  const replaced: string[] = [];
  const kept = new Map<string, string>([['komira.syntax', 'pandas']]);
  boot({
    document: doc,
    location: { hash: '', pathname: '/', search: '', assign: () => undefined },
    history: { replaceState: (_s, _t, u) => void replaced.push(u) },
    localStorage: { getItem: (k) => kept.get(k) ?? null, setItem: (k, v) => void kept.set(k, v) },
  });
  assert.deepEqual(panels.map((p) => p.hidden), [true, false]);
  buttons[0]?.fire('click');
  assert.deepEqual(panels.map((p) => p.hidden), [false, true]);
  assert.deepEqual(replaced, ['/?syntax=sql']);
  assert.equal(kept.get('komira.syntax'), 'sql');
});

test('boot leaves the tabs on the first when the browser has no location, history or storage', () => {
  const none = tabsPage();
  boot({ document: none.doc });
  assert.deepEqual(none.panels.map((p) => p.hidden), [false, false]);
  const noHistory = tabsPage();
  boot({ document: noHistory.doc, location: { hash: '', pathname: '/', search: '', assign: () => undefined } });
  noHistory.buttons[1]?.fire('click');
  assert.deepEqual(noHistory.panels.map((p) => p.hidden), [true, false]);
});

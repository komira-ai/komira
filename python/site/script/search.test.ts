import assert from 'node:assert/strict';
import test from 'node:test';

import type { Reply } from './dom.ts';
import { evt, FakeDoc, FakeElem, settle } from './fake_dom.ts';
import { attachSearch, MAX_RESULTS, parseIndex, rank, type Entry } from './search.ts';

const INDEX = {
  examples: [
    { question: 'How do I read a CSV file?', url: '/examples/read-csv-file/' },
    { question: 'How do I write a CSV file?', url: '/examples/write-csv-file/' },
  ],
  reference: [{ name: 'komira.Session.sql', url: '/reference/api.html#komira.Session.sql' }],
};

function page(): { doc: FakeDoc; input: FakeElem; list: FakeElem } {
  const doc = new FakeDoc();
  const input = doc.add(new FakeElem(['[data-search]'], 'input'));
  const list = doc.add(new FakeElem(['[data-search-results]'], 'ul'));
  list.hidden = true;
  return { doc, input, list };
}

function reply(body: unknown, ok = true): Reply {
  return { ok, json: () => Promise.resolve(body) };
}

function env(doc: FakeDoc, fetches: string[], answer: () => Promise<Reply>, assigned: string[] = []) {
  return {
    doc,
    fetch: (url: string) => {
      fetches.push(url);
      return answer();
    },
    assign: (url: string) => void assigned.push(url),
  };
}

const links = (list: FakeElem): string[] => list.children.map((li) => `${li.children[0]?.textContent} ${li.children[0]?.href}`);

test('parseIndex lists the examples then the reference names, with their kinds', () => {
  assert.deepEqual(parseIndex(INDEX), [
    { label: 'How do I read a CSV file?', url: '/examples/read-csv-file/', kind: 'example' },
    { label: 'How do I write a CSV file?', url: '/examples/write-csv-file/', kind: 'example' },
    { label: 'komira.Session.sql', url: '/reference/api.html#komira.Session.sql', kind: 'reference' },
  ]);
});

test('parseIndex drops what is not a label and a url of strings', () => {
  assert.deepEqual(
    parseIndex({
      examples: [null, 'x', { question: 1, url: '/a' }, { question: 'q' }, { question: 'ok', url: '/ok' }],
      reference: 'not a list',
    }),
    [{ label: 'ok', url: '/ok', kind: 'example' }],
  );
});

test('parseIndex of something that is not an object finds nothing', () => {
  assert.deepEqual(parseIndex(null), []);
  assert.deepEqual(parseIndex('x'), []);
  assert.deepEqual(parseIndex({}), []);
});

test('rank needs every word of the query, in any case', () => {
  const all = parseIndex(INDEX);
  assert.deepEqual(rank(all, 'CSV READ').map((e) => e.url), ['/examples/read-csv-file/']);
  assert.deepEqual(rank(all, 'csv file zebra'), []);
});

test('rank of a query with no word finds nothing', () => {
  assert.deepEqual(rank(parseIndex(INDEX), '   '), []);
});

test('rank puts the nearer match first and keeps the order of equal ones', () => {
  const entries: Entry[] = [
    { label: 'a session', url: '/1', kind: 'example' },
    { label: 'session', url: '/2', kind: 'reference' },
    { label: 'my session', url: '/3', kind: 'example' },
    { label: 'a session', url: '/4', kind: 'reference' },
  ];
  assert.deepEqual(rank(entries, 'session').map((e) => e.url), ['/2', '/1', '/4', '/3']);
});

test('rank returns at most MAX_RESULTS', () => {
  const entries: Entry[] = Array.from({ length: MAX_RESULTS + 5 }, (_, i) => ({ label: `x${i}`, url: `/${i}`, kind: 'example' }));
  assert.equal(rank(entries, 'x').length, MAX_RESULTS);
});

test('a page without the search box or its list is left alone', () => {
  const doc = new FakeDoc();
  const fetches: string[] = [];
  attachSearch(env(doc, fetches, () => Promise.resolve(reply(INDEX))));
  assert.equal(doc.root.listeners.size, 0);
  const only = new FakeDoc();
  const input = only.add(new FakeElem(['[data-search]']));
  attachSearch(env(only, fetches, () => Promise.resolve(reply(INDEX))));
  assert.equal(input.listeners.size, 0);
  assert.deepEqual(fetches, []);
});

test('typing shows the matching links and reveals the list', async () => {
  const { doc, input, list } = page();
  attachSearch(env(doc, [], () => Promise.resolve(reply(INDEX))));
  input.value = 'csv';
  input.fire('input');
  await settle();
  assert.deepEqual(links(list), ['How do I read a CSV file? /examples/read-csv-file/', 'How do I write a CSV file? /examples/write-csv-file/']);
  assert.equal(list.hidden, false);
  assert.equal(list.children[0]?.tag, 'li');
});

test('a query that matches nothing hides the list', async () => {
  const { doc, input, list } = page();
  attachSearch(env(doc, [], () => Promise.resolve(reply(INDEX))));
  input.value = 'csv';
  input.fire('input');
  await settle();
  input.value = 'zebra';
  input.fire('input');
  await settle();
  assert.deepEqual(links(list), []);
  assert.equal(list.hidden, true);
});

test('the index is fetched once, from /search.json, however often the box is used', async () => {
  const { doc, input } = page();
  const fetches: string[] = [];
  attachSearch(env(doc, fetches, () => Promise.resolve(reply(INDEX))));
  input.fire('focus');
  input.value = 'csv';
  input.fire('input');
  input.value = 'csv file';
  input.fire('input');
  await settle();
  assert.deepEqual(fetches, ['/search.json']);
});

test('a fetch that fails leaves the results hidden', async () => {
  const { doc, input, list } = page();
  attachSearch(env(doc, [], () => Promise.reject(new Error('offline'))));
  input.value = 'csv';
  input.fire('input');
  await settle();
  assert.equal(list.hidden, true);
  assert.deepEqual(list.children, []);
});

test('a reply that is not ok leaves the results hidden', async () => {
  const { doc, input, list } = page();
  attachSearch(env(doc, [], () => Promise.resolve(reply(INDEX, false))));
  input.value = 'csv';
  input.fire('input');
  await settle();
  assert.equal(list.hidden, true);
});

test('a reply that is not JSON leaves the results hidden', async () => {
  const { doc, input, list } = page();
  attachSearch(env(doc, [], () => Promise.resolve({ ok: true, json: () => Promise.reject(new SyntaxError('bad')) })));
  input.value = 'csv';
  input.fire('input');
  await settle();
  assert.equal(list.hidden, true);
});

test('results for a query the reader has already changed are not shown', async () => {
  const { doc, input, list } = page();
  attachSearch(env(doc, [], () => Promise.resolve(reply(INDEX))));
  input.value = 'csv';
  input.fire('input');
  input.value = '';
  await settle();
  assert.deepEqual(list.children, []);
  assert.equal(list.hidden, true);
});

test('Escape clears the box and the results', async () => {
  const { doc, input, list } = page();
  attachSearch(env(doc, [], () => Promise.resolve(reply(INDEX))));
  input.value = 'csv';
  input.fire('input');
  await settle();
  input.fire('keydown', evt('Escape'));
  assert.equal(input.value, '');
  assert.equal(list.hidden, true);
  assert.deepEqual(list.children, []);
});

test('Enter goes to the first result', async () => {
  const { doc, input } = page();
  const assigned: string[] = [];
  attachSearch(env(doc, [], () => Promise.resolve(reply(INDEX)), assigned));
  input.value = 'sql';
  input.fire('input');
  await settle();
  const e = evt('Enter');
  input.fire('keydown', e);
  assert.deepEqual(assigned, ['/reference/api.html#komira.Session.sql']);
  assert.equal(e.prevented, 1);
});

test('Enter with no result, and any other key, go nowhere', () => {
  const { doc, input } = page();
  const assigned: string[] = [];
  attachSearch(env(doc, [], () => Promise.resolve(reply(INDEX)), assigned));
  const e = evt('Enter');
  input.fire('keydown', e);
  input.fire('keydown', evt('a'));
  assert.deepEqual(assigned, []);
  assert.equal(e.prevented, 0);
});

test('Ctrl K and Cmd K focus the box, and no other key does', () => {
  const { doc, input } = page();
  attachSearch(env(doc, [], () => Promise.resolve(reply(INDEX))));
  const ctrl = evt('k', { ctrlKey: true });
  doc.fire('keydown', ctrl);
  const meta = evt('K', { metaKey: true });
  doc.fire('keydown', meta);
  assert.equal(input.focused, 2);
  assert.equal(ctrl.prevented + meta.prevented, 2);
  doc.fire('keydown', evt('k'));
  doc.fire('keydown', evt('j', { ctrlKey: true }));
  doc.fire('keydown', evt(undefined, { ctrlKey: true }));
  assert.equal(input.focused, 2);
});

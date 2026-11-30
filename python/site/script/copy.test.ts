import assert from 'node:assert/strict';
import test from 'node:test';

import { FakeDoc, FakeElem, settle } from './fake_dom.ts';
import { attachCopy, SHOWN_MS } from './copy.ts';

function block(text: string | null, label: string | null = 'Copy'): { doc: FakeDoc; button: FakeElem; pre: FakeElem } {
  const doc = new FakeDoc();
  const code = doc.add(new FakeElem(['div.code']));
  const button = doc.add(new FakeElem(['[data-copy]'], 'button'), code);
  button.textContent = label;
  const pre = doc.add(new FakeElem([], 'pre'), code);
  pre.textContent = text;
  return { doc, button, pre };
}

function timers(): { later: (fn: () => void, ms: number) => unknown; due: { fn: () => void; ms: number }[] } {
  const due: { fn: () => void; ms: number }[] = [];
  return { later: (fn, ms) => due.push({ fn, ms }), due };
}

test('clicking copies the text of the block and says Copied until the timer runs out', async () => {
  const { doc, button } = block('print(1)\n');
  const written: string[] = [];
  const t = timers();
  attachCopy({ doc, writeText: (s) => (written.push(s), Promise.resolve()), later: t.later });
  button.fire('click');
  await settle();
  assert.deepEqual(written, ['print(1)\n']);
  assert.equal(button.textContent, 'Copied');
  assert.deepEqual(t.due.map((d) => d.ms), [SHOWN_MS]);
  t.due[0]?.fn();
  assert.equal(button.textContent, 'Copy');
});

test('a clipboard that refuses says Copy failed', async () => {
  const { doc, button } = block('x');
  const t = timers();
  attachCopy({ doc, writeText: () => Promise.reject(new Error('denied')), later: t.later });
  button.fire('click');
  await settle();
  assert.equal(button.textContent, 'Copy failed');
  t.due[0]?.fn();
  assert.equal(button.textContent, 'Copy');
});

test('an empty block copies the empty string, and a button with no label is restored to Copy', async () => {
  const { doc, button } = block(null, null);
  const written: string[] = [];
  const t = timers();
  attachCopy({ doc, writeText: (s) => (written.push(s), Promise.resolve()), later: t.later });
  button.fire('click');
  await settle();
  assert.deepEqual(written, ['']);
  t.due[0]?.fn();
  assert.equal(button.textContent, 'Copy');
});

test('without a clipboard the buttons are hidden', () => {
  const { doc, button } = block('x');
  attachCopy({ doc, later: timers().later });
  assert.equal(button.hidden, true);
  assert.equal(button.listeners.size, 0);
});

test('a button with no block after it copies nothing', async () => {
  const doc = new FakeDoc();
  const button = doc.add(new FakeElem(['[data-copy]'], 'button'));
  const written: string[] = [];
  attachCopy({ doc, writeText: (s) => (written.push(s), Promise.resolve()), later: timers().later });
  button.fire('click');
  await settle();
  assert.deepEqual(written, []);
});

import assert from 'node:assert/strict';
import test from 'node:test';

import { FakeDoc, FakeElem } from './fake_dom.ts';
import { attachFilters, categoryOf, visible } from './filter.ts';

test('categoryOf reads the percent-encoded category of the fragment', () => {
  assert.equal(categoryOf('#category=Read%20and%20write'), 'Read and write');
  assert.equal(categoryOf('#category=Aggregate'), 'Aggregate');
});

test('categoryOf is "" for no fragment, another fragment, an empty category or a broken encoding', () => {
  assert.equal(categoryOf(''), '');
  assert.equal(categoryOf('#top'), '');
  assert.equal(categoryOf('#category='), '');
  assert.equal(categoryOf('#category=%E0%A4%A'), '');
});

test('visible needs the category, when one is picked, and every word of the query', () => {
  const row = { category: 'Read', text: 'How do I read a CSV file?' };
  assert.equal(visible(row, '', ''), true);
  assert.equal(visible(row, 'Read', 'CSV'), true);
  assert.equal(visible(row, 'Read', 'csv json'), false);
  assert.equal(visible(row, 'Write', ''), false);
});

function catalogue(): { doc: FakeDoc; input: FakeElem; rows: FakeElem[]; chips: FakeElem[] } {
  const doc = new FakeDoc();
  const group = doc.add(new FakeElem(['[data-filters]']));
  const input = doc.add(new FakeElem(['[data-filter]'], 'input'), group);
  const chips = ['', 'Read', 'Write'].map((c) => {
    const chip = doc.add(new FakeElem(['[data-filters] button[data-category]'], 'button'), group);
    chip.dataset['category'] = c;
    return chip;
  });
  const table = doc.add(new FakeElem(['table[data-catalogue]'], 'table'));
  const rows = [
    ['Read', 'How do I read a CSV file?'],
    ['Write', 'How do I write a CSV file?'],
    ['Read', 'How do I read a JSON file?'],
  ].map(([c, t]) => {
    const row = doc.add(new FakeElem(['[data-example]'], 'tr'), table);
    row.dataset['category'] = c;
    row.textContent = t ?? null;
    return row;
  });
  return { doc, input, rows, chips };
}

const shown = (rows: FakeElem[]): boolean[] => rows.map((r) => !r.hidden);
const pressed = (chips: FakeElem[]): (string | undefined)[] => chips.map((c) => c.attributes['aria-pressed']);

test('all rows show and All is pressed when no category is picked', () => {
  const { doc, rows, chips } = catalogue();
  attachFilters(doc, '');
  assert.deepEqual(shown(rows), [true, true, true]);
  assert.deepEqual(pressed(chips), ['true', 'false', 'false']);
});

test('the fragment picks a category on load', () => {
  const { doc, rows, chips } = catalogue();
  attachFilters(doc, '#category=Write');
  assert.deepEqual(shown(rows), [false, true, false]);
  assert.deepEqual(pressed(chips), ['false', 'false', 'true']);
});

test('a fragment naming no category shows all', () => {
  const { doc, rows } = catalogue();
  attachFilters(doc, '#category=Nothing');
  assert.deepEqual(shown(rows), [true, true, true]);
});

test('clicking a category button filters the rows and presses it', () => {
  const { doc, rows, chips } = catalogue();
  attachFilters(doc, '');
  chips[1]?.fire('click');
  assert.deepEqual(shown(rows), [true, false, true]);
  assert.deepEqual(pressed(chips), ['false', 'true', 'false']);
  chips[0]?.fire('click');
  assert.deepEqual(shown(rows), [true, true, true]);
});

test('typing filters the rows by their text, within the category', () => {
  const { doc, input, rows, chips } = catalogue();
  attachFilters(doc, '');
  input.value = 'JSON';
  input.fire('input');
  assert.deepEqual(shown(rows), [false, false, true]);
  chips[2]?.fire('click');
  assert.deepEqual(shown(rows), [false, false, false]);
});

test('typing also matches the words of the example\'s code, beside its question', () => {
  const { doc, input, rows } = catalogue();
  rows[1]!.dataset['words'] = 'write_parquet to_arrow';
  attachFilters(doc, '');
  input.value = 'parquet';
  input.fire('input');
  assert.deepEqual(shown(rows), [false, true, false]);
  input.value = 'write parquet';
  input.fire('input');
  assert.deepEqual(shown(rows), [false, true, false]);
  input.value = 'read parquet';
  input.fire('input');
  assert.deepEqual(shown(rows), [false, false, false]);
});

test('a row or button with no data and no text counts as category "" and empty text', () => {
  const doc = new FakeDoc();
  const input = doc.add(new FakeElem(['[data-filter]'], 'input'));
  const chip = doc.add(new FakeElem(['[data-filters] button[data-category]'], 'button'));
  const row = doc.add(new FakeElem(['[data-example]'], 'tr'));
  attachFilters(doc, '');
  assert.equal(row.hidden, false);
  assert.equal(chip.attributes['aria-pressed'], 'true');
  chip.fire('click');
  input.value = 'x';
  input.fire('input');
  assert.equal(row.hidden, true);
});

test('a page without entries, or without the filter box, is left alone', () => {
  const none = new FakeDoc();
  attachFilters(none, '');
  assert.equal(none.root.children.length, 0);
  const noBox = new FakeDoc();
  const row = noBox.add(new FakeElem(['[data-example]'], 'tr'));
  row.hidden = true;
  attachFilters(noBox, '');
  assert.equal(row.hidden, true);
  const noRows = new FakeDoc();
  const input = noRows.add(new FakeElem(['[data-filter]'], 'input'));
  attachFilters(noRows, '');
  assert.equal(input.listeners.size, 0);
});

import assert from 'node:assert/strict';
import test from 'node:test';

test('site.js started where there is no page does nothing', async () => {
  assert.equal('document' in globalThis, false);
  await import('./main.ts');
});

// bindSource over the stand-in of ABI 1.14 (tests/fake_sql.c built as
// :fake_v1_14), which exports komira_bind_source and not
// komira_bound_source (1.15): the call throws naming the call it lacks and
// both versions, before anything is sealed or bound.
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import path from 'node:path';
import test from 'node:test';

const here = import.meta.dirname;
const addon = createRequire(import.meta.url)(path.join(here, 'komira_addon.node'));
const LIBRARY = path.join(here, 'fake', 'libkomira_fake_v1_14.so');
addon.load(LIBRARY);

test('bindSource on a library of ABI 1.14 throws KOMIRA_ABI_TOO_OLD naming komira_bound_source, and seals and binds nothing', async () => {
  const s = addon.newSession();
  try {
    assert.throws(() => addon.bindSource(s, 't', Buffer.from('wire'), { kind: 1, name: 'lake', fields: [[1, 'value']] }), {
      code: 'KOMIRA_ABI_TOO_OLD',
      message: `komira_bound_source needs libkomira ABI version 1.15; the library at ${LIBRARY} is 1.14`,
    });
    const err = await addon.planStream(s, Buffer.from('journal')).then(() => assert.fail('the journal was not refused'), (e) => e);
    assert.equal(err.lastError, '');
  } finally {
    await addon.freeSession(s);
  }
});

// The calls a frame needs over a library of ABI 1.9 (tests/fake_sql.c built
// as :fake_sql): komira_plan_stream (1.8) and the CSV and JSON bindings (1.1)
// are there and answer; komira_parquet_source (1.11) and
// komira_plan_stream_run (1.12) and komira_bound_source (1.15) are not, and the credential calls are not
// exported by this stand-in, so each call that needs one throws naming the
// version it needs and the library's, before anything is queued.
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import path from 'node:path';
import test from 'node:test';

const here = import.meta.dirname;
const addon = createRequire(import.meta.url)(path.join(here, 'komira_addon.node'));
const LIBRARY = path.join(here, 'fake', 'libkomira_fake_sql.so');
addon.load(LIBRARY);

test('a library of ABI 1.9 runs a plan and answers the CSV and JSON bindings', async () => {
  const s = addon.newSession();
  try {
    const result = await addon.planStream(s, Buffer.from('SELECT nothing'));
    assert.deepEqual(addon.arrowSchema(result).children.map((c) => c.name), ['n']);
    assert.equal(addon.arrowNextBatch(result), null);
    addon.arrowClose(result);
    assert.equal((await addon.csvBinding(s, '/in/a.csv', 59, false, false)).toString(), 'csv:/in/a.csv:;:0:0');
    assert.equal((await addon.jsonBinding(s, '/in/c.ndjson')).toString(), 'json:/in/c.ndjson');
  } finally {
    await addon.freeSession(s);
  }
});

test('the calls a library of ABI 1.9 lacks throw KOMIRA_ABI_TOO_OLD naming both versions', async () => {
  const s = addon.newSession();
  try {
    assert.throws(() => addon.planStreamRun(s, Buffer.from('SELECT rows')), {
      code: 'KOMIRA_ABI_TOO_OLD',
      message: `komira_plan_stream_run needs libkomira ABI version 1.12; the library at ${LIBRARY} is 1.9`,
    });
    assert.throws(() => addon.parquetSource(s, '/lake', 0), {
      code: 'KOMIRA_ABI_TOO_OLD',
      message: `komira_parquet_source needs libkomira ABI version 1.11; the library at ${LIBRARY} is 1.9`,
    });
    assert.throws(() => addon.bindSource(s, 't', Buffer.from(''), null), {
      code: 'KOMIRA_ABI_TOO_OLD',
      message: `komira_bound_source needs libkomira ABI version 1.15; the library at ${LIBRARY} is 1.9`,
    });
    assert.throws(() => addon.sealCredential(s, { kind: 1, name: 'x', fields: [] }), {
      code: 'KOMIRA_ABI_TOO_OLD',
      message: `komira_credential_add needs libkomira ABI version 1.2; the library at ${LIBRARY} is 1.9 and does not export it`,
    });
    // Nothing was queued: the session takes its next call.
    assert.equal((await addon.jsonBinding(s, '/x')).toString(), 'json:/x');
  } finally {
    await addon.freeSession(s);
  }
});

// load(): the addon opens libkomira from the path it is given, checks the ABI
// major version, and says why when it cannot. A node --test file is its own
// process, and the addon holds one library per process, so the refusals come
// first (each leaves the addon unloaded) and the good load last.
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import path from 'node:path';
import test from 'node:test';

const here = import.meta.dirname;
const addon = createRequire(import.meta.url)(path.join(here, 'komira_addon.node'));
const REAL = path.join(here, 'libkomira', 'libkomira.so');
const fake = (name) => path.join(here, 'fake', name);

test('the addon exposes exactly its calls', () => {
  assert.deepEqual(Object.keys(addon).sort(), [
    'abiVersion',
    'addSqlBinding',
    'arrowClose',
    'arrowNextBatch',
    'arrowSchema',
    'bindSource',
    'csvBinding',
    'freeSession',
    'importArrowStream',
    'jsonBinding',
    'load',
    'newSession',
    'parquetSchema',
    'parquetSource',
    'planRender',
    'planStream',
    'planStreamRun',
    'registerParquet',
    'sealCredential',
    'sessionStats',
    'sql',
  ]);
});

test('before load, every call that needs the library says it is not loaded', () => {
  for (const call of [
    () => addon.abiVersion(),
    () => addon.newSession(),
    () => addon.sql(null, 'SELECT 1'),
    () => addon.planStreamRun(null, new Uint8Array()),
  ]) {
    assert.throws(call, { code: 'KOMIRA_NOT_LOADED', message: /not loaded/ });
  }
});

test('load refuses a path that is not a string, and one with a NUL byte', () => {
  assert.throws(() => addon.load(42), { name: 'TypeError', code: 'KOMIRA_ARG' });
  assert.throws(() => addon.load(`${REAL}\0.so`), { name: 'TypeError', code: 'KOMIRA_ARG', message: /NUL/ });
  assert.throws(() => addon.load(), { name: 'TypeError', code: 'KOMIRA_ARG' });
});

test('a path with no library is a load failure that carries the loader message', () => {
  assert.throws(() => addon.load(path.join(here, 'no_such_dir', 'libkomira.so')), {
    code: 'KOMIRA_LOAD_FAILED',
    message: /cannot load libkomira: .*no_such_dir/,
  });
});

test('a library of ABI major 2 is refused with its version', () => {
  assert.throws(() => addon.load(fake('libkomira_fake_v2.so')), {
    code: 'KOMIRA_ABI_MISMATCH',
    message: /ABI version 2\.0; this addon needs major 1/,
  });
});

test('a library of ABI major 0 is refused with its version', () => {
  assert.throws(() => addon.load(fake('libkomira_fake_v0.so')), {
    code: 'KOMIRA_ABI_MISMATCH',
    message: /ABI version 0\.999; this addon needs major 1/,
  });
});

test('a library without komira_plan_render names the missing symbol', () => {
  assert.throws(() => addon.load(fake('libkomira_fake_no_render.so')), {
    code: 'KOMIRA_MISSING_SYMBOL',
    message: /no symbol komira_plan_render/,
  });
});

test('a library whose minor promises komira_sql_stream (1.3) and lacks it names the missing symbol', () => {
  assert.throws(() => addon.load(fake('libkomira_fake_v1_3_no_sql.so')), {
    code: 'KOMIRA_MISSING_SYMBOL',
    message: 'libkomira has no symbol komira_sql_stream',
  });
});

test('a library whose minor promises komira_ctx_new_with_options (1.4) and lacks it names the missing symbol', () => {
  assert.throws(() => addon.load(fake('libkomira_fake_v1_4_no_options.so')), {
    code: 'KOMIRA_MISSING_SYMBOL',
    message: 'libkomira has no symbol komira_ctx_new_with_options',
  });
});

test('a library whose minor promises komira_last_error_code (1.7) and lacks it names the missing symbol', () => {
  assert.throws(() => addon.load(fake('libkomira_fake_v1_7_no_codes.so')), {
    code: 'KOMIRA_MISSING_SYMBOL',
    message: 'libkomira has no symbol komira_last_error_code',
  });
});

test('a library without komira_csv_binding or komira_json_binding (1.1) names the missing symbol', () => {
  assert.throws(() => addon.load(fake('libkomira_fake_no_csv_binding.so')), {
    code: 'KOMIRA_MISSING_SYMBOL',
    message: 'libkomira has no symbol komira_csv_binding',
  });
  assert.throws(() => addon.load(fake('libkomira_fake_no_json_binding.so')), {
    code: 'KOMIRA_MISSING_SYMBOL',
    message: 'libkomira has no symbol komira_json_binding',
  });
});

test('a library whose minor promises komira_plan_stream (1.8) and lacks it names the missing symbol', () => {
  assert.throws(() => addon.load(fake('libkomira_fake_v1_8_no_plan.so')), {
    code: 'KOMIRA_MISSING_SYMBOL',
    message: 'libkomira has no symbol komira_plan_stream',
  });
});

test('a library whose minor promises komira_parquet_source (1.11) and lacks it names the missing symbol', () => {
  assert.throws(() => addon.load(fake('libkomira_fake_v1_11_no_source.so')), {
    code: 'KOMIRA_MISSING_SYMBOL',
    message: 'libkomira has no symbol komira_parquet_source',
  });
});

test('a library whose minor promises komira_plan_stream_run (1.12) and lacks it names the missing symbol', () => {
  assert.throws(() => addon.load(fake('libkomira_fake_v1_12_no_run.so')), {
    code: 'KOMIRA_MISSING_SYMBOL',
    message: 'libkomira has no symbol komira_plan_stream_run',
  });
});

test('a library whose minor promises komira_bound_source (1.15) and lacks it names the missing symbol', () => {
  assert.throws(() => addon.load(fake('libkomira_fake_v1_15_no_bound.so')), {
    code: 'KOMIRA_MISSING_SYMBOL',
    message: 'libkomira has no symbol komira_bound_source',
  });
});

test('after the refusals the addon is still unloaded', () => {
  assert.throws(() => addon.abiVersion(), { code: 'KOMIRA_NOT_LOADED' });
});

test('the real library loads, reports ABI 1.15, and loading it again is a no-op', () => {
  assert.equal(addon.load(REAL), undefined);
  assert.equal(addon.abiVersion(), 1015);
  assert.equal(addon.load(REAL), undefined);
  assert.equal(addon.abiVersion(), 1015);
});

test('another path is refused once a library is loaded', () => {
  assert.throws(() => addon.load(fake('libkomira_fake_v2.so')), { code: 'KOMIRA_LOADED' });
  assert.equal(addon.abiVersion(), 1015);
});

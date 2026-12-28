// The calls a frame needs, over the stand-in of ABI 1.12 (tests/fake_sql.c
// built as :fake_plan): a plan run to an Arrow result, a plan run under a run
// handle that an AbortSignal cancels and whose progress a callback reads, the
// source bindings of Parquet, CSV and JSON files, and a credential sealed on
// the session. The stand-in reads a plan's bytes as text and answers by it;
// its journal (the plan "journal") holds the credential and run handle calls.
import assert from 'node:assert/strict';
import { getEventListeners } from 'node:events';
import { createRequire } from 'node:module';
import path from 'node:path';
import test from 'node:test';

const here = import.meta.dirname;
const addon = createRequire(import.meta.url)(path.join(here, 'komira_addon.node'));
addon.load(path.join(here, 'fake', 'libkomira_fake_plan.so'));

const plan = (text) => Buffer.from(text);

// The rows of a drained result, every batch's column n, then the result closed.
function rowsOf(result) {
  const schema = addon.arrowSchema(result);
  assert.deepEqual(schema.children.map((c) => c.name), ['n']);
  const lengths = [];
  for (let batch = addon.arrowNextBatch(result); batch !== null; batch = addon.arrowNextBatch(result)) {
    lengths.push(batch.length);
  }
  addon.arrowClose(result);
  return lengths;
}

// The stand-in's journal of credential and run handle calls since the last
// read, which this read empties.
async function journal(s) {
  const err = await addon.planStream(s, plan('journal')).then(() => assert.fail('the journal was not refused'), (e) => e);
  return err.lastError;
}

async function withSession(body) {
  const s = addon.newSession();
  try {
    await journal(s);
    await body(s);
  } finally {
    await addon.freeSession(s);
  }
}

test('abiVersion is 1.12', () => {
  assert.equal(addon.abiVersion(), 1012);
});

test('planStream resolves to the drained Arrow result of the plan', async () => {
  await withSession(async (s) => {
    assert.deepEqual(rowsOf(await addon.planStream(s, plan('SELECT rows'))), [2, 1]);
    assert.deepEqual(rowsOf(await addon.planStream(s, plan('SELECT nothing'))), []);
    // A view with an offset: only its bytes are the plan.
    const backing = new Uint8Array(13);
    backing.set(Buffer.from('xxSELECT rows'));
    const view = new Uint8Array(backing.buffer, 2, 11);
    assert.deepEqual(rowsOf(await addon.planStream(s, view)), [2, 1]);
  });
});

test('planStream rejects a refused plan with its status, last error, code and step', async () => {
  await withSession(async (s) => {
    await assert.rejects(addon.planStream(s, plan('refuse PLAN_WIRE_UDFS_DROPPED 0')), {
      status: -3,
      code: 'KOMIRA_ERR_ENGINE',
      message: 'komira_plan_stream failed (status -3): refuse PLAN_WIRE_UDFS_DROPPED 0',
      lastError: 'refuse PLAN_WIRE_UDFS_DROPPED 0',
      lastErrorCode: 'PLAN_WIRE_UDFS_DROPPED',
      lastErrorStep: 0,
    });
    // An empty plan reaches the library as bytes, not as a NULL argument.
    await assert.rejects(addon.planStream(s, new Uint8Array()), {
      status: -3,
      lastError: 'parse: the stand-in answers no such query',
    });
    // A stream whose get_next fails rejects with the drain's error.
    await assert.rejects(addon.planStream(s, plan('SELECT next fails')), {
      code: 'KOMIRA_ARROW_STREAM',
      lastError: 'stand-in: the batch cannot be read',
    });
    // The session takes its next call.
    assert.deepEqual(rowsOf(await addon.planStream(s, plan('SELECT rows'))), [2, 1]);
  });
});

test('planStreamRun runs a plan under a run handle of its own, freed once it settles', async () => {
  await withSession(async (s) => {
    assert.deepEqual(rowsOf(await addon.planStreamRun(s, plan('SELECT rows'))), [2, 1]);
    assert.deepEqual(rowsOf(await addon.planStreamRun(s, plan('SELECT rows'), null, null)), [2, 1]);
    await assert.rejects(addon.planStreamRun(s, plan('refuse - 2')), {
      status: -3,
      message: 'komira_plan_stream_run failed (status -3): refuse - 2',
      lastErrorCode: '',
      lastErrorStep: 2,
    });
    assert.equal(await journal(s), 'run made 1;run freed 1;run made 2;run freed 2;run made 3;run freed 3;');
  });
});

test('an abort while the plan runs cancels it: status -6 with the cancelled code and step, and the session goes on', async () => {
  await withSession(async (s) => {
    const controller = new AbortController();
    let running;
    const started = new Promise((resolve) => (running = resolve));
    const call = addon.planStreamRun(s, plan('wait'), controller.signal, (done, total) => running([done, total]));
    // The run reports its first progress from inside the library; the abort comes after.
    assert.deepEqual(await started, [1, 3]);
    assert.equal(getEventListeners(controller.signal, 'abort').length, 1);
    controller.abort();
    await assert.rejects(call, {
      status: -6,
      code: 'KOMIRA_ERR_CANCELLED',
      message: "komira_plan_stream_run failed (status -6): QUERY_CANCELLED: execute: the stand-in's run was cancelled",
      lastErrorCode: 'QUERY_CANCELLED',
      lastErrorStep: 5,
    });
    assert.equal(getEventListeners(controller.signal, 'abort').length, 0);
    assert.deepEqual(rowsOf(await addon.planStream(s, plan('SELECT rows'))), [2, 1]);
    assert.equal(await journal(s), 'run made 1;run freed 1;');
  });
});

test('an abort with no progress callback cancels the run wherever it is', async () => {
  await withSession(async (s) => {
    const controller = new AbortController();
    const call = addon.planStreamRun(s, plan('wait'), controller.signal);
    controller.abort();
    await assert.rejects(call, { status: -6, code: 'KOMIRA_ERR_CANCELLED' });
  });
});

test('a signal already aborted cancels the run before it starts; a plan refused before it runs keeps its refusal', async () => {
  await withSession(async (s) => {
    const signal = AbortSignal.abort();
    await assert.rejects(addon.planStreamRun(s, plan('SELECT rows'), signal), { status: -6, lastErrorCode: 'QUERY_CANCELLED' });
    await assert.rejects(addon.planStreamRun(s, plan('refuse SQL_SYNTAX_ERROR 1'), signal), {
      status: -3,
      lastErrorCode: 'SQL_SYNTAX_ERROR',
      lastErrorStep: 1,
    });
    // An aborted signal gets no listener.
    assert.equal(getEventListeners(signal, 'abort').length, 0);
    assert.equal(await journal(s), 'run made 1;run freed 1;run made 2;run freed 2;');
  });
});

test('an abort after the call settled does nothing, and its listener is gone', async () => {
  await withSession(async (s) => {
    const controller = new AbortController();
    assert.deepEqual(rowsOf(await addon.planStreamRun(s, plan('SELECT rows'), controller.signal)), [2, 1]);
    assert.equal(getEventListeners(controller.signal, 'abort').length, 0);
    controller.abort();
    assert.deepEqual(rowsOf(await addon.planStreamRun(s, plan('SELECT rows'))), [2, 1]);
  });
});

test('the progress callback gets the run final reading once before the promise settles, and never 0 of 0', async () => {
  await withSession(async (s) => {
    const seen = [];
    const result = await addon.planStreamRun(s, plan('SELECT rows'), undefined, (done, total) => seen.push([done, total]));
    assert.deepEqual(seen, [[2, 2]]);
    assert.deepEqual(rowsOf(result), [2, 1]);
    // A refused run reads 0 of 0 throughout: no call.
    const none = [];
    await assert.rejects(addon.planStreamRun(s, plan('refuse - 2'), null, (d, t) => none.push([d, t])), { status: -3 });
    assert.deepEqual(none, []);
  });
});

test('a progress callback that throws cancels the run, and the call rejects with what it threw', async () => {
  await withSession(async (s) => {
    const thrown = new Error('stop here');
    let calls = 0;
    const call = addon.planStreamRun(s, plan('wait'), null, () => {
      calls++;
      throw thrown;
    });
    await assert.rejects(call, (err) => err === thrown);
    assert.equal(calls, 1);
    assert.equal(await journal(s), 'run made 1;run freed 1;');
    // The session takes its next call.
    assert.deepEqual(rowsOf(await addon.planStream(s, plan('SELECT rows'))), [2, 1]);
  });
});

test('a progress callback that throws on the final reading rejects the call, and the answer is dropped', async () => {
  await withSession(async (s) => {
    const thrown = new RangeError('no more');
    await assert.rejects(
      addon.planStreamRun(s, plan('SELECT rows'), null, () => {
        throw thrown;
      }),
      (err) => err === thrown,
    );
    assert.equal(await journal(s), 'run made 1;run freed 1;');
  });
});

test('a progress callback that throws a value that is not an object rejects the call with that value', async () => {
  await withSession(async (s) => {
    for (const value of ['stop', 7, undefined]) {
      await assert.rejects(
        addon.planStreamRun(s, plan('wait'), null, () => {
          throw value;
        }),
        (err) => err === value,
      );
    }
    assert.equal(await journal(s), 'run made 1;run freed 1;run made 2;run freed 2;run made 3;run freed 3;');
  });
});

test('parquetSource, csvBinding and jsonBinding pass their arguments and resolve to the bytes the library answers', async () => {
  await withSession(async (s) => {
    const text = async (p) => {
      const bytes = await p;
      assert.ok(Buffer.isBuffer(bytes));
      return bytes.toString();
    };
    assert.equal(await text(addon.parquetSource(s, '/lake/*.parquet', 0)), 'parquet:/lake/*.parquet:0');
    assert.equal(await text(addon.parquetSource(s, '/lake', 2)), 'parquet:/lake:2');
    assert.equal(await text(addon.csvBinding(s, '/in/a.csv', 44, true, false)), 'csv:/in/a.csv:,:1:0');
    assert.equal(await text(addon.csvBinding(s, '/in/b.tsv', 9, false, true)), 'csv:/in/b.tsv:\t:0:1');
    assert.equal(await text(addon.jsonBinding(s, '/in/c.ndjson')), 'json:/in/c.ndjson');
  });
});

test('a source call the library refuses rejects naming the call, with the last error, code and step', async () => {
  await withSession(async (s) => {
    const refusal = 'refuse PARQUET_GLOB_NO_MATCH 2';
    for (const [call, op] of [
      [() => addon.parquetSource(s, refusal, 0), 'komira_parquet_source'],
      [() => addon.csvBinding(s, refusal, 44, true, false), 'komira_csv_binding'],
      [() => addon.jsonBinding(s, refusal), 'komira_json_binding'],
    ]) {
      await assert.rejects(call(), {
        status: -3,
        message: `${op} failed (status -3): ${refusal}`,
        lastErrorCode: 'PARQUET_GLOB_NO_MATCH',
        lastErrorStep: 2,
      });
    }
  });
});

test('sealCredential adds, sets each field and seals in the session scope, in order, passing no value to the journal', async () => {
  await withSession(async (s) => {
    const SECRET = 'not-a-real-secret-value';
    assert.equal(await addon.sealCredential(s, { kind: 1, name: 'lake', fields: [[1, 'AKIDEXAMPLE'], [2, SECRET]] }), undefined);
    assert.equal(await addon.sealCredential(s, { kind: 7, name: 'token-only', fields: [] }), undefined);
    assert.equal(await journal(s), 'add 1 lake 1;set 1 1 11;set 1 2 23;seal 1 1;add 7 token-only 2;seal 2 1;');
  });
});

test('bindSource on a library of ABI 1.12 throws KOMIRA_ABI_TOO_OLD naming both versions, and seals nothing', async () => {
  await withSession(async (s) => {
    assert.throws(() => addon.bindSource(s, 't', Buffer.from(''), { kind: 1, name: 'lake', fields: [[1, 'value']] }), {
      code: 'KOMIRA_ABI_TOO_OLD',
      message: `komira_bound_source needs libkomira ABI version 1.15; the library at ${path.join(here, 'fake', 'libkomira_fake_plan.so')} is 1.12`,
    });
    assert.equal(await journal(s), '');
  });
});

test('sealCredential rejects naming the call that failed, and quotes no value', async () => {
  await withSession(async (s) => {
    const SECRET = 'not-a-real-secret-value';
    const failed = async (credential) => {
      const err = await addon.sealCredential(s, credential).then(() => assert.fail('not refused'), (e) => e);
      assert.equal(err.message.includes(SECRET), false, err.message);
      return [err.message, err.lastErrorCode, err.lastErrorStep];
    };
    assert.deepEqual(await failed({ kind: 1, name: 'refuse CREDENTIALS_INVALID 2', fields: [[2, SECRET]] }), [
      'komira_credential_add failed (status -3): refuse CREDENTIALS_INVALID 2',
      'CREDENTIALS_INVALID',
      2,
    ]);
    assert.deepEqual(await failed({ kind: 1, name: 'x', fields: [[2, SECRET], [99, SECRET]] }), [
      'komira_credential_set failed (status -3): bind: the stand-in refuses field 99',
      'CREDENTIAL_FIELD_UNKNOWN',
      2,
    ]);
    assert.deepEqual(await failed({ kind: 98, name: 'y', fields: [[2, SECRET]] }), [
      'komira_credential_seal failed (status -3): bind: the stand-in refuses to seal kind 98',
      'CREDENTIAL_KIND_UNKNOWN',
      2,
    ]);
    // A refused add sets nothing; a refused set stops before the next field and the seal.
    assert.equal(await journal(s), 'add 1 x 1;set 1 2 23;add 98 y 2;set 2 2 23;');
  });
});

test('the new calls refuse arguments of the wrong kind with a TypeError before anything is queued', async () => {
  const s = addon.newSession();
  const cred = { kind: 1, name: 'x', fields: [] };
  const cases = [
    [() => addon.planStream(s, 'SELECT rows'), 'the plan must be a Uint8Array'],
    [() => addon.planStream(s, [1, 2]), 'the plan must be a Uint8Array'],
    [() => addon.planStreamRun(s, 'wait'), 'the plan must be a Uint8Array'],
    [() => addon.planStreamRun(s, plan('wait'), {}), 'the signal must be an AbortSignal, null or undefined'],
    [() => addon.planStreamRun(s, plan('wait'), 'abort'), 'the signal must be an AbortSignal, null or undefined'],
    [() => addon.planStreamRun(s, plan('wait'), null, 5), 'the progress callback must be a function, null or undefined'],
    [() => addon.parquetSource(s, 5, 0), 'path must be a string'],
    [() => addon.parquetSource(s, '/a\0b', 0), 'path must not contain a NUL byte'],
    [() => addon.parquetSource(s, '/a', '0'), 'the Hive partitioning mode must be an integer number'],
    [() => addon.parquetSource(s, '/a', 0.5), 'the Hive partitioning mode must be an integer number'],
    [() => addon.csvBinding(s, '/a', ',', true, false), 'the delimiter must be an integer from 0 to 255'],
    [() => addon.csvBinding(s, '/a', 256, true, false), 'the delimiter must be an integer from 0 to 255'],
    [() => addon.csvBinding(s, '/a', -1, true, false), 'the delimiter must be an integer from 0 to 255'],
    [() => addon.csvBinding(s, '/a', 44, 1, false), 'hasHeader must be a boolean'],
    [() => addon.csvBinding(s, '/a', 44, true, 'no'), 'allVarchar must be a boolean'],
    [() => addon.jsonBinding(s, null), 'path must be a string'],
    [() => addon.sealCredential(s, null), 'the credential must be an object'],
    [() => addon.sealCredential(s, 'lake'), 'the credential must be an object'],
    [() => addon.sealCredential(s, { kind: 1, name: 'x', fields: [[1, 7]] }), 'a credential value must be a string'],
    [() => addon.planStream({}, plan('SELECT rows')), 'session must be a value returned by newSession()'],
  ];
  for (const [call, message] of cases) {
    assert.throws(call, { name: 'TypeError', code: 'KOMIRA_ARG', message });
  }
  for (const call of [
    () => addon.planStream(s),
    () => addon.planStreamRun(s),
    () => addon.parquetSource(s, '/a'),
    () => addon.csvBinding(s, '/a', 44, true),
    () => addon.jsonBinding(s),
    () => addon.sealCredential(s),
  ]) {
    assert.throws(call, { name: 'TypeError', code: 'KOMIRA_ARG', message: 'too few arguments' });
  }
  await addon.freeSession(s);
  for (const call of [
    () => addon.planStream(s, plan('SELECT rows')),
    () => addon.planStreamRun(s, plan('SELECT rows')),
    () => addon.parquetSource(s, '/a', 0),
    () => addon.csvBinding(s, '/a', 44, true, false),
    () => addon.jsonBinding(s, '/a'),
    () => addon.sealCredential(s, cred),
  ]) {
    assert.throws(call, { code: 'KOMIRA_SESSION_FREED' });
  }
});

test('a wrong argument to planStreamRun makes no run handle and attaches no listener', async () => {
  await withSession(async (s) => {
    const controller = new AbortController();
    assert.throws(() => addon.planStreamRun(s, plan('wait'), controller.signal, 'not a function'), { name: 'TypeError' });
    assert.equal(getEventListeners(controller.signal, 'abort').length, 0);
    assert.equal(await journal(s), '');
  });
});

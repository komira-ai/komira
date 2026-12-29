// bindSource over the stand-in of ABI 1.15 (tests/fake_sql.c built as
// :fake_bind), which exports komira_bind_source and komira_bound_source and
// not the SQL binding call of ABI 1.10: the credential is sealed in the
// session scope, the source bound with komira_bind_source in the session
// scope under the name given, and the answer is komira_bound_source of that
// name; a refusal names the call that failed, and nothing after it is called.
// The stand-in's journal (the plan "journal") holds the credential and bind
// calls.
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import path from 'node:path';
import test from 'node:test';

const here = import.meta.dirname;
const addon = createRequire(import.meta.url)(path.join(here, 'komira_addon.node'));
addon.load(path.join(here, 'fake', 'libkomira_fake_bind.so'));

const SECRET = 'not-a-real-secret-value';

// The stand-in's journal of credential and bind calls since the last read,
// which this read empties.
async function journal(s) {
  const err = await addon.planStream(s, Buffer.from('journal')).then(() => assert.fail('the journal was not refused'), (e) => e);
  return err.lastError;
}

async function withSession(body) {
  const s = addon.newSession();
  try {
    await body(s);
  } finally {
    await addon.freeSession(s);
  }
}

test('bindSource seals the credential, binds with komira_bind_source in the session scope and answers komira_bound_source of the name', async () => {
  await withSession(async (s) => {
    const keys = { kind: 1, name: 'lake', fields: [[1, 'AKIDEXAMPLE'], [2, SECRET]] };
    const got = await addon.bindSource(s, '#frame-source-7', Buffer.from('wire!'), keys);
    assert.equal(Buffer.from(got).toString(), 'bound:#frame-source-7');
    assert.equal(await journal(s), 'add 1 lake 1;set 1 1 11;set 1 2 23;seal 1 1;bind #frame-source-7 5 1;');
  });
});

test('bindSource with no credential binds only, and an empty source is passed with its length 0', async () => {
  await withSession(async (s) => {
    assert.equal(Buffer.from(await addon.bindSource(s, 't', new Uint8Array(), null)).toString(), 'bound:t');
    // A view with an offset passes its own bytes, not the buffer's.
    const view = new TextEncoder().encode('..abc..').subarray(2, 5);
    assert.equal(Buffer.from(await addon.bindSource(s, 'u', view, null)).toString(), 'bound:u');
    assert.equal(await journal(s), 'bind t 0 1;bind u 3 1;');
  });
});

test('a refusal of bindSource names the call that failed, quotes no value, and calls nothing after it', async () => {
  await withSession(async (s) => {
    const source = Buffer.from('wire');
    const failed = async (name, src, credential) => {
      const err = await addon.bindSource(s, name, src, credential).then(() => assert.fail('not refused'), (e) => e);
      assert.equal(err.message.includes(SECRET), false, err.message);
      return [err.status, err.message, err.lastErrorCode, err.lastErrorStep, await journal(s)];
    };
    assert.deepEqual(await failed('t', source, { kind: 1, name: 'refuse CREDENTIALS_INVALID 2', fields: [[2, SECRET]] }), [
      -3,
      'komira_credential_add failed (status -3): refuse CREDENTIALS_INVALID 2',
      'CREDENTIALS_INVALID',
      2,
      '',
    ]);
    assert.deepEqual(await failed('t', source, { kind: 1, name: 'lake', fields: [[99, SECRET]] }), [
      -3,
      'komira_credential_set failed (status -3): bind: the stand-in refuses field 99',
      'CREDENTIAL_FIELD_UNKNOWN',
      2,
      'add 1 lake 1;',
    ]);
    assert.deepEqual(await failed('t', source, { kind: 98, name: 'lake', fields: [] }), [
      -3,
      'komira_credential_seal failed (status -3): bind: the stand-in refuses to seal kind 98',
      'CREDENTIAL_KIND_UNKNOWN',
      2,
      'add 98 lake 1;',
    ]);
    assert.deepEqual(await failed('t', Buffer.from('refuse BIND_SOURCE_MALFORMED 2'), { kind: 7, name: 'tok', fields: [] }), [
      -3,
      'komira_bind_source failed (status -3): refuse BIND_SOURCE_MALFORMED 2',
      'BIND_SOURCE_MALFORMED',
      2,
      'add 7 tok 1;seal 1 1;',
    ]);
    assert.deepEqual(await failed('refuse STORAGE_NOT_FOUND 2', source, null), [
      -3,
      'komira_bound_source failed (status -3): refuse STORAGE_NOT_FOUND 2',
      'STORAGE_NOT_FOUND',
      2,
      'bind refuse STORAGE_NOT_FOUND 2 4 1;',
    ]);
    // The session takes its next call.
    assert.equal(Buffer.from(await addon.bindSource(s, 't', source, null)).toString(), 'bound:t');
  });
});

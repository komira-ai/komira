// A frame's collect() and its Result against the stand-in libkomira of ABI
// 1.12 (tests/fake_sql.c, :fake_plan) whose komira_plan_stream_run answers
// the fixed answers a frame names in its scan's path: a stream of two
// batches, one of no batch, a batch that breaks the C Data Interface, a column
// of a format the package does not map, a get_next that fails, and refusals
// whose code and step the path names. What the real engine answers is held by
// package.test.ts and frame_engine.test.ts.

import assert from "node:assert/strict";
import { test } from "node:test";

import { Int32, RecordBatch, Table } from "apache-arrow";

import { KomiraError, UnsupportedOperation, type Step } from "../src/errors.ts";
import { Result, scanParquet, type LazyDataFrame } from "../src/index.ts";
import { load, loadFrom, setHost } from "../src/native.ts";
import { Session } from "../src/session.ts";
import { ADDON_FILE, LINUX_X64, fake, rejected } from "./helpers.ts";

setHost(LINUX_X64);
loadFrom(ADDON_FILE, fake("plan"), LINUX_X64);

/** The stand-in's last error for a plan it does not answer (tests/fake_sql.c). */
const FAKE_UNKNOWN_QUERY = "parse: the stand-in answers no such query";

/** The frame over the stand-in's answer `marker` (tests/fake_sql.c), on `session`. */
function answering(marker: string, session?: Session): LazyDataFrame {
  return scanParquet(`/stand-in:${marker}/t.parquet`, session === undefined ? undefined : { session });
}

/** The values of the column n of each batch. */
function batchValues(batches: RecordBatch[]): unknown[][] {
  return batches.map((b) => [...(b.getChild("n") ?? [])]);
}

test("toArrow is the whole answer: one Table of the user's apache-arrow, its batches in order", async () => {
  const s = new Session();
  const result = await answering("rows", s).collect();
  assert.ok(result instanceof Result);
  const table = await result.toArrow();
  assert.ok(table instanceof Table);
  assert.deepEqual(
    table.schema.fields.map((f) => [f.name, String(f.type), f.nullable]),
    [["n", String(new Int32()), true]],
  );
  assert.deepEqual([...(table.getChild("n") ?? [])], [1, 2, 3]);
  assert.deepEqual(batchValues(table.batches), [[1, 2], [3]]);
  await s[Symbol.asyncDispose]();
});

test("for await yields each RecordBatch in order", async () => {
  const s = new Session();
  const batches: RecordBatch[] = [];
  for await (const batch of await answering("rows", s).collect()) {
    assert.ok(batch instanceof RecordBatch);
    batches.push(batch);
  }
  assert.deepEqual(batchValues(batches), [[1, 2], [3]]);
  await s[Symbol.asyncDispose]();
});

test("a Result is read once: every read after the first rejects, whichever way each reads", async () => {
  const s = new Session();
  const readers: [string, (r: Result) => Promise<unknown>][] = [
    ["toArrow", (r) => r.toArrow()],
    ["iteration", async (r) => {
      for await (const batch of r) void batch;
    }],
  ];
  for (const [first, readFirst] of readers) {
    for (const [second, readSecond] of readers) {
      const result = await answering("rows", s).collect();
      await readFirst(result);
      assert.equal(await rejected(readSecond(result), KomiraError), "the result was already read", `${first}, ${second}`);
    }
  }
  await s[Symbol.asyncDispose]();
});

test("leaving the loop early ends the read: the Result is not read again", async () => {
  const s = new Session();
  const result = await answering("rows", s).collect();
  const seen: RecordBatch[] = [];
  for await (const batch of result) {
    seen.push(batch);
    break;
  }
  assert.deepEqual(batchValues(seen), [[1, 2]]);
  assert.equal(await rejected(result.toArrow(), KomiraError), "the result was already read");
  await s[Symbol.asyncDispose]();
});

test("an answer of no batch is an empty Table with its schema, and an iteration of nothing", async () => {
  const s = new Session();
  const table = await (await answering("nothing", s).collect()).toArrow();
  assert.deepEqual([table.numRows, table.batches.length, table.schema.fields.map((f) => f.name)], [0, 0, ["n"]]);
  const batches: RecordBatch[] = [];
  for await (const batch of await answering("nothing", s).collect()) batches.push(batch);
  assert.deepEqual(batches, []);
  await s[Symbol.asyncDispose]();
});

test("a Result reads after its session is closed", async () => {
  const s = new Session();
  const result = await answering("rows", s).collect();
  await s[Symbol.asyncDispose]();
  assert.equal(s.closed, true);
  assert.deepEqual([...((await result.toArrow()).getChild("n") ?? [])], [1, 2, 3]);
});

test("a batch that breaks the C Data Interface rejects the read with a KomiraError naming the column", async () => {
  const s = new Session();
  const message = 'column "n": format "i" has 2 buffers, the array has 1';
  const viaTable = await rejected((await answering("bad batch", s).collect()).toArrow(), KomiraError);
  assert.equal(viaTable, message);
  const iterate = async (r: Result): Promise<void> => {
    for await (const batch of r) void batch;
  };
  const failed = await iterate(await answering("bad batch", s).collect()).catch((e: unknown) => e);
  assert.ok(failed instanceof KomiraError);
  assert.deepEqual([failed.constructor, failed.message, failed.status, failed.code], [KomiraError, message, null, null]);
  await s[Symbol.asyncDispose]();
});

test("a column of an Arrow type the package does not read is refused by name, before a batch is read", async () => {
  const s = new Session();
  const message = 'column "n": Arrow format "+w:2" is not supported';
  assert.equal(await rejected((await answering("fixed list", s).collect()).toArrow(), UnsupportedOperation), message);
  const iterate = async (r: Result): Promise<void> => {
    for await (const batch of r) void batch;
  };
  assert.equal(await rejected(iterate(await answering("fixed list", s).collect()), UnsupportedOperation), message);
  await s[Symbol.asyncDispose]();
});

test("a stream whose get_next fails rejects collect with the stream's text and no status", async () => {
  const s = new Session();
  const e = await answering("next fails", s).collect().catch((err: unknown) => err);
  assert.ok(e instanceof KomiraError);
  assert.deepEqual(
    [e.constructor, e.message, e.status, e.code, e.step],
    [KomiraError, "get_next failed (status 5): stand-in: the batch cannot be read", null, null, null],
  );
  // The session takes its next query.
  assert.equal((await (await answering("rows", s).collect()).toArrow()).numRows, 3);
  await s[Symbol.asyncDispose]();
});

test("a refusal carries status -3, the engine's text, the code and step the library gives, and the class its code picks", async () => {
  const s = new Session();
  const cases: [string, typeof KomiraError, string | null, Step | null][] = [
    ["refuse SQL_SYNTAX_ERROR 1", KomiraError, "SQL_SYNTAX_ERROR", "parse"],
    ["refuse SQL_BIND_ERROR 2", KomiraError, "SQL_BIND_ERROR", "bind"],
    ["refuse OPTIMIZE_UNRESOLVED_SCALAR 3", UnsupportedOperation, "OPTIMIZE_UNRESOLVED_SCALAR", "optimize"],
    ["refuse LOWERING_WINDOW_UNSERVED 4", UnsupportedOperation, "LOWERING_WINDOW_UNSERVED", "lower"],
    ["refuse MEMORY_BUDGET_EXCEEDED 5", KomiraError, "MEMORY_BUDGET_EXCEEDED", "execute"],
    ["refuse - 5", KomiraError, null, "execute"],
    ["refuse - 0", KomiraError, null, null],
    ["refuse SOME_FUTURE_CODE 9", KomiraError, "SOME_FUTURE_CODE", null],
  ];
  for (const [query, cls, code, step] of cases) {
    const e = await answering(query, s).collect().catch((err: unknown) => err);
    assert.ok(e instanceof KomiraError, query);
    assert.deepEqual([e.constructor, e.message, e.status, e.code, e.step], [cls, query, -3, code, step]);
  }
  const unknown = await answering("unknown", s).collect().catch((err: unknown) => err);
  assert.ok(unknown instanceof KomiraError);
  assert.deepEqual([unknown.message, unknown.status, unknown.code, unknown.step], [FAKE_UNKNOWN_QUERY, -3, null, null]);
  await s[Symbol.asyncDispose]();
});

test("a refusal of the source's schema carries the engine's step, and no code when the engine gave none", async () => {
  const s = new Session();
  const e = await answering("missing", s).collect().catch((err: unknown) => err);
  assert.ok(e instanceof KomiraError);
  assert.deepEqual(
    [e.message, e.status, e.code, e.step],
    ["IO Error: the stand-in has no file", -3, null, "bind"],
  );
  await s[Symbol.asyncDispose]();
});

test("a frame given no session runs on the default session, made at its first collect and never closed", async () => {
  const stats = (): { created: number; freed: number } => load().addon.sessionStats();
  const before = stats();
  assert.equal((await (await answering("rows").collect()).toArrow()).numRows, 3);
  const after = stats();
  assert.deepEqual([after.created - before.created, after.freed - before.freed], [1, 0]);
  assert.equal(await rejected(answering("refuse - 0").collect(), KomiraError), "refuse - 0");
  assert.deepEqual(stats(), after);
});

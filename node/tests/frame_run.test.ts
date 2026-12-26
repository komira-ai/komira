// A frame's collect() against the stand-in libkomira of ABI 1.12
// (tests/fake_sql.c, :fake_plan): the plan goes through
// komira_plan_stream_run under a run handle, the progress callback reads the
// run's progress, an AbortSignal cancels the run mid-way and collect rejects
// with the cancelled status while the session takes its next call. A frame
// names the stand-in's answer in its scan's path: "stand-in:rows" answers the
// rows 1, 2 and 3 of a column n, "stand-in:wait" holds the run at 1 of 3
// segments until it is cancelled. The stand-in's Parquet schema is empty, so
// these frames scan no column. A sink, whose plan door answers one row of
// Count, rejects the stand-in's answer of three rows. What the real engine
// answers is held by frame_engine.test.ts.

import assert from "node:assert/strict";
import { test } from "node:test";

import { KomiraError, UnsupportedOperation } from "../src/errors.ts";
import { Result, Session, scanParquet } from "../src/index.ts";
import { loadFrom, setHost } from "../src/native.ts";
import { ADDON_FILE, LINUX_X64, fake, refused, rejected } from "./helpers.ts";

setHost(LINUX_X64);
loadFrom(ADDON_FILE, fake("plan"), LINUX_X64);

const ROWS = "/stand-in:rows/t.parquet";
const WAIT = "/stand-in:wait/t.parquet";

async function valuesOf(result: Result): Promise<unknown[]> {
  return [...((await result.toArrow()).getChild("n") ?? [])];
}

/** Rejects with the cancelled status, code and step. */
async function cancelled(p: Promise<unknown>): Promise<void> {
  const err = await p.then(
    () => assert.fail("the run was not cancelled"),
    (e: unknown) => e,
  );
  assert.equal((err as Error).constructor, KomiraError, String(err));
  const k = err as KomiraError;
  assert.deepEqual([k.status, k.code, k.step], [-6, "QUERY_CANCELLED", "execute"]);
}

test("collect runs the frame's plan through the plan door and resolves with its Result", async () => {
  const s = new Session();
  const result = await scanParquet(ROWS, { session: s }).collect();
  assert.ok(result instanceof Result);
  assert.deepEqual(await valuesOf(result), [1, 2, 3]);
  await s[Symbol.asyncDispose]();
});

test("a frame given no session runs on the default session", async () => {
  assert.deepEqual(await valuesOf(await scanParquet(ROWS).collect()), [1, 2, 3]);
});

test("an AbortSignal aborted during the run cancels it: collect rejects cancelled, and the session takes its next call", async () => {
  const s = new Session();
  const controller = new AbortController();
  const seen: [number, number][] = [];
  const run = scanParquet(WAIT, { session: s }).collect({
    signal: controller.signal,
    progress: (done, total) => {
      seen.push([done, total]);
      controller.abort();
    },
  });
  await cancelled(run);
  assert.deepEqual(seen[0], [1, 3]);
  assert.deepEqual(await valuesOf(await scanParquet(ROWS, { session: s }).collect()), [1, 2, 3]);
  await s[Symbol.asyncDispose]();
});

test("a signal aborted before collect cancels the run before it starts, and the session takes its next call", async () => {
  const s = new Session();
  await cancelled(scanParquet(ROWS, { session: s }).collect({ signal: AbortSignal.abort() }));
  assert.deepEqual(await valuesOf(await scanParquet(ROWS, { session: s }).collect({ signal: new AbortController().signal })), [1, 2, 3]);
  await s[Symbol.asyncDispose]();
});

test("collect refuses options of the wrong shape, and a closed session", async () => {
  const lf = scanParquet(ROWS);
  assert.equal(await rejected(lf.collect({ signal: {} as AbortSignal }), TypeError), "signal must be an AbortSignal");
  assert.equal(await rejected(lf.collect({ progress: 1 as never }), TypeError), "progress must be a function");
  await rejected(lf.collect({ colour: 1 } as never), TypeError);
  const s = new Session();
  s.close();
  await rejected(scanParquet(ROWS, { session: s }).collect(), KomiraError);
});

test("a sink whose answer is not one row of Count rejects with a KomiraError naming what the plan door answered", async () => {
  assert.equal(
    await rejected(scanParquet(ROWS).sinkParquet("/stand-in:rows/out.parquet"), KomiraError),
    "the plan door answered a write with 3 rows of the columns (n), not one row of Count",
  );
});

test("a join of frames of two sessions is refused at the call", async () => {
  const s = new Session();
  assert.equal(
    refused(() => scanParquet(ROWS, { session: s }).join(scanParquet(ROWS), { on: "n" }), UnsupportedOperation),
    "join: the other frame runs on another session than this one; frames of two sessions never meet",
  );
  await s[Symbol.asyncDispose]();
});

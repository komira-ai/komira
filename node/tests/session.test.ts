// Session against a stand-in libkomira of ABI 1.1 whose
// komira_parquet_schema fails with status -3 (KOMIRA_ERR_ENGINE) and the
// last error FAKE_ENGINE_TEXT, so the collect of every frame is refused by it:
// an engine refusal is a KomiraError carrying the status and the engine's text
// as its message, with no code and no step, which a library older than ABI 1.7
// cannot give. Arguments of the wrong type or value are TypeError or
// RangeError, raised before the library is called (the stand-in would refuse
// any call that reached it). Session options need ABI 1.4, so this library
// refuses them by both versions. Closing is idempotent.

import assert from "node:assert/strict";
import path from "node:path";
import { test } from "node:test";
import { pathToFileURL } from "node:url";

import { KomiraError } from "../src/errors.ts";
import { scanCsv, scanNdjson, scanParquet, type LazyDataFrame } from "../src/index.ts";
import { load, loadFrom, setHost } from "../src/native.ts";
import { Session } from "../src/session.ts";
import { ADDON_FILE, LINUX_X64, addonOpened, fake, refused, rejected } from "./helpers.ts";

// Every load of this file reads the planted host, never the real cpuinfo.
setHost(LINUX_X64);

/** The stand-in's last error (node/BUCK, :fake_engine_error). */
const FAKE_ENGINE_TEXT = "IO Error: the stand-in refuses every file";

/** A frame on `s` whose collect reaches the stand-in, which refuses it. */
const reaching = (s: Session, file: string | URL = "/nonexistent/t.parquet"): LazyDataFrame => scanParquet(file, { session: s });

test("session options: wrong types and values, before the library is loaded", () => {
  const cases: [unknown, ErrorConstructor, string][] = [
    [null, TypeError, "the session options must be an object"],
    [8, TypeError, "the session options must be an object"],
    [[], TypeError, "the session options must be an object"],
    [{ thread: 8 }, TypeError, 'the session options has no option "thread"; its options are threads, memoryLimit'],
    [{ threads: "8" }, TypeError, "threads must be a number"],
    [{ threads: 0 }, RangeError, "threads must be a positive integer, not 0"],
    [{ threads: 1.5 }, RangeError, "threads must be a positive integer, not 1.5"],
    [{ threads: Number.NaN }, RangeError, "threads must be a positive integer, not NaN"],
    [{ memoryLimit: -1 }, RangeError, "memoryLimit must be a positive integer, not -1"],
    [{ memoryLimit: 2 ** 53 }, RangeError, "memoryLimit must be a positive integer, not 9007199254740992"],
    [{ memoryLimit: 1n }, TypeError, "memoryLimit must be a number"],
    [{ memoryLimit: Number.POSITIVE_INFINITY }, RangeError, "memoryLimit must be a positive integer, not Infinity"],
    [{ threads: 8, memoryLimit: 0 }, RangeError, "memoryLimit must be a positive integer, not 0"],
    [{ threads: null }, TypeError, "threads must be a number"],
  ];
  for (const [options, cls, message] of cases) {
    assert.equal(refused(() => new Session(options as never), cls), message, String(options));
  }
  assert.equal(addonOpened(), false);
});

test("the stand-in loads, and an engine refusal carries its status and text, with no code or step before ABI 1.7", async () => {
  const native = loadFrom(ADDON_FILE, fake("engine_error"), LINUX_X64);
  const s = new Session({});
  const before = await reaching(s).collect().catch((e: unknown) => e);
  assert.ok(before instanceof KomiraError);
  assert.equal(before.constructor, KomiraError);
  assert.deepEqual([before.message, before.status, before.code, before.step], [FAKE_ENGINE_TEXT, -3, null, null]);
  // Options left out, or given as undefined, are the engine's defaults.
  new Session({ threads: undefined, memoryLimit: undefined }).close();
  await s[Symbol.asyncDispose]();
  // An option needs komira_ctx_new_with_options, which ABI 1.1 lacks: the
  // refusal names both versions, and no context is made.
  const stats = (): { created: number; freed: number } => native.addon.sessionStats();
  const made = stats().created;
  for (const options of [{ threads: 8 }, { memoryLimit: 1 << 30 }, { threads: 2, memoryLimit: 1 << 20 }]) {
    assert.throws(
      () => new Session(options),
      (e: unknown) => {
        assert.ok(e instanceof KomiraError);
        assert.equal(e.constructor, KomiraError);
        assert.deepEqual(
          [e.message, e.status, e.code, e.step],
          [`komira_ctx_new_with_options needs libkomira ABI version 1.4; the library at ${native.library} is 1.1`, null, null, null],
        );
        return true;
      },
    );
  }
  assert.equal(stats().created, made);
});

test("scanParquet: a wrong path is a TypeError or RangeError, and the library is not called", () => {
  const s = new Session();
  const cases: [unknown, ErrorConstructor, string][] = [
    [1, TypeError, "the path must be a string or a file: URL"],
    [Buffer.from("/x"), TypeError, "the path must be a string or a file: URL"],
    ["", RangeError, "the path is empty"],
    ["/x\0.parquet", RangeError, "the path holds a NUL byte"],
    ["/x\udc00.parquet", RangeError, "the path holds a lone surrogate, which UTF-8 cannot spell"],
    [new URL("file:///x%00.parquet"), RangeError, "the path holds a NUL byte"],
    [
      new URL("file://host.example/x.parquet"),
      RangeError,
      'the path file://host.example/x.parquet is not a file of this host: File URL host must be "localhost" or empty on linux',
    ],
  ];
  for (const [file, cls, message] of cases) {
    assert.equal(refused(() => scanParquet(file as string, { session: s }), cls), message, message);
  }
  s.close();
});

test("a file: URL and a relative path reach the library, which refuses them", async () => {
  const s = new Session();
  for (const file of [pathToFileURL("/nonexistent/t.parquet"), "t.parquet", path.join("..", "t.parquet")]) {
    assert.equal(await rejected(reaching(s, file).collect(), KomiraError), FAKE_ENGINE_TEXT);
  }
  await s[Symbol.asyncDispose]();
});

test("scanCsv and scanNdjson check their arguments before the library is called", () => {
  const s = new Session();
  const csv: [unknown[], ErrorConstructor, string][] = [
    [[2], TypeError, "the path must be a string or a file: URL"],
    [["/x.csv", "|"], TypeError, "the scanCsv options must be an object"],
    [["/x.csv", { delimiter: "|" }], TypeError, 'the scanCsv options has no option "delimiter"; its options are cloudOptions, hasHeader, sep, session'],
    [["/x.csv", { sep: 9 }], TypeError, "sep must be a string"],
    [["/x.csv", { sep: "" }], RangeError, 'sep must be one ASCII character other than NUL, not ""'],
    [["/x.csv", { sep: ";;" }], RangeError, 'sep must be one ASCII character other than NUL, not ";;"'],
    [["/x.csv", { sep: "é" }], RangeError, 'sep must be one ASCII character other than NUL, not "é"'],
    [["/x.csv", { sep: "\0" }], RangeError, 'sep must be one ASCII character other than NUL, not "\\u0000"'],
    [["/x.csv", { hasHeader: "yes" }], TypeError, "hasHeader must be a boolean"],
  ];
  for (const [args, cls, message] of csv) {
    assert.equal(refused(() => scanCsv(...(args as [string])), cls), message, message);
  }
  assert.equal(refused(() => scanNdjson("", { session: s }), RangeError), "the path is empty");
  assert.equal(refused(() => scanNdjson(new URL("file:///x%00.ndjson")), RangeError), "the path holds a NUL byte");
  s.close();
});

test("close frees the context once, and a closed session refuses every call", async () => {
  const stats = (): { created: number; freed: number } => load().addon.sessionStats();
  const before = stats();
  const s = new Session();
  assert.equal(s.closed, false);
  s.close();
  assert.equal(s.closed, true);
  s.close();
  assert.equal(s.closed, true);
  const after = stats();
  assert.deepEqual([after.created - before.created, after.freed - before.freed], [1, 1]);
  for (const call of [
    scanParquet("/x.parquet", { session: s }).collect(),
    scanCsv("/x.csv", { session: s }).collect(),
    scanNdjson("/x.ndjson", { session: s }).collect(),
    scanParquet("/x.parquet", { session: s }).sinkParquet("/y.parquet"),
  ]) {
    const e = await call.catch((err: unknown) => err);
    assert.ok(e instanceof KomiraError);
    assert.equal(e.constructor, KomiraError);
    assert.deepEqual([e.message, e.status, e.code], ["the session is closed", null, null]);
  }
  // An argument of the wrong type is still a TypeError on a closed session.
  assert.equal(refused(() => scanParquet(1 as never, { session: s }), TypeError), "the path must be a string or a file: URL");
});

test("Symbol.dispose and Symbol.asyncDispose close the session, and so do using and await using", async () => {
  const a = new Session();
  a[Symbol.dispose]();
  assert.equal(a.closed, true);
  const b = new Session();
  await b[Symbol.asyncDispose]();
  assert.equal(b.closed, true);
  let c: Session;
  {
    using s = new Session();
    c = s;
    assert.equal(c.closed, false);
  }
  assert.equal(c.closed, true);
  let d: Session;
  {
    await using s = new Session();
    d = s;
  }
  assert.equal(d.closed, true);
});

test("a call made before close still runs and settles; close refuses later calls at once", async () => {
  const stats = (): { created: number; freed: number } => load().addon.sessionStats();
  const s = new Session();
  const before = stats();
  // Queued on the session's thread before close: it runs, and the stand-in refuses it.
  const queued = reaching(s).collect();
  s.close();
  assert.equal(s.closed, true);
  assert.equal(await rejected(reaching(s, "/nonexistent/u.parquet").collect(), KomiraError), "the session is closed");
  assert.equal(await rejected(queued, KomiraError), FAKE_ENGINE_TEXT);
  // await using settles only once the context is freed, after its calls.
  let pending: Promise<unknown>;
  {
    await using u = new Session();
    pending = reaching(u).collect();
    pending.catch(() => undefined);
  }
  assert.equal(await rejected(pending, KomiraError), FAKE_ENGINE_TEXT);
  // Disposing s again closes nothing and settles once its context is freed.
  await s[Symbol.asyncDispose]();
  const after = stats();
  assert.equal(after.created - before.created, 1);
  assert.equal(after.freed - before.freed, 2);
});

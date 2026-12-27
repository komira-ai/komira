// The package as npm lays it out: the main package resolves its platform
// package by name, and loads libkomira from the self-contained native
// directory in it (//src/so:libkomira[dist]: the library and
// the Mojo runtime libraries) with nothing else on the library path; then
// the real engine reads Parquet files and runs lazy frames over them. The host is
// planted (Linux x64 with glibc, the x86-64-v3 cpuinfo fixture) so that no
// real /proc/cpuinfo is read.

import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { pathToFileURL } from "node:url";

import { Int64, Table } from "apache-arrow";

import { KomiraError } from "../src/errors.ts";
import { abiVersion, col, scanCsv, scanParquet, Session } from "../src/index.ts";
import { load, setHost } from "../src/native.ts";
import { LINUX_X64, PLATFORM_DIR, fixture, scratch } from "./helpers.ts";

setHost(LINUX_X64);

const PARQUET = fixture("two_columns.parquet");

test("the first call loads libkomira from the platform package's native directory", () => {
  // The ABI golden's `version` line (src/so/abi/komira.tsv), major * 1000 + minor.
  const line = readFileSync(fixture("komira.tsv"), "utf8").split("\n")[0] as string;
  const match = /^version\t(\d+)\.(\d+)$/.exec(line);
  assert.ok(match, line);
  assert.equal(abiVersion(), Number(match[1]) * 1000 + Number(match[2]));
  const native = load();
  assert.deepEqual([native.addonFile, native.dir, native.library], [
    path.join(PLATFORM_DIR, "komira_addon.node"),
    path.join(PLATFORM_DIR, "native"),
    path.join(PLATFORM_DIR, "native", "libkomira.so"),
  ]);
});

/** The column names of the answer of the frame over the Parquet file `file`, collected on `s`. */
async function columnsOf(s: Session, file: string | URL): Promise<string[]> {
  return (await (await scanParquet(file, { session: s }).collect()).toArrow()).schema.fields.map((f) => f.name);
}

/** The columns of two_columns.parquet, a file of no rows. */
const COLUMNS = ["i64", "s"];

test("the real library reads a Parquet file by its path and by its file: URL, and the same file twice", async () => {
  // What each frame passes the library is held by scan_args.test.ts; here the real engine opens the file.
  const s = new Session();
  assert.deepEqual(await columnsOf(s, PARQUET), COLUMNS);
  assert.deepEqual(await columnsOf(s, pathToFileURL(PARQUET)), COLUMNS);
  assert.deepEqual(await columnsOf(s, PARQUET), COLUMNS);
  await s[Symbol.asyncDispose]();
});

test("the real library makes a session with threads and memoryLimit, which takes calls and frees its context", async () => {
  const stats = (): { created: number; freed: number } => load().addon.sessionStats();
  const before = stats();
  {
    await using s = new Session({ threads: 2, memoryLimit: 1 << 20 });
    await columnsOf(s, PARQUET);
    await using one = new Session({ threads: 1 });
    await columnsOf(one, PARQUET);
  }
  const after = stats();
  assert.deepEqual([after.created - before.created, after.freed - before.freed], [2, 2]);
});

test("a relative path is resolved against the working directory when the frame is made", async () => {
  const s = new Session();
  const here = process.cwd();
  try {
    process.chdir(path.dirname(PARQUET));
    assert.deepEqual(await columnsOf(s, path.basename(PARQUET)), COLUMNS);
    process.chdir(scratch());
    const e = await columnsOf(s, path.basename(PARQUET)).catch((err: unknown) => err);
    assert.ok(e instanceof KomiraError);
    assert.equal(e.status, -3);
  } finally {
    process.chdir(here);
    await s[Symbol.asyncDispose]();
  }
});

test("the engine refusing a missing file is a KomiraError with status -3, the bind step, its code and the engine's text", async () => {
  const s = new Session();
  const missing = path.join(scratch(), "missing.parquet");
  const e = await columnsOf(s, missing).catch((err: unknown) => err);
  assert.ok(e instanceof KomiraError);
  assert.equal(e.constructor, KomiraError);
  // A schema read's refusal is at the bind step (src/so/README.md). Its
  // code and text are the ones the library's own last-error calls give for
  // the same refusal, read here through the addon on a context of its own.
  const addon = load().addon;
  const raw = addon.newSession();
  const want = (await addon.parquetSchema(raw, missing).catch((err: unknown) => err)) as {
    status: number;
    lastError: string;
    lastErrorCode: string;
    lastErrorStep: number;
  };
  await addon.freeSession(raw);
  assert.deepEqual([want.status, want.lastErrorStep], [-3, 2]);
  assert.deepEqual([e.message, e.status, e.code, e.step], [want.lastError, -3, want.lastErrorCode === "" ? null : want.lastErrorCode, "bind"]);
  // The message is the engine's last error, not the addon's wrapper of it.
  assert.ok(e.message.length > 0);
  assert.doesNotMatch(e.message, /komira_parquet_schema failed/);
  // The session is still usable after a refusal.
  assert.deepEqual(await columnsOf(s, PARQUET), COLUMNS);
  await s[Symbol.asyncDispose]();
});

test("a frame given no session uses one default session, made at the first collect and never closed", async () => {
  const stats = (): { created: number; freed: number } => load().addon.sessionStats();
  const before = stats();
  await (await scanParquet(PARQUET).collect()).toArrow();
  const after = stats();
  assert.deepEqual([after.created - before.created, after.freed - before.freed], [1, 0]);
  await (await scanParquet(PARQUET).collect()).toArrow();
  assert.deepEqual(stats(), after);
  const e = await scanParquet(path.join(scratch(), "missing.parquet")).collect().catch((err: unknown) => err);
  assert.ok(e instanceof KomiraError);
  assert.deepEqual(stats(), after);
});

/**
 * A session and a Parquet file of the BIGINT column k holding 1, 2 and 3,
 * which a frame over a CSV file wrote in a scratch directory. Resolves with
 * the session, the file and the number of rows the write answered.
 */
async function threeRows(): Promise<{ s: Session; parquet: string; written: number }> {
  const dir = scratch();
  const csv = path.join(dir, "three.csv");
  const parquet = path.join(dir, "three.parquet");
  writeFileSync(csv, "k\n1\n2\n3\n");
  const s = new Session();
  const written = await scanCsv(csv, { session: s }).sinkParquet(parquet);
  return { s, parquet, written };
}

test("a frame over a Parquet file answers its rows as an apache-arrow Table", async () => {
  const { s, parquet, written } = await threeRows();
  assert.equal(written, 3);
  const table = await (await scanParquet(parquet, { session: s }).filter(col("k").gtEq(2)).sort("k").collect()).toArrow();
  assert.ok(table instanceof Table);
  assert.deepEqual(
    table.schema.fields.map((f) => [f.name, String(f.type)]),
    [["k", String(new Int64())]],
  );
  assert.deepEqual([...(table.getChild("k") ?? [])], [2n, 3n]);
  // The same answer, batch by batch.
  const rows: unknown[] = [];
  for await (const batch of await scanParquet(parquet, { session: s }).sort("k").collect()) {
    rows.push(...(batch.getChild("k") ?? []));
  }
  assert.deepEqual(rows, [1n, 2n, 3n]);
  await s[Symbol.asyncDispose]();
});

test("an answer reads after its session is closed", async () => {
  const { s, parquet } = await threeRows();
  const result = await scanParquet(parquet, { session: s }).sort("k").collect();
  await s[Symbol.asyncDispose]();
  assert.deepEqual([...((await result.toArrow()).getChild("k") ?? [])], [1n, 2n, 3n]);
});

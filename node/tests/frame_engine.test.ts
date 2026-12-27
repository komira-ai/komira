// A frame's collect() on the real engine, loaded from the platform package as
// package.test.ts loads it: the plan the frame encodes is one the engine
// accepts (it derives each node's output schema again and refuses a plan
// whose schema differs), and its answer is the frame's. A Parquet file of one
// file, of a directory, of a glob and of Hive partitions; a CSV and an NDJSON
// file through their bindings, sorted and limited; a column the frame lacks
// and a missing file; a run cancelled by an AbortSignal, after which the
// session takes its next call; each sink's file, read back; and a join and a
// window. The answers of each verb and expression
// against DuckDB's are src/tests/e2e/ts_polars_e2e's.

import assert from "node:assert/strict";
import { copyFileSync, mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";

import type { Table } from "apache-arrow";

import { KomiraError } from "../src/errors.ts";
import { Session, col, scanCsv, scanNdjson, scanParquet, type Result } from "../src/index.ts";
import { setHost } from "../src/native.ts";
import { LINUX_X64, rejected, scratch } from "./helpers.ts";

setHost(LINUX_X64);

/** A scratch directory holding t.parquet, of k BIGINT, g VARCHAR and v DOUBLE, which the engine wrote from a CSV file. */
async function table(s: Session): Promise<{ dir: string; file: string }> {
  const dir = scratch();
  const csv = path.join(dir, "t.csv");
  const file = path.join(dir, "t.parquet");
  writeFileSync(csv, "k,g,v\n1,a,1.5\n2,a,2.5\n3,b,\n");
  await (await s.sql(`COPY (SELECT k, g, v FROM read_csv('${csv}')) TO '${file}'`)).toArrow();
  return { dir, file };
}

/** The rows of a result, each as its values, sorted by their text. */
async function rows(result: Result): Promise<string[]> {
  const t: Table = await result.toArrow();
  return t
    .toArray()
    .map((r: Record<string, unknown>) => JSON.stringify(Object.values(r), (_k, v: unknown) => (typeof v === "bigint" ? `${v}n` : v)))
    .sort();
}

test("the design's example runs on the engine: a filter under a grouped sum, 0 for a group with no values", async () => {
  const s = new Session();
  const { file } = await table(s);
  const lf = scanParquet(file, { session: s }).filter(col("k").gt(1)).groupBy("g").agg(col("v").sum());
  assert.deepEqual(await rows(await lf.collect()), ['["a",2.5]', '["b",0]']);
  const t = await (await scanParquet(file, { session: s }).select("g", col("k").mul(2).alias("k2")).collect()).toArrow();
  assert.deepEqual(t.schema.fields.map((f) => f.name), ["g", "k2"]);
  await s[Symbol.asyncDispose]();
});

test("a directory, a glob and Hive partitions are scanned as one frame", async () => {
  const s = new Session();
  const { file } = await table(s);
  const dir = scratch();
  mkdirSync(path.join(dir, "p=1"));
  mkdirSync(path.join(dir, "p=2"));
  copyFileSync(file, path.join(dir, "p=1", "a.parquet"));
  copyFileSync(file, path.join(dir, "p=2", "a.parquet"));
  const count = async (lf: ReturnType<typeof scanParquet>): Promise<string[]> => rows(await lf.select(col("k").count().alias("n")).collect());
  assert.deepEqual(await count(scanParquet(dir, { session: s, hivePartitioning: false })), ['["6n"]']);
  assert.deepEqual(await count(scanParquet(path.join(dir, "*", "*.parquet"), { session: s })), ['["6n"]']);
  const hive = await (await scanParquet(dir, { session: s, hivePartitioning: true }).collect()).toArrow();
  assert.deepEqual(hive.schema.fields.map((f) => f.name), ["k", "g", "v", "p"]);
  assert.equal(hive.numRows, 6);
  await s[Symbol.asyncDispose]();
});

/** The rows of a result, each as its values, in the result's order. */
async function ordered(result: Result): Promise<string[]> {
  const t: Table = await result.toArrow();
  return t.toArray().map((r: Record<string, unknown>) => JSON.stringify(Object.values(r), (_k, v: unknown) => (typeof v === "bigint" ? `${v}n` : v)));
}

test("a CSV and an NDJSON file are read through their bindings, and sorted and limited by the engine", async () => {
  const s = new Session();
  const dir = scratch();
  const csv = path.join(dir, "t.csv");
  writeFileSync(csv, "k;g;v\n3;b;\n1;a;1.5\n2;a;2.5\n");
  const top = scanCsv(csv, { sep: ";", session: s }).sort("k", { descending: true }).head(2);
  assert.deepEqual(await ordered(await top.collect()), ['["3n","b",null]', '["2n","a",2.5]']);
  const ndjson = path.join(dir, "t.ndjson");
  writeFileSync(ndjson, '{"k": 2, "g": null}\n{"k": 1, "g": "a"}\n{"k": 3, "g": "c"}\n');
  const kept = scanNdjson(ndjson, { session: s }).filter(col("k").gt(1)).sort("g", false, true);
  assert.deepEqual(await ordered(await kept.collect()), ['["3n","c"]', '["2n",null]']);
  await rejected(scanCsv(path.join(dir, "missing.csv"), { session: s }).collect(), KomiraError);
  await rejected(scanNdjson(path.join(dir, "missing.ndjson"), { session: s }).collect(), KomiraError);
  await s[Symbol.asyncDispose]();
});

test("a column the frame lacks rejects collect with a RangeError, and a missing file with the engine's error", async () => {
  const s = new Session();
  const { dir, file } = await table(s);
  assert.equal(
    await rejected(scanParquet(file, { session: s }).select("nosuch").collect(), RangeError),
    "no column named 'nosuch' in this frame; the frame's columns are: k, g, v",
  );
  await rejected(scanParquet(path.join(dir, "missing.parquet"), { session: s }).collect(), KomiraError);
  assert.equal((await rows(await scanParquet(file, { session: s }).collect())).length, 3);
  await s[Symbol.asyncDispose]();
});

test("an aborted collect rejects with the cancelled status, and the session takes its next call", async () => {
  const s = new Session();
  const { file } = await table(s);
  const err = await scanParquet(file, { session: s })
    .collect({ signal: AbortSignal.abort() })
    .then(
      () => assert.fail("the run was not cancelled"),
      (e: unknown) => e,
    );
  assert.ok(err instanceof KomiraError, String(err));
  assert.equal(err.status, -6);
  assert.equal(err.code, "QUERY_CANCELLED");
  const again = await scanParquet(file, { session: s }).collect();
  assert.equal((await rows(again)).length, 3);
  await s[Symbol.asyncDispose]();
});

test("each sink writes the frame's rows to its file and resolves with their number, 0 of none, which the reader of its format reads back as the frame, and replaces a file there", async () => {
  const s = new Session();
  const { dir, file } = await table(s);
  const lf = scanParquet(file, { session: s }).filter(col("k").gt(1));
  const want = await rows(await lf.collect());
  const parquet = path.join(dir, "out.parquet");
  assert.equal(await lf.sinkParquet(parquet, { compression: "snappy" }), 2);
  assert.deepEqual(await rows(await scanParquet(parquet, { session: s }).collect()), want);
  assert.equal(await scanParquet(file, { session: s }).sinkParquet(parquet), 3);
  assert.equal((await rows(await scanParquet(parquet, { session: s }).collect())).length, 3);
  const csv = path.join(dir, "out.csv");
  assert.equal(await lf.sinkCSV(csv), 2);
  assert.deepEqual(await rows(await scanCsv(csv, { session: s }).collect()), want);
  const ndjson = path.join(dir, "out.ndjson");
  assert.equal(await lf.sinkNdJson(new URL(`file://${ndjson}`)), 2);
  assert.equal(await lf.filter(col("k").gt(9)).sinkParquet(path.join(dir, "none.parquet")), 0);
  assert.deepEqual(await rows(await scanNdjson(ndjson, { session: s }).collect()), want);
  await rejected(lf.sinkParquet(path.join(dir, "no-such-dir", "out.parquet")), KomiraError);
  await s[Symbol.asyncDispose]();
});

test("a join and a window run on the engine: the two frames read the file once, and a broadcast sum is beside every row", async () => {
  const s = new Session();
  const { file } = await table(s);
  const lf = scanParquet(file, { session: s });
  const joined = lf.select("k", "g").join(lf.filter(col("v").isNotNull()).select("k", "v"), { on: "k", how: "left" });
  assert.deepEqual(await rows(await joined.collect()), ['["1n","a",1.5]', '["2n","a",2.5]', '["3n","b",null]']);
  const broadcast = lf.select("k", col("v").sum().over("g").alias("total"));
  assert.deepEqual(await rows(await broadcast.collect()), ['["1n",4]', '["2n",4]', '["3n",0]']);
  await s[Symbol.asyncDispose]();
});

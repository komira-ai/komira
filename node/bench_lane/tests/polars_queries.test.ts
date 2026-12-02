// The polars queries (queries_polars.ts, backend_polars.ts) in this process:
// every corpus key over the tiny reference, held to DuckDB's answer by the
// runner's rules, and what the SQL says about NULL and the empty input, over
// small Parquet files written here.

import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { test } from "node:test";

import pl from "nodejs-polars";

import { Refusal, rowsText } from "../convert.ts";
import { polarsBackend } from "../backend_polars.ts";
import { QUERIES, parquetScan } from "../queries_polars.ts";
import type { RunRequest } from "../worker.ts";
import { parseJson } from "./json.ts";
import { difference, loadAnswers, tablesOf } from "./reference.ts";

const ANSWERS = loadAnswers();
const KEYS = Object.keys(ANSWERS).sort();

const request = (key: string, materialize = true): RunRequest => ({ key, suite: "s", id: "i", sql: "", materialize });

test("the polars lane has a query for exactly the keys of the corpus", () => {
  assert.deepEqual(Object.keys(QUERIES).sort(), KEYS);
  assert.equal(KEYS.length, 37);
});

test("every query answers as DuckDB does over the tiny reference", async (t) => {
  const backend = polarsBackend(pl, 2);
  let dataset = "";
  for (const key of KEYS) {
    await t.test(key, async () => {
      const tables = await tablesOf(key);
      const place = tables[0]?.path.split("/").at(-2) ?? "";
      if (place !== dataset) {
        dataset = place;
        await backend.close();
        await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables });
      }
      const answer = await backend.run(request(key));
      const expected = ANSWERS[key]!;
      const rows = parseJson(rowsText(answer)) as Record<string, unknown>[];
      assert.equal(difference(expected, { row_count: answer.rowCount, types: answer.columns.map((c) => c.type) }, rows, "values"), null);
      assert.ok(rows.length > 0, "the reference answers every query with a row");
    });
  }
});

test("a key the lane has no query for is refused as no_query, whatever its spelling", async () => {
  const backend = polarsBackend(pl, 2);
  await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: [] });
  for (const key of ["tpch/q23", "h2o/q11", "clickbench/q1", "", "constructor", "__proto__", "hasOwnProperty"]) {
    await assert.rejects(backend.run(request(key)), (e: unknown) => e instanceof Refusal && e.construct === "no_query", key);
  }
});

test("prepare says what polars was given: the thread count it was set to, and that there is no memory limit", async () => {
  const backend = polarsBackend(pl, 3);
  const plain = await backend.prepare({ threads: 3, memoryLimitBytes: 0, tables: [] });
  assert.deepEqual(plain, {
    lane: "typescript",
    library: "polars",
    version: String(pl.version),
    threads: "3 (POLARS_MAX_THREADS; nodejs-polars does not report its pool size)",
    memoryLimit: "none (nodejs-polars has no memory limit)",
    compare: "values",
  });
  const asked = await backend.prepare({ threads: 3, memoryLimitBytes: 1000, tables: [] });
  assert.equal(asked.memoryLimit, "none (nodejs-polars has no memory limit; the requested 1000 bytes is not applied)");
});

test("a query over a table that was not registered fails by naming it; after close no table is registered", async () => {
  const backend = polarsBackend(pl, 2);
  await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: [] });
  await assert.rejects(backend.run(request("h2o/q1")), /the table x is not registered/);
  const dir = mkdtempSync(path.join(tmpdir(), "bench-lane-"));
  try {
    const file = path.join(dir, "x.parquet");
    pl.DataFrame({ id1: ["a"], v1: [1] }).writeParquet(file);
    await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: [{ name: "x", path: file, rows: 1 }] });
    assert.equal((await backend.run(request("h2o/q1"))).rowCount, 1);
    await backend.close();
    await assert.rejects(backend.run(request("h2o/q1")), /the table x is not registered/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

/** The rows of `key` over small tables written from `frames`. */
async function rowsOver(key: string, frames: Record<string, ReturnType<typeof pl.DataFrame>>): Promise<string> {
  const dir = mkdtempSync(path.join(tmpdir(), "bench-lane-"));
  try {
    const tables = Object.entries(frames).map(([name, frame]) => {
      const file = path.join(dir, `${name}.parquet`);
      frame.writeParquet(file);
      return { name, path: file, rows: frame.height };
    });
    const backend = polarsBackend(pl, 2);
    await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables });
    return rowsText(await backend.run(request(key)));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test("a sum over no rows is NULL, as SQL says, not polars' 0", async () => {
  const lineitem = pl.DataFrame([
    pl.Series("l_extendedprice", [100.0]),
    pl.Series("l_discount", [0.06]),
    pl.Series("l_quantity", [1.0]),
    pl.Series("l_shipdate", [3000], pl.Int32).cast(pl.Date),
  ]);
  assert.equal(await rowsOver("tpch/q6", { lineitem }), '[{"revenue":null}]');
});

test("a sum of values that are all NULL is NULL, a count of rows is not", async () => {
  const x = pl.DataFrame([
    pl.Series("id1", ["a", "a", "b"]),
    pl.Series("v1", [null, null, 2], pl.Int32),
    pl.Series("id2", ["p", "p", "q"]),
    pl.Series("id3", ["u", "u", "w"]),
    pl.Series("id4", [1, 1, 2], pl.Int32),
    pl.Series("id5", [1, 1, 2], pl.Int32),
    pl.Series("id6", [1, 1, 2], pl.Int32),
    pl.Series("v2", [1, 2, 3], pl.Int32),
    pl.Series("v3", [null, null, 1.5]),
  ]);
  const byKey = (text: string, key: string): Record<string, unknown> => {
    const rows = parseJson(text) as Record<string, unknown>[];
    return rows.find((r) => r[key] === "a" || r[key] === "p" || r[key] === "u") ?? {};
  };
  assert.deepEqual(byKey(await rowsOver("h2o/q1", { x }), "id1"), { id1: "a", v1: null });
  const q10 = (parseJson(await rowsOver("h2o/q10", { x })) as Record<string, unknown>[]).find((r) => r["id1"] === "a");
  assert.deepEqual(q10, { id1: "a", id2: "p", id3: "u", id4: 1, id5: 1, id6: 1, v3: null, count: 2 });
});

test("a correlation is NULL when no row has both values, NaN when one side is constant, as DuckDB's is", async () => {
  const x = pl.DataFrame([
    pl.Series("id2", ["a", "a", "b", "b", "c", "c"]),
    pl.Series("id4", [1, 1, 1, 1, 1, 1], pl.Int32),
    pl.Series("v1", [null, null, 1, 1, 1, 2], pl.Int32),
    pl.Series("v2", [1, 2, 1, 2, 1, 2], pl.Int32),
  ]);
  const rows = parseJson(await rowsOver("h2o/q9", { x })) as { id2: string; r2: number | null }[];
  const r2 = Object.fromEntries(rows.map((r) => [r.id2, r.r2]));
  assert.equal(r2["a"], null);
  assert.ok(Number.isNaN(r2["b"]));
  assert.ok(Math.abs((r2["c"] as number) - 1) < 1e-12);
});

test("the scan of a registered table reads decimals as Float64 and only the columns asked for", () => {
  const dir = mkdtempSync(path.join(tmpdir(), "bench-lane-"));
  try {
    const file = path.join(dir, "customer.parquet");
    pl.DataFrame([pl.Series("c_acctbal", [1.25]), pl.Series("c_name", ["n"]), pl.Series("c_comment", ["c"])]).writeParquet(file);
    const scan = parquetScan(pl, new Map([["customer", file]]));
    const frame = scan("customer", ["c_name", "c_acctbal"]).collectSync();
    assert.deepEqual(frame.columns, ["c_name", "c_acctbal"]);
    assert.equal(frame.getColumn("c_acctbal").dtype.variant, "Float64");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

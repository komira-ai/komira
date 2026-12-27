// The komira programs (queries_komira.ts, backend_komira.ts) in this process:
// the keys the lane has, the scan every program starts from, and what SQL says
// about NULL and the empty input, over small Parquet files written here. That
// every key answers as DuckDB does over the tiny reference is held by
// komira_backend.test.ts.

import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { test } from "node:test";

import * as komira from "@komira-ai/komira";
import { DataType } from "apache-arrow";
import pl from "nodejs-polars";

import { komiraBackend } from "../backend_komira.ts";
import { rowsText } from "../convert.ts";
import { QUERIES as POLARS_QUERIES } from "../queries_polars.ts";
import { QUERIES, parquetScan } from "../queries_komira.ts";
import type { RunRequest } from "../worker.ts";
import { parseJson } from "./json.ts";
import { loadAnswers, tablesOf } from "./reference.ts";

const KEYS = Object.keys(loadAnswers()).sort();

const request = (key: string): RunRequest => ({ key, suite: "s", id: "i", sql: "", materialize: true });

test("the komira lane has a program for exactly the keys of the corpus, which are the polars lane's keys", () => {
  assert.deepEqual(Object.keys(QUERIES).sort(), KEYS);
  assert.deepEqual(Object.keys(QUERIES).sort(), Object.keys(POLARS_QUERIES).sort());
  assert.equal(KEYS.length, 37);
});

test("the scan reads decimals as Float64, only the columns asked for, and each under its new name when it has one", async () => {
  const [lineitem] = (await tablesOf("tpch/q1")).filter((t) => t.name === "lineitem");
  const session = new komira.Session({ threads: 2 });
  try {
    const scan = parquetScan(komira, session, new Map([["lineitem", (lineitem as { path: string }).path]]));
    const table = await (await scan("lineitem", ["l_returnflag", "l_quantity", "l_orderkey"], { l_quantity: "quantity", l_orderkey: "key" }).collect()).toArrow();
    assert.deepEqual(
      table.schema.fields.map((f) => f.name),
      ["l_returnflag", "quantity", "key"],
    );
    assert.ok(DataType.isFloat(table.schema.fields[1]!.type), "a decimal column is read as a float");
    assert.ok(DataType.isInt(table.schema.fields[2]!.type), "a column that is not a decimal keeps its type");
    assert.throws(() => scan("orders", ["o_orderkey"]), /the table orders is not registered/);
  } finally {
    await session[Symbol.asyncDispose]();
  }
});

/** The rows of `key` over small tables written from `frames`. */
async function rowsOver(key: string, frames: Record<string, ReturnType<typeof pl.DataFrame>>): Promise<string> {
  const dir = mkdtempSync(path.join(tmpdir(), "bench-lane-"));
  const backend = komiraBackend(komira);
  try {
    const tables = Object.entries(frames).map(([name, frame]) => {
      const file = path.join(dir, `${name}.parquet`);
      frame.writeParquet(file);
      return { name, path: file, rows: frame.height };
    });
    await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables });
    return rowsText(await backend.run(request(key)));
  } finally {
    await backend.close();
    rmSync(dir, { recursive: true, force: true });
  }
}

test("a sum over no rows is NULL, as SQL says, not 0", async () => {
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
  const q1 = (parseJson(await rowsOver("h2o/q1", { x })) as Record<string, unknown>[]).find((r) => r["id1"] === "a");
  assert.deepEqual(q1, { id1: "a", v1: null });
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

test("the two largest values of a group are two rows, tied values counted as rows, a group of one value is one row, NULLs are none", async () => {
  const x = pl.DataFrame([
    pl.Series("id6", [1, 1, 1, 2, 2, 3, 3, 4, 4, 4], pl.Int32),
    pl.Series("v3", [5.0, 7.0, 6.0, 4.0, null, null, null, 9.0, 5.0, 5.0]),
  ]);
  const rows = parseJson(await rowsOver("h2o/q8", { x })) as { id6: number; largest2_v3: number }[];
  const byGroup = (id: number): number[] => rows.filter((r) => r.id6 === id).map((r) => r.largest2_v3).sort((a, b) => a - b);
  assert.deepEqual(byGroup(1), [6, 7]);
  assert.deepEqual(byGroup(2), [4]);
  assert.deepEqual(byGroup(3), []);
  assert.deepEqual(byGroup(4), [5, 9]);
});

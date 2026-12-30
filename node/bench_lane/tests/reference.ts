// The tiny reference the tests run the lane over, and the comparison of a
// worker's answer with DuckDB's by the rules of the runner (lane contract):
// as a multiset of rows; in the order of the query's ORDER BY when it has
// one (ties in any order); integers and text exact; floats within
// max(1e-9 * larger magnitude, 1e-6); for `values` libraries decimals as
// floats; for `typed` ones the declared types equal too.
//
// The staged directory (node/bench_lane/BUCK) holds `reference/`:
//   tpch/<table>.parquet, h2o_groupby/x.parquet, h2o_join/<table>.parquet,
//   answers.json

import { readFileSync } from "node:fs";
import path from "node:path";

import type { TableSpec } from "../worker.ts";
import { parseJson } from "./json.ts";

/** The staged package directory. */
export const ROOT = path.dirname(import.meta.dirname);

/** The staged tiny reference. */
export const REFERENCE = path.join(ROOT, "reference");

/** DuckDB's answer to one query of the corpus over the reference. */
export interface Expected {
  readonly columns: readonly string[];
  readonly types: readonly string[];
  readonly rows: readonly (readonly unknown[])[];
  /** [output column index, descending, nulls first] of the top-level ORDER BY. */
  readonly order_keys: readonly (readonly [number, boolean, boolean])[];
  /** The query's SQL text, which the runner gives and neither TypeScript library reads. */
  readonly sql?: string;
}

/** The answers of every corpus key. */
export function loadAnswers(): Readonly<Record<string, Expected>> {
  return parseJson(readFileSync(path.join(REFERENCE, "answers.json"), "utf8")) as Record<string, Expected>;
}

const TABLES: Readonly<Record<string, readonly string[]>> = {
  h2o_groupby: ["x"],
  h2o_join: ["big", "medium", "small", "x"],
  tpch: ["customer", "lineitem", "nation", "orders", "part", "partsupp", "region", "supplier"],
};

/** The dataset directory a corpus key reads: `tpch`, `h2o_groupby` (q1 to q10) or `h2o_join` (j1 to j5). */
export function datasetOf(key: string): string {
  if (key.startsWith("tpch/")) {
    return "tpch";
  }
  return key.startsWith("h2o/j") ? "h2o_join" : "h2o_groupby";
}

/** The tables `prepare` registers for `key`, with their row counts. */
export async function tablesOf(key: string): Promise<TableSpec[]> {
  const pl = (await import("nodejs-polars")).default;
  const dataset = datasetOf(key);
  return (TABLES[dataset] as readonly string[]).map((name) => {
    const file = path.join(REFERENCE, dataset, `${name}.parquet`);
    return { name, path: file, rows: pl.readParquet(file).height };
  });
}

const FLOATS = new Set(["DOUBLE", "FLOAT"]);

/** Whether `a` and `b` are the same float within the runner's tolerance (NaN equals NaN). */
export function floatsEqual(a: number, b: number): boolean {
  if (Number.isNaN(a) || Number.isNaN(b)) {
    return Number.isNaN(a) && Number.isNaN(b);
  }
  if (a === b) {
    return true;
  }
  if (!Number.isFinite(a) || !Number.isFinite(b)) {
    return false;
  }
  return Math.abs(a - b) <= Math.max(1e-9 * Math.max(Math.abs(a), Math.abs(b)), 1e-6);
}

/** The integer types DuckDB's JSON quotes (`"728"`): a sum of integers is a HUGEINT. */
const QUOTED_INTEGERS = new Set(["HUGEINT", "UHUGEINT", "UBIGINT"]);

/** DuckDB's HUGEINT is DECIMAL(38,0) in an Arrow answer (Arrow has no 128-bit
 * integer): the runner's one allowed departure of declared types, compared
 * value for value. */
export const DEPARTURE: Readonly<Record<string, string>> = { HUGEINT: "DECIMAL(38,0)" };

/** `types` as an Arrow answer declares them: each HUGEINT as DECIMAL(38,0). */
export function departedTypes(types: readonly string[]): string[] {
  return types.map((t) => DEPARTURE[t] ?? t);
}

/** How a column is compared: as floats, or exactly ("wide": an integer type
 * DuckDB's answer may quote, read as the integer before it is compared). */
type Class = "float" | "wide" | "other";

function classOf(type: string, mode: "typed" | "values"): Class {
  if (FLOATS.has(type) || (mode === "values" && type.startsWith("DECIMAL"))) {
    return "float";
  }
  return QUOTED_INTEGERS.has(type) ? "wide" : "other";
}

/** An exact value as text: an integer is the same text as a number and as a bigint. */
function exactKey(v: unknown): string {
  if (typeof v === "bigint" || (typeof v === "number" && Number.isInteger(v))) {
    return `i${BigInt(v).toString()}`;
  }
  return `${typeof v}:${String(v)}`;
}

function sameCell(c: Class, expected: unknown, actual: unknown): boolean {
  if (expected === null || actual === null) {
    return expected === actual;
  }
  if (c === "float") {
    return typeof actual === "number" && floatsEqual(Number(expected), actual);
  }
  return exactKey(expected) === exactKey(actual);
}

function rowKey(classes: readonly Class[], row: readonly unknown[]): string {
  return row.map((v, i) => (classes[i] === "float" ? (v === null ? "null" : "f") : v === null ? "null" : exactKey(v))).join("|");
}

/** The sort value of a cell of a column of `type`: numbers for numeric types, the text of the others. */
function orderValue(type: string, v: unknown): number | string {
  return FLOATS.has(type) || type.startsWith("DECIMAL") || typeof v === "number" || typeof v === "bigint" ? Number(v) : String(v);
}

function compareValues(type: string, a: unknown, b: unknown): number {
  const x = orderValue(type, a);
  const y = orderValue(type, b);
  if (typeof x === "number" && typeof y === "number") {
    return floatsEqual(x, y) ? 0 : x < y ? -1 : 1;
  }
  return x === y ? 0 : x < y ? -1 : 1;
}

/** Whether `a` may precede `b` under the ORDER BY of `expected`. */
function mayPrecede(expected: Expected, a: readonly unknown[], b: readonly unknown[]): boolean {
  for (const [index, descending, nullsFirst] of expected.order_keys) {
    const x = a[index];
    const y = b[index];
    let order: number;
    if (x === null || y === null) {
      order = x === y ? 0 : (x === null) === nullsFirst ? -1 : 1;
    } else {
      order = compareValues(expected.types[index] as string, x, y) * (descending ? -1 : 1);
    }
    if (order !== 0) {
      return order < 0;
    }
  }
  return true;
}

/**
 * The first difference between a worker's reply and DuckDB's answer, as text, or
 * null when they agree by the runner's rules. `rows` are the parsed rows line.
 */
export function difference(
  expected: Expected,
  reply: { row_count: unknown; types: unknown },
  rows: readonly Record<string, unknown>[],
  mode: "typed" | "values",
): string | null {
  if (reply.row_count !== expected.rows.length || rows.length !== expected.rows.length) {
    return `${expected.rows.length} rows expected, row_count ${String(reply.row_count)}, ${rows.length} rows sent`;
  }
  const types = reply.types as readonly string[];
  if (types.length !== expected.columns.length) {
    return `${expected.columns.length} columns expected, ${types.length} types declared`;
  }
  if (mode === "typed" && JSON.stringify(types) !== JSON.stringify(expected.types) && JSON.stringify(types) !== JSON.stringify(departedTypes(expected.types))) {
    return `types ${JSON.stringify(types)} differ from ${JSON.stringify(expected.types)}`;
  }
  const classes = expected.types.map((t) => classOf(t, mode));
  const actual: unknown[][] = [];
  for (const row of rows) {
    if (JSON.stringify(Object.keys(row)) !== JSON.stringify(expected.columns)) {
      return `columns ${JSON.stringify(Object.keys(row))} differ from ${JSON.stringify(expected.columns)}`;
    }
    // A DECIMAL(38,0) in a HUGEINT's place carries its integer as quoted digits, as DuckDB's HUGEINT does.
    actual.push(expected.columns.map((c, i) => (classes[i] === "wide" && types[i] === "DECIMAL(38,0)" && typeof row[c] === "string" && /^-?[0-9]+$/.test(row[c] as string) ? BigInt(row[c] as string) : row[c])));
  }
  const buckets = new Map<string, unknown[][]>();
  for (const row of actual) {
    const key = rowKey(classes, row);
    buckets.set(key, [...(buckets.get(key) ?? []), row]);
  }
  // DuckDB's JSON quotes a HUGEINT (a sum of integers): its digits are the integer.
  const wants = expected.rows.map((r) =>
    r.map((v, i) => (classes[i] === "wide" && typeof v === "string" && /^-?[0-9]+$/.test(v) ? BigInt(v) : v)),
  );
  for (const want of wants) {
    const candidates = buckets.get(rowKey(classes, want)) ?? [];
    const at = candidates.findIndex((have) => have.every((v, i) => sameCell(classes[i] as Class, want[i], v)));
    if (at < 0) {
      return `no row equal to ${JSON.stringify(want, (_k, v: unknown) => (typeof v === "bigint" ? v.toString() : v))}`;
    }
    candidates.splice(at, 1);
  }
  for (let i = 1; i < actual.length; i++) {
    if (!mayPrecede(expected, actual[i - 1] as unknown[], actual[i] as unknown[])) {
      return `rows ${i - 1} and ${i} are out of the order of the ORDER BY`;
    }
  }
  return null;
}

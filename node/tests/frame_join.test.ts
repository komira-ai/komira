// LazyDataFrame.join and the targets of the sinks as plans, with no library,
// over a stand-in Parquet source. join: each kind's output columns in
// polars' order (a right column the left has suffixed, a key kept or
// coalesced), keys named differently on each side, the right side renamed
// apart from the left and under its sort, and each refusal at the call (an
// option's shape or a value komira does not take) or at collect (a key that
// is no column, keys of two types, a name the output already has). The sinks:
// the path, format and codec each writes, and each option refused by name.
// What the engine answers is held by frame_engine.test.ts and ts_polars_e2e.

import assert from "node:assert/strict";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { test } from "node:test";

import { UnsupportedOperation } from "../src/errors.ts";
import { planOf } from "../src/frame.ts";
import { col, scanParquet, type JoinOptions, type LazyDataFrame } from "../src/index.ts";
import { columnsOf, type Plan } from "../src/plan_tree.ts";
import { csvTarget, ndjsonTarget, parquetTarget } from "../src/sink.ts";
import { refused, rejected, standInReader, type StandInColumn } from "./helpers.ts";

const COLUMNS: StandInColumn[] = [
  ["id", "int64"],
  ["y", "float64"],
  ["g", "string"],
  ["i32", "int32"],
  ["d", "date32"],
];
const READER = standInReader(COLUMNS);

const frame = (...columns: string[]): LazyDataFrame => scanParquet("/stand-in/j.parquet").select(...columns);
const plan = (lf: LazyDataFrame): Promise<Plan> => planOf(lf, READER);
const columns = async (lf: LazyDataFrame): Promise<string[]> => columnsOf(await plan(lf));
/** The join node of a plan: the plan itself, or the child of the projection over it. */
function joinOf(p: Plan): Extract<Plan, { k: "join" }> {
  const node = p.k === "project" ? p.child : p;
  assert.equal(node.k, "join");
  return node as Extract<Plan, { k: "join" }>;
}

const LEFT = (): LazyDataFrame => frame("id", "g", "y");
const RIGHT = (): LazyDataFrame => frame("id", "g", "i32");

// ---- the kinds ------------------------------------------------------------------------

test("each join kind gives polars' columns: an inner and a left join keep the left key, a full join both, a semi and an anti join the left's", async () => {
  const cases: [JoinOptions, string[]][] = [
    [{ on: "id" }, ["id", "g", "y", "g_right", "i32"]],
    [{ on: "id", how: "left" }, ["id", "g", "y", "g_right", "i32"]],
    [{ on: "id", how: "full" }, ["id", "g", "y", "id_right", "g_right", "i32"]],
    [{ on: "id", how: "full", coalesce: true }, ["id", "g", "y", "g_right", "i32"]],
    [{ on: "id", how: "inner", coalesce: false, suffix: "_r" }, ["id", "g", "y", "id_r", "g_r", "i32"]],
    [{ on: ["id", "g"], how: "semi" }, ["id", "g", "y"]],
    [{ on: col("id"), how: "anti" }, ["id", "g", "y"]],
  ];
  for (const [options, want] of cases) {
    const lf = LEFT().join(RIGHT(), options);
    assert.deepEqual(await columns(lf), want, JSON.stringify(options));
    assert.equal(joinOf(await plan(lf)).how, options.how ?? "inner");
  }
});

test("a right join gives the left columns but its keys, then the right ones; a cross join pairs every row, a clashing name suffixed", async () => {
  const right = LEFT().select("id", "y").join(RIGHT(), { on: "id", how: "right" });
  assert.deepEqual(await columns(right), ["y", "id", "g", "i32"]);
  assert.deepEqual(joinOf(await plan(right)).leftOn, ["id"]);
  assert.deepEqual(await columns(frame("id").join(frame("id", "g"), { how: "cross", suffix: "_other" })), ["id", "id_other", "g"]);
  const apart = frame("y").join(frame("g"), { how: "cross" });
  assert.deepEqual(await columns(apart), ["y", "g"]);
  assert.equal((await plan(apart)).k, "join");
});

test("keys named differently on each side join by position, the right key left out unless coalesce is false", async () => {
  const keyed = (): LazyDataFrame => scanParquet("/stand-in/j.parquet").select(col("id").alias("key"), "g");
  const inner = frame("id", "y").join(keyed(), { leftOn: "id", rightOn: "key" });
  assert.deepEqual(await columns(inner), ["id", "y", "g"]);
  assert.deepEqual(joinOf(await plan(inner)).leftOn, ["id"]);
  assert.deepEqual(await columns(frame("id", "y").join(keyed(), { leftOn: [col("id")], rightOn: ["key"], coalesce: false })), ["id", "y", "key", "g"]);
});

test("a full join coalesces string keys, and the right side is renamed apart from the left, under its sort and past a name a column has", async () => {
  assert.deepEqual(await columns(frame("g", "y").join(frame("g", "i32"), { on: "g", how: "full", coalesce: true })), ["g", "y", "i32"]);
  const sortedRight = frame("id", "g").sort("g");
  const right = joinOf(await plan(frame("id", "y").join(sortedRight, { on: "id", how: "left" }))).right;
  assert.equal(right.k, "sort");
  const taken = scanParquet("/stand-in/j.parquet").select("id", col("y").alias("__komira_key_id"));
  const joined = joinOf(await plan(taken.join(frame("id", "g"), { on: "id" })));
  assert.deepEqual(joined.rightOn, ["___komira_key_id"]);
});

test("a right column whose suffixed name is a key coalesced away is joined under a fresh name, and output under the suffixed one", async () => {
  const left = scanParquet("/stand-in/j.parquet").select(col("id").alias("k"), "g");
  const right = scanParquet("/stand-in/j.parquet").select("g", col("id").alias("g_right"));
  const lf = left.join(right, { leftOn: "k", rightOn: "g_right" });
  assert.deepEqual(await columns(lf), ["k", "g", "g_right"]);
  const joined = joinOf(await plan(lf));
  assert.deepEqual(joined.rightOn, ["__komira_key_g_right"]);
  assert.deepEqual(columnsOf(joined.right), ["__komira_right_g", "__komira_key_g_right"]);
});

// ---- the refusals ---------------------------------------------------------------------

test("join refuses another kind of frame, a kind polars has not, and options komira does not take, at the call", () => {
  const lf = LEFT();
  assert.equal(refused(() => lf.join(3 as never), TypeError), "join takes a LazyDataFrame, not number");
  assert.equal(
    refused(() => lf.join(RIGHT(), { on: "id", how: "outer" as never }), RangeError),
    `join: how must be one of 'inner', 'left', 'right', 'full', 'semi', 'anti', 'cross', not "outer"`,
  );
  assert.equal(
    refused(() => lf.join(RIGHT(), { on: "id", nullsEqual: true }), UnsupportedOperation),
    "join: nullsEqual true is not supported: in a plan a null key matches nothing",
  );
  assert.equal(
    refused(() => lf.join(RIGHT(), { on: "id", validate: "1:1" }), UnsupportedOperation),
    `join: validate "1:1" checks that keys are unique, which is not supported; only validate 'm:m' is`,
  );
  assert.equal(
    refused(() => lf.join(RIGHT(), { on: "id", maintainOrder: "left" }), UnsupportedOperation),
    `join: maintainOrder "left" keeps an input's row order, and a join promises none; sort the result`,
  );
  assert.equal(refused(() => lf.join(RIGHT(), { on: "id", suffix: "" }), TypeError), "join: suffix must be a non-empty string");
  assert.equal(refused(() => lf.join(RIGHT(), { on: "id", coalesce: "yes" as never }), TypeError), "join: coalesce must be a boolean");
  assert.equal(
    refused(() => lf.join(RIGHT(), { on: "id", how: "right", coalesce: false }), UnsupportedOperation),
    "join: how 'right' with coalesce false is not supported",
  );
  assert.equal(
    refused(() => lf.join(RIGHT(), { by: "id" } as never), TypeError),
    `the join options has no option "by"; its options are coalesce, how, leftOn, maintainOrder, nullsEqual, on, rightOn, suffix, validate`,
  );
  assert.ok(lf.join(RIGHT(), { on: "id", nullsEqual: false, validate: "m:m", maintainOrder: "none" }));
});

test("join refuses keys given twice over, none, of another kind, of two lengths, and keys for a cross join, at the call", () => {
  const lf = LEFT();
  assert.equal(refused(() => lf.join(RIGHT(), { how: "cross", on: "id" }), RangeError), "join: a cross join takes no keys");
  assert.equal(refused(() => lf.join(RIGHT(), { on: "id", leftOn: "id" }), RangeError), "join: give on, or leftOn and rightOn, not both");
  assert.equal(refused(() => lf.join(RIGHT()), RangeError), "join: give the keys with on, or with leftOn and rightOn");
  assert.equal(refused(() => lf.join(RIGHT(), { leftOn: "id" }), RangeError), "join: give the keys with on, or with leftOn and rightOn");
  assert.equal(refused(() => lf.join(RIGHT(), { leftOn: [], rightOn: "id" }), RangeError), "join: leftOn needs at least one column");
  assert.equal(refused(() => lf.join(RIGHT(), { on: [3 as never] }), TypeError), "join takes column names and col(...), not number");
  assert.equal(refused(() => lf.join(RIGHT(), { on: [null as never] }), TypeError), "join takes column names and col(...), not null");
  assert.equal(refused(() => lf.join(RIGHT(), { on: [["id"]] as never }), TypeError), "join takes column names and col(...), not a nested array");
  assert.equal(refused(() => lf.join(RIGHT(), { leftOn: ["id", "g"], rightOn: "id" }), RangeError), "join: leftOn has 2 columns and rightOn 1");
});

test("join refuses a key that is an expression, an aggregate or an alias, a key twice, keys of two types, and a date key it coalesces, at collect", async () => {
  const refusedAs = (options: JoinOptions, cls: typeof RangeError | typeof UnsupportedOperation): Promise<string> =>
    rejected(plan(LEFT().join(RIGHT(), options)), cls);
  const expression = "join: the key 'id' is an expression, which is not supported; add it with withColumns(...) and name its column";
  assert.equal(await refusedAs({ on: col("id").add(1) }, UnsupportedOperation), expression);
  assert.equal(await refusedAs({ on: col("id").sum() }, UnsupportedOperation), expression);
  assert.equal(
    await refusedAs({ on: col("id").alias("k") }, UnsupportedOperation),
    "join: the key 'id' is renamed 'k' with alias(), which is not supported; alias the column in a select(...) or withColumns(...) first",
  );
  assert.equal(await refusedAs({ on: ["id", col("id")] }, RangeError), "join: the column 'id' is named more than once");
  assert.equal(
    await rejected(plan(frame("id").join(frame("i32", "g"), { leftOn: "id", rightOn: "i32" })), UnsupportedOperation),
    "join: the key 'id' is of type int64 on the left and 'i32' of type int32 on the right; cast one side to the other's type first",
  );
  assert.equal(
    await rejected(plan(frame("d", "y").join(frame("d", "g"), { on: "d", how: "full", coalesce: true })), UnsupportedOperation),
    "fill_null: a branch of type date32 is not supported yet; the branches must be numbers (int32, int64, float32, float64) or strings",
  );
});

test("join refuses a right column whose name the output already has, and a right join of a column both sides have, at collect", async () => {
  const suffixed = scanParquet("/stand-in/j.parquet").select("id", "g", col("y").alias("g_right"));
  assert.equal(
    await rejected(plan(suffixed.join(RIGHT(), { on: "id" })), RangeError),
    "join: the right column 'g' would be named 'g_right', which the output already has; rename one side's column first",
  );
  const twice = scanParquet("/stand-in/j.parquet").select("id", "g", col("y").alias("g_right"));
  assert.equal(
    await rejected(plan(LEFT().join(twice, { on: "id" })), RangeError),
    "join: the right column 'g_right' would be named 'g_right', which the output already has; rename one side's column first",
  );
  assert.equal(
    await rejected(plan(LEFT().join(RIGHT(), { on: "id", how: "right" })), UnsupportedOperation),
    "join: how 'right' with the column 'g' on both sides is not supported; rename one side's column first",
  );
});

test("two frames that read one file in two ways are refused at collect: a join reads each file once", async () => {
  const hive = scanParquet("/stand-in/j.parquet", { hivePartitioning: true }).select("id");
  assert.equal(
    await rejected(plan(frame("id", "y").join(hive, { on: "id" })), UnsupportedOperation),
    `join: the two frames read "/stand-in/j.parquet" in two ways (other reader options): read it once, and take both frames from that one`,
  );
});

// ---- the sinks ------------------------------------------------------------------------

test("each sink writes its format to the path made absolute, a file: URL's path, or a URL as it is, with its default codec or the one given", () => {
  const here = path.resolve("out.csv");
  assert.deepEqual(csvTarget("out.csv", undefined), { path: here, format: "csv", codec: "uncompressed" });
  assert.deepEqual(csvTarget(pathToFileURL(here), { compression: "gzip" }), { path: here, format: "csv", codec: "gzip" });
  assert.deepEqual(parquetTarget("s3://bucket/out.parquet", undefined), { path: "s3://bucket/out.parquet", format: "parquet", codec: "zstd" });
  assert.deepEqual(parquetTarget("/x/out.parquet", { compression: "lz4", maintainOrder: false }), { path: "/x/out.parquet", format: "parquet", codec: "lz4" });
  assert.deepEqual(ndjsonTarget("/x/out.ndjson", { compression: "zstd" }), { path: "/x/out.ndjson", format: "jsonl", codec: "zstd" });
  const defaults = { includeHeader: true, separator: ",", lineTerminator: "\n", quoteChar: '"', nullValue: "", includeBom: false, maintainOrder: true };
  assert.deepEqual(csvTarget("/x/out.csv", defaults), { path: "/x/out.csv", format: "csv", codec: "uncompressed" });
});

test("a sink refuses a path of another kind, and a CSV option at another value than komira writes, by name", () => {
  assert.equal(refused(() => csvTarget(3, undefined), TypeError), "sinkCSV: the path must be a string or a file: URL, not number");
  assert.equal(refused(() => parquetTarget(null, undefined), TypeError), "sinkParquet: the path must be a string or a file: URL, not null");
  const csv = (options: object): string => refused(() => csvTarget("/x/out.csv", options), UnsupportedOperation);
  assert.equal(csv({ includeHeader: false }), "sinkCSV(includeHeader: false) is not supported: komira writes a header line of the column names");
  assert.equal(csv({ separator: ";" }), `sinkCSV(separator: ";") is not supported: komira separates cells with ','`);
  assert.equal(csv({ lineTerminator: "\r\n" }), String.raw`sinkCSV(lineTerminator: "\r\n") is not supported: komira ends each line with '\n'`);
  assert.equal(csv({ quoteChar: "'" }), `sinkCSV(quoteChar: "'") is not supported: komira quotes a cell with '"'`);
  assert.equal(csv({ nullValue: "NA" }), `sinkCSV(nullValue: "NA") is not supported: komira writes NULL as an empty cell`);
  assert.equal(csv({ includeBom: true }), "sinkCSV(includeBom: true) is not supported: komira writes no byte order mark");
  assert.equal(refused(() => csvTarget("/x/out.csv", { includeBom: 1 }), TypeError), "sinkCSV: includeBom must be a boolean");
});

test("a sink refuses a compression level, another codec and options of the wrong type, by name", () => {
  assert.equal(
    refused(() => parquetTarget("/x/o", { compressionLevel: 3 }), UnsupportedOperation),
    "sinkParquet(compressionLevel: 3) is not supported: komira writes each codec at its default level",
  );
  assert.equal(
    refused(() => ndjsonTarget("/x/o", { compression: "snappy" }), UnsupportedOperation),
    `sinkNdJson(compression: "snappy") is not supported: komira writes 'uncompressed', 'gzip' or 'zstd'`,
  );
  assert.equal(
    refused(() => parquetTarget("/x/o", { compression: "brotli" }), UnsupportedOperation),
    `sinkParquet(compression: "brotli") is not supported: komira writes 'zstd', 'snappy', 'gzip', 'lz4' or 'uncompressed'`,
  );
  assert.equal(refused(() => csvTarget("/x/o", { compression: 1 }), TypeError), "sinkCSV: compression must be a string");
  assert.equal(refused(() => ndjsonTarget("/x/o", { maintainOrder: "yes" }), TypeError), "sinkNdJson: maintainOrder must be a boolean");
  assert.equal(
    refused(() => ndjsonTarget("/x/o", { header: true }), TypeError),
    `the sinkNdJson options has no option "header"; its options are compression, compressionLevel, maintainOrder`,
  );
});

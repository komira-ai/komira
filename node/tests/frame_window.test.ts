// The windows of the lazy frame as plans, with no library: over(...), rank,
// the running and rolling functions, shift, diff, forwardFill, backwardFill
// and interpolate over a stand-in Parquet source. Each test holds the
// windows a frame gathers (their functions and partitions), the columns it
// gives and the order it keeps, and each refusal to its class and its full
// message: at the call for an argument's shape, at the lowering for a column
// of a type a window does not read, for a frame with no row order, and for a
// window where a plan has none. The plan bytes of the window programs are
// frame_goldens.test.ts's; their answers ts_polars_e2e's.

import assert from "node:assert/strict";
import { test } from "node:test";

import { UnsupportedOperation } from "../src/errors.ts";
import { planOf } from "../src/frame.ts";
import { col, lit, scanParquet, type LazyDataFrame } from "../src/index.ts";
import { columnsOf, type Plan } from "../src/plan_tree.ts";
import { refused, rejected, standInReader, windowsOf, type StandInColumn } from "./helpers.ts";

const COLUMNS: StandInColumn[] = [
  ["id", "int64"],
  ["y", "float64"],
  ["g", "string"],
  ["flag", "bool"],
  ["i32", "int32"],
  ["f32", "float32"],
  ["u64", "uint64"],
];
const NAMES = COLUMNS.map(([n]) => n);
const READER = standInReader(COLUMNS);

const frame = (): LazyDataFrame => scanParquet("/stand-in/w.parquet");
const sorted = (): LazyDataFrame => frame().sort("id");
const plan = (lf: LazyDataFrame): Promise<Plan> => planOf(lf, READER);
const funcs = async (lf: LazyDataFrame): Promise<string[]> => windowsOf(await plan(lf)).map(([f]) => f);

// ---- over ---------------------------------------------------------------------------

test("over partitions by names, arrays of names and col(), or the partitionBy of an options object, and broadcasts the aggregate", async () => {
  assert.deepEqual(windowsOf(await plan(frame().select(col("y").sum().over("g", ["i32"])))), [["sum", ["g", "i32"]]]);
  assert.deepEqual(windowsOf(await plan(frame().select(col("y").mean().over({ partitionBy: col("g") })))), [["avg", ["g"]]]);
  const both = await plan(frame().withColumns(col("y").min().over("g").alias("low"), col("y").max().over("g").alias("high")));
  assert.deepEqual(windowsOf(both), [
    ["min", ["g"]],
    ["max", ["g"]],
  ]);
  assert.deepEqual(columnsOf(both), [...NAMES, "low", "high"]);
});

test("an argument that is no column is computed into one first, under a name no column has", async () => {
  const lf = frame().withColumns(lit(1).alias("__komira_arg_0")).select(col("y").add(1).sum().over("g").alias("s"), "id");
  assert.deepEqual(windowsOf(await plan(lf)), [["sum", ["g"]]]);
  assert.deepEqual(columnsOf(await plan(lf)), ["s", "id"]);
});

test("over refuses no keys, a key of another kind and other options at the call", () => {
  assert.equal(refused(() => col("y").sum().over(), RangeError), "over needs a partition key or an orderBy");
  assert.equal(refused(() => col("y").sum().over(3 as never), TypeError), "over takes column names and col(...), not number");
  assert.equal(
    refused(() => col("y").sum().over({ partitionBy: "g", mappingStrategy: "explode" }), UnsupportedOperation),
    `over: mappingStrategy "explode" changes the number of rows or gives a list; only mappingStrategy 'group_to_rows' is supported`,
  );
  assert.equal(refused(() => col("y").cumSum().over({ orderBy: "id", descending: 1 as never }), TypeError), "over: descending must be a boolean");
  assert.equal(
    refused(() => col("y").sum().over({ by: "g" } as never), TypeError),
    `the over options has no option "by"; its options are descending, mappingStrategy, nullsLast, orderBy, partitionBy`,
  );
});

test("over refuses a key twice, an expression as a key or an order key, over() inside over(), and a window over a sort key, at collect", async () => {
  assert.equal(await rejected(plan(frame().select(col("y").sum().over("g", "g"))), RangeError), "over: a partition key is named more than once");
  assert.equal(
    await rejected(plan(frame().select(col("y").sum().over(col("i32").add(1)))), UnsupportedOperation),
    "over: the partition key 'i32' is an expression, which is not supported; add it with withColumns(...) and name its column",
  );
  assert.equal(
    await rejected(plan(frame().select(col("y").cumSum().over({ orderBy: col("id").mul(2) }))), UnsupportedOperation),
    "over: the order key 'id' is an expression, which is not supported; add it with withColumns(...) and name its column",
  );
  assert.equal(
    await rejected(plan(frame().select(col("y").sum().over("g").over("i32"))), UnsupportedOperation),
    "select: over() inside over() is not supported",
  );
  assert.equal(
    await rejected(plan(frame().sort(col("y").sum().over("g"))), UnsupportedOperation),
    "sort: over() is a window inside an aggregate or a sort key, which is not supported",
  );
});

test("an aggregate the window has no function for, or of a type it does not read, is refused at collect", async () => {
  assert.equal(
    await rejected(plan(frame().select(col("y").median(), "id")), UnsupportedOperation),
    "select: median() of 'y' over rows (a window) is not supported: the plan has no window function for it; aggregate it in groupBy().agg(...) and join the result",
  );
  assert.equal(
    await rejected(plan(frame().withColumns(col("u64").max().alias("m"))), UnsupportedOperation),
    "withColumns: max() of 'u64' over rows (a window) of type uint64 is not supported; the window reads int8 to int64 and float64",
  );
});

test("a window in groupBy().agg(), inside an aggregate, or over another window's value is refused at collect", async () => {
  assert.equal(
    await rejected(plan(sorted().groupBy("g").agg(lit(1).cumSum())), UnsupportedOperation),
    "agg: cumSum() is a window, which is not supported inside groupBy().agg(); compute it with withColumns(...) first",
  );
  assert.equal(
    await rejected(plan(sorted().select(col("y").cumSum().sum())), UnsupportedOperation),
    "select: cumSum() is a window inside an aggregate or a sort key, which is not supported",
  );
  assert.equal(
    await rejected(plan(sorted().select(col("y").cumSum().cumSum())), UnsupportedOperation),
    "select: a window over the result of another window is not supported; compute the inner one with withColumns(...) first",
  );
  assert.equal(
    refused(() => col("y").sum().cumSum(), UnsupportedOperation),
    "cumSum: 'y' is already an aggregate; an aggregate of an aggregate is not supported",
  );
});

test("a window beside an aggregate in a select makes it a window too: both are broadcast over the rows", async () => {
  assert.deepEqual(await funcs(sorted().select(col("y").sum().alias("total"), lit(1).cumSum().alias("n"))), ["sum", "sum"]);
});

// ---- order ---------------------------------------------------------------------------

test("a running window reads the frame's sort, which the frame keeps when its outputs keep the key, or the orderBy of its over", async () => {
  const kept = await plan(sorted().withColumns(col("y").cumSum().alias("run")));
  assert.equal(kept.k, "sort");
  assert.deepEqual(columnsOf(kept), [...NAMES, "run"]);
  const lost = await plan(sorted().select(col("y").cumSum()));
  assert.notEqual(lost.k, "sort");
  assert.deepEqual(await funcs(frame().select(col("y").cumSum().over({ orderBy: "id", descending: true, nullsLast: true }))), ["sum"]);
  assert.equal(
    await rejected(plan(frame().select(col("y").cumSum())), UnsupportedOperation),
    "select: cumSum() reads the rows in order, and a plan promises no row order unless it is sorted; sort(...) the frame first, or give the order with .over({ orderBy })",
  );
});

// ---- rank ----------------------------------------------------------------------------

test("rank takes its method and direction as arguments or options; a min rank is RANK and a dense one DENSE_RANK", async () => {
  assert.deepEqual(await funcs(frame().select(col("i32").rank("min"))), ["rank"]);
  assert.deepEqual(await funcs(frame().select(col("i32").rank({ method: "dense", descending: true }))), ["dense_rank"]);
  assert.ok((await funcs(frame().select(col("y").rank()))).includes("rank"));
});

test("rank refuses a method polars has not, a seed, and the methods that break ties by row order or at random, at the call", () => {
  assert.equal(
    refused(() => col("y").rank("first" as never), RangeError),
    `rank: method must be one of 'average', 'min', 'max', 'dense', 'ordinal', 'random', not "first"`,
  );
  assert.equal(refused(() => col("y").rank({ seed: 1 }), UnsupportedOperation), "rank: seed is for the method 'random', which is not supported");
  assert.equal(
    refused(() => col("y").rank("ordinal"), UnsupportedOperation),
    "rank: the method 'ordinal' breaks ties by row order, and a plan has no row order; use the method 'min', 'max', 'dense' or 'average'",
  );
  assert.equal(
    refused(() => col("y").rank("random"), UnsupportedOperation),
    "rank: the method 'random' breaks ties at random, and a plan has no row order; use the method 'min', 'max', 'dense' or 'average'",
  );
  assert.equal(refused(() => col("y").rank("min", 1 as never), TypeError), "rank: descending must be a boolean");
});

// ---- running and rolling ---------------------------------------------------------------

test("the running functions take reverse as an argument or an option; a running sum of a bool counts its trues", async () => {
  assert.deepEqual(await funcs(sorted().select(col("flag").cumSum())), ["sum"]);
  assert.deepEqual(await funcs(sorted().select(col("y").cumMax({ reverse: true }))), ["max"]);
  assert.deepEqual(await funcs(sorted().select(col("i32").cumMin(true))), ["min"]);
  assert.deepEqual(await funcs(sorted().select(col("g").cumCount())), ["count"]);
  assert.equal(refused(() => col("y").cumSum("yes" as never), TypeError), "cumSum: reverse must be a boolean");
});

test("a running function of a type it does not read is refused at collect", async () => {
  assert.equal(await rejected(plan(sorted().select(col("g").cumSum())), UnsupportedOperation), "cumSum of a column of type string is not supported yet");
  assert.equal(
    await rejected(plan(sorted().select(col("g").cumMin())), UnsupportedOperation),
    "cumMin of a column of type string is not supported; the window reads int8 to int64 and float64",
  );
});

test("a rolling function takes its window as arguments or options, minSamples as minPeriods, and a window of one row is the row itself", async () => {
  assert.deepEqual(await funcs(sorted().select(col("y").rollingSum(1))), ["sum", "count"]);
  assert.deepEqual(await funcs(sorted().select(col("f32").rollingMean({ windowSize: 3, minSamples: 2 }))), ["avg", "count"]);
  assert.deepEqual(await funcs(sorted().select(col("i32").rollingMin(2, null, 1, false))), ["min", "count"]);
  assert.deepEqual(await funcs(sorted().select(col("y").rollingMax({ windowSize: 2, minPeriods: null as never }))), ["max", "count"]);
});

test("a rolling function refuses a window that is no count of rows, a minimum past it, weights and center at the call, and a string at collect", async () => {
  assert.equal(refused(() => col("y").rollingSum(0), RangeError), "rollingSum: windowSize must be at least 1, not 0");
  assert.equal(refused(() => col("y").rollingSum(1.5), TypeError), "rollingSum: windowSize must be a whole number");
  assert.equal(refused(() => col("y").rollingMean(2, null, 3), RangeError), "rollingMean: minPeriods (3) must be at most windowSize (2)");
  assert.equal(
    refused(() => col("y").rollingMin({ windowSize: 2, weights: [1, 2] as never }), UnsupportedOperation),
    "rollingMin: weights are not supported; a window frame has no weights",
  );
  assert.equal(
    refused(() => col("y").rollingMax({ windowSize: 2, center: true }), UnsupportedOperation),
    "rollingMax: center true is not supported; the window is the rows up to the current one",
  );
  assert.equal(refused(() => col("y").rollingMax(2, null, 1, "yes" as never), TypeError), "rollingMax: center must be a boolean");
  assert.equal(
    await rejected(plan(sorted().select(col("g").rollingSum(2))), UnsupportedOperation),
    "rollingSum of a column of type string is not supported yet; cast it to int64 or float64",
  );
});

// ---- shift, diff, fill, interpolate ----------------------------------------------------------

test("shift reads LAG, a negative one LEAD, and shift(0) the value itself; diff the value less its shift, as arguments or options", async () => {
  assert.deepEqual(await funcs(sorted().select(col("i32").shift())), ["lag"]);
  assert.deepEqual(await funcs(sorted().select(col("g").shift({ periods: -2 }))), ["lead"]);
  assert.deepEqual(await funcs(sorted().select(col("y").shift(0), "id")), []);
  assert.deepEqual(await funcs(sorted().select(col("f32").diff({ n: 2, nullBehavior: "ignore" }))), ["lag"]);
  assert.deepEqual(await funcs(sorted().select(col("y").diff(-1, "ignore"))), ["lead"]);
});

test("shift and diff refuse a distance that is no whole number and a nullBehavior but 'ignore' at the call, and a type they do not read at collect", async () => {
  assert.equal(refused(() => col("y").shift(1.5), TypeError), "shift: n must be a whole number, the number of rows");
  assert.equal(
    refused(() => col("y").diff(1, "drop"), UnsupportedOperation),
    "diff: nullBehavior 'drop' leaves out the first rows, which changes the number of rows; only nullBehavior 'ignore' is supported",
  );
  assert.equal(refused(() => col("y").diff({ nullBehavior: "keep" as never }), RangeError), `diff: nullBehavior must be 'ignore' or 'drop', not "keep"`);
  assert.equal(
    await rejected(plan(sorted().select(col("flag").shift())), UnsupportedOperation),
    "shift of a column of type bool is not supported yet; cast it to int64, float64 or string",
  );
  assert.equal(
    await rejected(plan(sorted().select(col("g").diff())), UnsupportedOperation),
    "diff of a column of type string is not supported yet; cast it to int64 or float64",
  );
});

test("a fill is a first or last value over the runs a running count marks; an interpolation reads the values around each null", async () => {
  assert.deepEqual(await funcs(sorted().select(col("i32").forwardFill())), ["first_value", "count"]);
  assert.deepEqual(await funcs(sorted().select(col("g").backwardFill())), ["last_value", "count"]);
  assert.ok((await funcs(sorted().select(col("f32").interpolate()))).includes("row_number"));
  assert.ok((await funcs(sorted().select(col("i32").interpolate("linear")))).includes("row_number"));
});

test("a fill and an interpolation refuse a limit and another method at the call, and a type they do not read at collect", async () => {
  assert.equal(refused(() => col("y").forwardFill(1), UnsupportedOperation), "forwardFill: a limit is not supported; every null is filled");
  assert.equal(refused(() => col("y").backwardFill(1), UnsupportedOperation), "backwardFill: a limit is not supported; every null is filled");
  assert.equal(refused(() => col("y").interpolate("nearest"), UnsupportedOperation), "interpolate: the method 'nearest' is not supported; only 'linear' is");
  assert.equal(refused(() => col("y").interpolate("cubic" as never), RangeError), `interpolate: method must be 'linear' or 'nearest', not "cubic"`);
  assert.equal(
    await rejected(plan(sorted().select(col("flag").forwardFill())), UnsupportedOperation),
    "select: forwardFill of a column of type bool is not supported yet; cast it to int64, float64 or string",
  );
  assert.equal(
    await rejected(plan(sorted().select(col("g").interpolate())), UnsupportedOperation),
    "select: interpolate of a column of type string is not supported yet; cast it to int64 or float64",
  );
});

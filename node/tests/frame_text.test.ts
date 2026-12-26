// The string and temporal namespaces of an Expr (`str`, and `dt` with its
// nodejs-polars name `date`) and the arithmetic of temporal columns, as
// plans with no library over a stand-in Parquet source. Each test holds the
// node a function lowers to, or the type a column comes out as, and each
// refusal to its class and its full message: at the call for an argument's
// shape and a format this release does not read, at the lowering for a
// column of another type, a time zone, and an expression where a column is
// read. The plan bytes of the str_* and dt_* programs are
// frame_goldens.test.ts's; their answers ts_polars_e2e's.

import assert from "node:assert/strict";
import { test } from "node:test";

import { UnsupportedOperation } from "../src/errors.ts";
import { planOf } from "../src/frame.ts";
import { DataType, col, lit, scanParquet, type Expr, type LazyDataFrame } from "../src/index.ts";
import { col as c, encodePlan, outputFields, type Node, type Plan } from "../src/plan_tree.ts";
import { arrowName } from "../src/plan_wire.ts";
import { refused, rejected, standInReader, type StandInColumn } from "./helpers.ts";

const COLUMNS: StandInColumn[] = [
  ["id", "int64"],
  ["i32", "int32"],
  ["g", "string"],
  ["d", "date32"],
  ["d2", "date32"],
  ["t", "timestamp_us"],
  ["t2", "timestamp_us"],
  ["tms", "timestamp_ms"],
  ["tz", "timestamp_us", "UTC"],
];
const READER = standInReader(COLUMNS);

const frame = (): LazyDataFrame => scanParquet("/stand-in/e.parquet");
const plan = (lf: LazyDataFrame): Promise<Plan> => planOf(lf, READER);
/** The plan of `e` selected alone. */
const selected = (e: Expr): Promise<Plan> => plan(frame().select(e));
/** The node `e` lowers to, selected alone. */
async function nodeOf(e: Expr): Promise<Node> {
  const p = await selected(e);
  assert.equal(p.k, "project");
  return (p as Extract<Plan, { k: "project" }>).items[0]?.[1] as Node;
}
/** The Arrow type of the one column `e` gives. */
async function typeOf(e: Expr): Promise<string> {
  const [f] = outputFields(encodePlan(await selected(e)));
  return arrowName(f?.arrow_type_id as number);
}

// ---- str -------------------------------------------------------------------------------

test("each string function lowers to the engine's string node: case, length, tests of a literal text, strips and a split", async () => {
  assert.deepEqual(await nodeOf(col("g").str.toLowerCase()), { k: "string_fn", op: "lower", child: c("g") });
  assert.deepEqual(await nodeOf(col("g").str.toUpperCase()), { k: "string_fn", op: "upper", child: c("g") });
  assert.deepEqual(await nodeOf(col("g").str.lenChars()), { k: "string_fn", op: "length", child: c("g") });
  assert.deepEqual(await nodeOf(col("g").str.startsWith("a.")), { k: "string_op", op: "starts_with", child: c("g"), pattern: "a." });
  assert.deepEqual(await nodeOf(col("g").str.endsWith("z")), { k: "string_op", op: "ends_with", child: c("g"), pattern: "z" });
  assert.deepEqual(await nodeOf(col("g").str.contains("(x)", true)), { k: "string_op", op: "contains", child: c("g"), pattern: "(x)" });
  const strip = await nodeOf(col("g").str.stripChars("a.a"));
  assert.deepEqual(strip, { k: "regexp", op: "replace", child: c("g"), pattern: String.raw`^(?:a|\.)+|(?:a|\.)+$`, replacement: "", flags: "g", group: 0 });
  assert.equal((await nodeOf(col("g").str.stripCharsStart("x"))).k, "regexp");
  assert.equal((await nodeOf(col("g").str.stripCharsEnd())).k, "regexp");
  assert.deepEqual(await nodeOf(col("g").str.stripChars("").alias("g")), c("g"));
  assert.deepEqual(await nodeOf(col("g").str.split("|", { inclusive: false })), {
    k: "regexp",
    op: "split_to_array",
    child: c("g"),
    pattern: String.raw`\|`,
    replacement: "",
    flags: "",
    group: 0,
  });
  assert.equal(await typeOf(col("g").str.split("-", false)), "list");
});

test("a split is a list, which a filter refuses as its predicate", async () => {
  assert.equal(await rejected(plan(frame().filter(col("g").str.split("-"))), TypeError), "filter needs a boolean expression, and this one is of type list");
  assert.equal((await plan(frame().filter(col("g").str.startsWith("a")))).k, "filter");
});

test("the string functions refuse a pattern that is no string, a regular expression, and an inclusive or empty split, at the call", () => {
  assert.equal(refused(() => col("g").str.startsWith(1 as never), TypeError), "str.startsWith: prefix must be a string, not number");
  assert.equal(refused(() => col("g").str.endsWith(null as never), TypeError), "str.endsWith: suffix must be a string, not null");
  assert.equal(refused(() => col("g").str.stripChars(1 as never), TypeError), "str.stripChars: characters must be a string, not number");
  assert.equal(
    refused(() => col("g").str.contains("a.*"), UnsupportedOperation),
    "str.contains: a regular expression pattern is not supported yet; match the text itself with str.contains(pattern, true)",
  );
  assert.equal(refused(() => col("g").str.contains("a", "yes" as never), TypeError), "str.contains: literal must be a boolean");
  assert.equal(
    refused(() => col("g").str.split("-", true), UnsupportedOperation),
    "str.split(inclusive true) keeps each separator on the piece before it, which this release does not build: split with inclusive false",
  );
  assert.equal(
    refused(() => col("g").str.split(""), UnsupportedOperation),
    "str.split: an empty separator splits between characters, which this release does not build: give a separator with a character in it",
  );
  assert.equal(
    refused(() => col("g").str.split("-", { at: 1 } as never), TypeError),
    `the split options has no option "at"; its options are inclusive`,
  );
});

// ---- reading text ------------------------------------------------------------------------

test("text is read as a Date, or a Datetime of the unit asked for, by ISO 8601 or a format of the directives a format reads", async () => {
  assert.equal(await typeOf(col("g").str.toDate()), "date32");
  assert.equal(await typeOf(col("g").str.toDate("%d%%%m%%%Y", { strict: false, exact: true, cache: false })), "date32");
  assert.equal(await typeOf(col("g").str.toDatetime()), "timestamp_us");
  assert.equal(await typeOf(col("g").str.toDatetime("%Y-%m-%d %H:%M:%S%.f", { timeUnit: "ms" })), "timestamp_ms");
  assert.equal(await typeOf(col("g").str.toDatetime(undefined, { timeUnit: "ns", timeZone: null as never })), "timestamp_ns");
  assert.equal(await typeOf(col("g").str.strptime(DataType.Date, "%Y/%m/%d")), "date32");
  assert.equal(await typeOf(col("g").str.strptime(DataType.Datetime("ms"), "%Y %H", { strict: false })), "timestamp_ms");
});

test("a format that names a time of day for a Date is refused at collect, quoted as the Python frame quotes it", async () => {
  const refusedAs = (e: Expr): Promise<string> => rejected(selected(e), UnsupportedOperation);
  assert.equal(await refusedAs(col("g").str.toDate("%H'\\\t\x01\x7f")), String.raw`str.toDate reads a date, and the format "%H'\\\t\x01\x7f" names a time of day`);
  assert.equal(await refusedAs(col("g").str.toDate(`%H'"`)), String.raw`str.toDate reads a date, and the format '%H\'"' names a time of day`);
  assert.equal(await refusedAs(col("g").str.toDate("%S%.f")), "str.toDate reads a date, and the format '%S%.f' names a time of day");
});

test("a format of a directive a read does not take, a lone % or a directive twice is refused at collect", async () => {
  const refusedAs = (e: Expr): Promise<string> => rejected(selected(e), UnsupportedOperation);
  assert.equal(
    await refusedAs(col("g").str.toDate("%b %Y")),
    "str.toDate: the format directive %b is not supported: a format reads %Y, %m, %d, %H, %M, %S, %.f and %%, and other text as it is",
  );
  assert.equal(
    await refusedAs(col("g").str.toDatetime("%Y-%")),
    "str.toDatetime: the format directive a lone % is not supported: a format reads %Y, %m, %d, %H, %M, %S, %.f and %%, and other text as it is",
  );
  assert.equal(await refusedAs(col("g").str.toDate("%Y-%Y")), "str.toDate: the format names %Y twice");
});

test("a read refuses options of the wrong shape or value at the call", () => {
  assert.equal(refused(() => col("g").str.toDate(1 as never), TypeError), "str.toDate: format must be a string");
  assert.equal(refused(() => col("g").str.toDate(undefined, { strict: 1 as never }), TypeError), "str.toDate: strict must be a boolean");
  assert.equal(
    refused(() => col("g").str.toDate(undefined, { exact: false }), UnsupportedOperation),
    "str.toDate: exact false is not supported: the format matches the whole text",
  );
  assert.equal(
    refused(() => col("g").str.toDatetime(undefined, { timeZone: "UTC" }), UnsupportedOperation),
    `str.toDatetime: the time zone "UTC" is not supported: a komira Datetime has no time zone`,
  );
  assert.equal(
    refused(() => col("g").str.toDatetime(undefined, { timeUnit: "s" as never }), UnsupportedOperation),
    `str.toDatetime: the time unit "s" is not one of 'ms', 'us' or 'ns'`,
  );
  assert.equal(
    refused(() => col("g").str.strptime(DataType.Int64), UnsupportedOperation),
    "str.strptime: the dtype Int64 is not supported: give DataType.Date or DataType.Datetime('ms' | 'us' | 'ns')",
  );
  assert.equal(refused(() => col("g").str.strptime("Date" as never), TypeError), "str.strptime takes a DataType, DataType.Int64 say, not string");
});

test("a read of a column that is not text, or of an expression, is refused at collect", async () => {
  assert.equal(await rejected(selected(col("id").str.toDate()), TypeError), "str.toDate needs a String expression, and this one is of type int64");
  assert.equal(
    await rejected(selected(col("g").str.toLowerCase().str.toDatetime()), UnsupportedOperation),
    "str.toDatetime reads a column of text, and this is an expression: add it as a column with withColumns first, then parse that column",
  );
});

// ---- dt ----------------------------------------------------------------------------------

test("dt.truncate keeps a Date a Date and a Datetime's unit; date is the same namespace as dt", async () => {
  assert.deepEqual(await nodeOf(col("d").dt.truncate("1mo")), { k: "extract", unit: "trunc_month", child: c("d") });
  assert.equal(await typeOf(col("tms").date.truncate("1w")), "timestamp_ms");
  assert.equal(await typeOf(col("d").dt.truncate("1d")), "date32");
});

test("dt.truncate refuses a duration that is no string, a multiple of a unit and another unit at the call, and a column of another type or a time zone at collect", async () => {
  assert.equal(refused(() => col("d").dt.truncate(1 as never), TypeError), "dt.truncate: every must be a duration string such as '1w', not number");
  assert.equal(
    refused(() => col("d").dt.truncate("2d" as never), UnsupportedOperation),
    "dt.truncate: every='2d' is a multiple of a unit, and the plan cuts to one whole day, week or month: use '1d', '1w' or '1mo'",
  );
  assert.equal(
    refused(() => col("d").dt.truncate("1h" as never), UnsupportedOperation),
    "dt.truncate: every='1h' is not a duration this release truncates to: use '1d', '1w' or '1mo'",
  );
  assert.equal(await rejected(selected(col("id").dt.truncate("1d")), TypeError), "dt.truncate needs a Date or a Datetime expression, and this one is of type int64");
  assert.equal(
    await rejected(selected(col("tz").dt.truncate("1d")), UnsupportedOperation),
    "dt.truncate of a Datetime with the time zone UTC is not supported: polars truncates it by the local day, which the plan does not compute",
  );
});

test("dt.epoch counts days of a Date as an Int32 and finer or coarser units of a Datetime as an Int64", async () => {
  assert.equal(await typeOf(col("d").dt.epoch("d")), "int32");
  assert.equal(await typeOf(col("t").dt.epoch("d")), "int32");
  assert.equal(await typeOf(col("tms").dt.epoch("us")), "int64");
  assert.equal(await typeOf(col("tms").dt.epoch("ns")), "int64");
  assert.equal(await typeOf(col("t").dt.epoch("s")), "int64");
  assert.equal(await typeOf(col("t").dt.epoch()), "int64");
});

test("dt.epoch refuses a unit it does not count at the call, and a column that is no Date or Datetime or has a time zone at collect", async () => {
  assert.equal(refused(() => col("t").dt.epoch("h" as never), UnsupportedOperation), `dt.epoch: timeUnit "h" is not one of 'ns', 'us', 'ms', 's' or 'd'`);
  assert.equal(await rejected(selected(col("g").dt.epoch()), TypeError), "dt.epoch needs a Date or a Datetime expression, and this one is of type string");
  assert.equal(await rejected(selected(col("tz").dt.epoch()), UnsupportedOperation), "dt.epoch of a Datetime with the time zone UTC is not supported");
});

test("a difference of two Dates or of two Datetimes of one unit is a Duration, whose dt.totalDays and dt.totalSeconds are whole or fractional", async () => {
  assert.equal(await typeOf(col("d").sub(col("d2"))), "duration_us");
  assert.equal(await typeOf(col("tms").minus(col("tms"))), "duration_ms");
  assert.equal(await typeOf(col("t").sub(col("t2")).dt.totalDays()), "int64");
  assert.equal(await typeOf(col("t").sub(col("t2")).dt.totalSeconds({ fractional: true })), "float64");
  assert.equal(await typeOf(col("d").sub(col("d2")).dt.totalDays(true)), "float64");
});

test("dt.totalDays and dt.totalSeconds refuse a fractional that is no boolean at the call, and a column that is no Duration at collect", async () => {
  assert.equal(refused(() => col("t").dt.totalSeconds("yes" as never), TypeError), "dt.totalSeconds: fractional must be a boolean");
  assert.equal(
    refused(() => col("t").dt.totalDays({ whole: true } as never), TypeError),
    `the dt.totalDays options has no option "whole"; its options are fractional`,
  );
  assert.equal(await rejected(selected(col("i32").dt.totalDays()), TypeError), "dt.totalDays needs a Duration expression, and this one is of type int32");
});

test("any other arithmetic of a Date, a Datetime or a Duration is refused at collect, naming each side as polars names its type", async () => {
  const refusedAs = (e: Expr): Promise<string> => rejected(selected(e), UnsupportedOperation);
  const why = "is not supported: a Date or a Datetime takes - of one of its own kind, which gives a Duration";
  assert.equal(await refusedAs(col("d").add(1)), `a Date + a literal ${why}`);
  assert.equal(await refusedAs(lit(1).mul(col("t"))), `a literal * a Datetime('us') ${why}`);
  assert.equal(await refusedAs(col("d").sub(col("t"))), `a Date - a Datetime('us') ${why}`);
  assert.equal(await refusedAs(col("d").sub(col("d2")).add(col("i32"))), `a Duration('us') + an int32 ${why}`);
  assert.equal(
    await refusedAs(col("t").sub(col("tms"))),
    "Datetime('us') - Datetime('ms') is not supported: the two Datetimes have different units; cast one to the other's unit first",
  );
  assert.equal(
    await refusedAs(col("tz").sub(col("t"))),
    "- of a Datetime with the time zone UTC is not supported: a komira Datetime is computed without a time zone",
  );
});

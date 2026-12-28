// The expressions a query writes beside its verbs, as plans with no library
// over a stand-in Parquet source: `when`, `coalesce`, `concatString`, `date`,
// `len` and `lit` of a Date; an Expr's `fillNull`, `isIn`, `abs`, `round`,
// `sqrt` and `pow`; the regular expressions, replacements, extracts and
// slices of `str`; the parts of `dt`; and the casts from text and from a
// decimal. Each test holds a type a column comes out as, a node an argument
// changes, or a refusal to its class and its full message: at the call for an
// argument's shape, at the lowering for a column of another type. The plan
// bytes of the programs of frame_expr_programs.ts are frame_goldens.test.ts's;
// their answers ts_polars_e2e's.

import assert from "node:assert/strict";
import { test } from "node:test";

import { UnsupportedOperation } from "../src/errors.ts";
import { planOf } from "../src/frame.ts";
import { DataType, coalesce, col, concatString, date, len, lit, scanParquet, when, type Expr } from "../src/index.ts";
import {
  cast,
  col as c,
  compare,
  encodePlan,
  litNode,
  outputFields,
  roundDigits,
  substring,
  unary,
  when as whenNode,
  type Node,
  type Plan,
} from "../src/plan_tree.ts";
import { arrowName } from "../src/plan_wire.ts";
import { refused, rejected, standInReader, type StandInColumn } from "./helpers.ts";

const COLUMNS: StandInColumn[] = [
  ["id", "int64"],
  ["i32", "int32"],
  ["f32", "float32"],
  ["y", "float64"],
  ["g", "string"],
  ["flag", "bool"],
  ["dec", "decimal128"],
  ["d", "date32"],
  ["t", "timestamp_us"],
  ["tms", "timestamp_ms"],
  ["ts", "timestamp_s"],
  ["tz", "timestamp_us", "UTC"],
];
const READER = standInReader(COLUMNS);

/** The plan of a select of `e`, and of a column beside it: a literal alone has no rows. */
const planned = (e: Expr): Promise<Plan> => planOf(scanParquet("/stand-in/e.parquet").select(e, col("id").alias("beside")), READER);
/** The node `e` lowers to. */
async function nodeOf(e: Expr): Promise<Node> {
  const p = await planned(e);
  assert.equal(p.k, "project");
  return (p as Extract<Plan, { k: "project" }>).items[0]?.[1] as Node;
}
/** The name and the Arrow type of the column `e` gives. */
async function columnOf(e: Expr): Promise<[string, string]> {
  const [f] = outputFields(encodePlan(await planned(e)));
  return [f?.name as string, arrowName(f?.arrow_type_id as number)];
}
const typeOf = async (e: Expr): Promise<string> => (await columnOf(e))[1];
const unsupported = (e: Expr): Promise<string> => rejected(planned(e), UnsupportedOperation);

// ---- when ------------------------------------------------------------------------------

test("a when is named after its first then, and is of the type its branches share", async () => {
  assert.deepEqual(await columnOf(when(col("flag")).then(col("i32")).otherwise(col("id"))), ["i32", "int64"]);
  assert.deepEqual(await columnOf(when(col("flag")).then(1).otherwise(2)), ["literal", "int32"]);
  assert.deepEqual(await columnOf(when(col("flag")).then(col("f32")).otherwise(0.5).alias("x")), ["x", "float32"]);
  assert.deepEqual(await columnOf(when(col("flag")).then(null).otherwise(col("g")).alias("s")), ["s", "string"]);
});

test("a when shares its first branches: a chain built twice from one then is two CASEs", async () => {
  const start = when(col("id").gt(1)).then(1);
  const longer = await nodeOf(start.when(col("id").gt(0)).then(2).otherwise(3));
  const shorter = await nodeOf(start.otherwise(3));
  const casesOf = (n: Node): number => (n.k === "cast" && n.child.k === "when" ? n.child.cases.length : -1);
  assert.deepEqual([casesOf(longer), casesOf(shorter)], [2, 1]);
});

test("when refuses at the call a condition that is no Expr, and a branch that is a bare string or no literal", () => {
  assert.equal(refused(() => when(true as never), TypeError), "when: the condition must be an Expr, not boolean");
  assert.equal(refused(() => when(null as never), TypeError), "when: the condition must be an Expr, not null");
  assert.equal(refused(() => when(col("flag")).then("a" as never), TypeError), 'then: write a text as lit("a") and a column as col("a")');
  assert.equal(refused(() => when(col("flag")).then(1).when("flag" as never), TypeError), "when: the condition must be an Expr, not string");
  assert.equal(refused(() => when(col("flag")).then(1).otherwise("a" as never), TypeError), 'otherwise: write a text as lit("a") and a column as col("a")');
  assert.equal(
    refused(() => when(col("flag")).then({} as never), TypeError),
    "a literal must be null, a boolean, a number, a bigint, a string or a Date, not object",
  );
});

test("when refuses at collect a condition that is no boolean, and branches the engine has no CASE of", async () => {
  assert.equal(await rejected(planned(when(col("g")).then(1).otherwise(2)), TypeError), "when needs a boolean expression, and this one is of type string");
  assert.equal(await unsupported(when(col("flag")).then(null).otherwise(null)), "when: every branch is null; give one branch a value");
  assert.equal(await unsupported(when(col("flag")).then(col("g")).otherwise(1)), "when: the branches mix strings and numbers; cast them to one type first");
  assert.equal(
    await unsupported(when(col("flag")).then(col("flag")).otherwise(col("g"))),
    "when: a branch of type bool is not supported yet; the branches must be numbers (int32, int64, float32, float64) or strings",
  );
});

// ---- nulls -----------------------------------------------------------------------------

test("fillNull gives the type the value and the fill share, and a string is the text, not a column", async () => {
  assert.deepEqual(await columnOf(col("i32").fillNull(0)), ["i32", "int32"]);
  assert.deepEqual(await columnOf(col("i32").fillNull(0.5)), ["i32", "float64"]);
  assert.deepEqual(await columnOf(col("g").fillNull("id")), ["g", "string"]);
});

test("fillNull refuses no value, a limit, a strategy the plan does not build, and a fill of another kind", async () => {
  assert.equal(refused(() => col("y").fillNull(undefined as never), TypeError), "fillNull needs a value or a strategy");
  assert.equal(refused(() => col("y").fillNull(null as never), TypeError), "fillNull needs a value or a strategy");
  assert.equal(refused(() => col("y").fillNull("forward", 1), UnsupportedOperation), "fillNull: a limit is not supported; every null is filled");
  for (const strategy of ["mean", "min", "max", "zero", "one"] as const) {
    assert.equal(
      refused(() => col("y").fillNull(strategy), UnsupportedOperation),
      `fillNull: the strategy '${strategy}' is not supported; 'forward' and 'backward' are, or fill with a value`,
    );
  }
  assert.equal(await unsupported(col("y").fillNull("none")), "fillNull: the branches mix strings and numbers; cast them to one type first");
});

test("coalesce is named after its first expression, reads a string as a column, and refuses no expression and mixed ones", async () => {
  assert.deepEqual(await columnOf(coalesce("i32", col("id"), 0)), ["i32", "int64"]);
  assert.deepEqual(await nodeOf(coalesce("g").alias("g")), c("g"));
  assert.equal(refused(() => coalesce(), TypeError), "coalesce needs at least one expression");
  assert.equal(refused(() => coalesce([]), TypeError), "coalesce needs at least one expression");
  assert.equal(await unsupported(coalesce("g", "id")), "coalesce: the branches mix strings and numbers; cast them to one type first");
  assert.equal(await rejected(planned(coalesce("nope", "id")), RangeError), `no column named 'nope' in this frame; the frame's columns are: ${COLUMNS.map(([n]) => n).join(", ")}`);
});

// ---- isIn --------------------------------------------------------------------------------

test("isIn takes up to 64 values and drops a null among them, which no value equals", async () => {
  const values = Array.from({ length: 64 }, (_, i) => i);
  assert.equal(await typeOf(col("id").isIn(values, false)), "bool");
  assert.deepEqual(await nodeOf(col("id").isIn([null, 7])), compare("eq", c("id"), litNode(7n)));
  assert.equal(
    refused(() => col("id").isIn([...values, 64]), UnsupportedOperation),
    "isIn takes at most 64 values, and was given 65; join with a frame of the values instead",
  );
});

test("isIn refuses at the call a column in place of an array, nullsEquals true, and a value no literal holds", () => {
  assert.equal(refused(() => col("id").isIn("g" as never), UnsupportedOperation), "isIn takes an array of values, not string: a list column is not supported");
  assert.equal(refused(() => col("id").isIn(col("g") as never), UnsupportedOperation), "isIn takes an array of values, not object: a list column is not supported");
  assert.equal(
    refused(() => col("id").isIn([1], true), UnsupportedOperation),
    "isIn: nullsEquals true is not supported: a null is in no list; add .or(expr.isNull()) to keep it",
  );
  assert.equal(refused(() => col("id").isIn([1], 1 as never), TypeError), "isIn: nullsEquals must be a boolean");
  assert.equal(
    refused(() => col("id").isIn([col("g")] as never), TypeError),
    "a literal must be null, a boolean, a number, a bigint, a string or a Date, not object",
  );
});

// ---- math --------------------------------------------------------------------------------

test("abs and round keep their operand's type; sqrt and pow are a Float32 of a Float32, else a Float64", async () => {
  for (const [name, type] of [
    ["id", "int64"],
    ["i32", "int32"],
    ["f32", "float32"],
    ["y", "float64"],
  ] as const) {
    const float = type === "float32" ? "float32" : "float64";
    const got = await Promise.all([col(name).abs(), col(name).round(1), col(name).sqrt(), col(name).pow(2)].map(columnOf));
    assert.deepEqual(got, [type, type, float, float].map((t) => [name, t]));
  }
});

test("round goes to the even digit on a tie unless told, and an integer is already round", async () => {
  assert.deepEqual(await nodeOf(col("y").round(2)), roundDigits("round_half_even", c("y"), 2));
  assert.deepEqual(await nodeOf(col("y").round(0, "halfawayfromzero")), roundDigits("round", c("y"), 0));
  assert.deepEqual(await nodeOf(col("y").round({ decimals: 1 })), roundDigits("round_half_even", c("y"), 1));
  assert.deepEqual(await nodeOf(col("id").round(3).alias("id")), c("id"));
  assert.deepEqual(await nodeOf(lit(7).round(3)), cast(litNode(7n), "int32"));
});

test("the math functions refuse a wrong argument at the call and a value that is no number at collect", async () => {
  assert.equal(refused(() => col("y").round("2" as never), TypeError), "round: decimals must be a number, not string");
  assert.equal(refused(() => col("y").round(null as never), TypeError), "round: decimals must be a number, not null");
  assert.equal(refused(() => col("y").round(-1), RangeError), "round: decimals must be a whole number from 0 to 2147483647, not -1");
  assert.equal(refused(() => col("y").round(1.5), RangeError), "round: decimals must be a whole number from 0 to 2147483647, not 1.5");
  assert.equal(refused(() => col("y").round(1, "up" as never), RangeError), `round: mode must be 'halftoeven' or 'halfawayfromzero', not "up"`);
  assert.equal(refused(() => col("y").pow("2" as never), TypeError), "pow: exponent must be a number, not string");
  assert.equal(refused(() => col("y").pow(null as never), TypeError), "pow: exponent must be a number, not null");
  const why = (found: string): string => `needs a number (int32, int64, float32, float64), and this one is of type ${found}; cast it to one first`;
  assert.equal(await unsupported(col("g").abs()), `abs ${why("string")}`);
  assert.equal(await unsupported(col("flag").round(1)), `round ${why("bool")}`);
  assert.equal(await unsupported(col("dec").sqrt()), `sqrt ${why("decimal128")}`);
  assert.equal(await unsupported(col("d").pow(2)), `pow ${why("date32")}`);
});

// ---- str ---------------------------------------------------------------------------------

/** The pattern and the replacement a regular expression of `e` carries. */
async function regexpOf(e: Expr): Promise<[string, string]> {
  const n = await nodeOf(e);
  assert.equal(n.k, "regexp");
  const r = n as Extract<Node, { k: "regexp" }>;
  return [r.pattern, r.replacement];
}

test("a RegExp is its source under the flags i, m and s; u is how every pattern is read", async () => {
  assert.deepEqual(await regexpOf(col("g").str.contains(/a\/b/)), ["a/b", ""]);
  assert.deepEqual(await regexpOf(col("g").str.contains(/a/ims)), ["(?ims)a", ""]);
  assert.deepEqual(await regexpOf(col("g").str.contains(/\\\/a/u)), [String.raw`\\/a`, ""]);
});

test("a replacement names groups as $1 or ${1}, $$ is a dollar sign, and a group the pattern lacks is empty", async () => {
  const cases: [string, string, string][] = [
    ["(a)(b)", "$2${1}0", String.raw`\2\10`],
    ["(a)", "$$1 $ $", "$1 $ $"],
    ["(a)", String.raw`\1`, String.raw`\\1`],
    ["(?:a)[(](?i:b)\\(", "<$1>", "<>"],
    ["(?P<n>a)[^](](?<m>b)", "$1$2$3", String.raw`\1\2`],
    ["[](](a)[[:alpha:](]", "$1$2", String.raw`\1`],
    ["a", "${1", "${1"],
  ];
  for (const [pattern, value, want] of cases) {
    assert.deepEqual(await regexpOf(col("g").str.replaceAll(pattern, value)), [pattern, want], pattern);
  }
});

test("a literal replacement is the text itself, and a replacement of the first empty text goes before the string", async () => {
  assert.deepEqual(await regexpOf(col("g").str.replace("a.b", String.raw`$1\2`, true)), [String.raw`a\.b`, String.raw`$1\\2`]);
  assert.deepEqual(await regexpOf(col("g").str.replace("", ">", true, 1)), ["", ">"]);
});

test("the regular expression functions refuse at the call a pattern, a flag, a value or a group they do not take", () => {
  const s = col("g").str;
  assert.equal(refused(() => s.contains(1 as never), TypeError), "str.contains: pattern must be a string or a RegExp, not number");
  assert.equal(refused(() => s.contains(null as never), TypeError), "str.contains: pattern must be a string or a RegExp, not null");
  assert.equal(refused(() => s.contains(/a/, true), TypeError), "str.contains: a RegExp is no literal text; give the text as a string");
  assert.equal(refused(() => s.contains(/a/g), UnsupportedOperation), "str.contains: the flag 'g' of a RegExp is not supported; the flags i, m, s and u are");
  assert.equal(
    refused(() => s.contains("a", false, false), UnsupportedOperation),
    "str.contains: strict false is not supported: a pattern the engine cannot read fails the query",
  );
  assert.equal(refused(() => s.replace("a", 1 as never), TypeError), "str.replace: value must be a string, not number");
  assert.equal(
    refused(() => s.replace("a", "b", false, 2), UnsupportedOperation),
    "str.replace: n 2 is not supported; it replaces the first match, and str.replaceAll every one",
  );
  assert.equal(
    refused(() => s.replaceAll("(a)", "$x"), UnsupportedOperation),
    "str.replaceAll: the group $x of the replacement is not supported; name a group by its number, 0 to 9",
  );
  assert.equal(
    refused(() => s.replaceAll("a", "${10}"), UnsupportedOperation),
    "str.replaceAll: the group $10 of the replacement is not supported; name a group by its number, 0 to 9",
  );
  assert.equal(
    refused(() => s.replaceAll("", "x", true), UnsupportedOperation),
    "str.replaceAll: an empty text is found between characters, which this release does not build: give a text with a character in it",
  );
  assert.equal(refused(() => s.extract("(a)", "1" as never), TypeError), "str.extract: groupIndex must be a number, not string");
  assert.equal(refused(() => s.extract("(a)", 10), RangeError), "str.extract: groupIndex must be a whole number from 0 to 9, not 10");
  assert.equal(refused(() => s.extract("(a)", 2), RangeError), "str.extract: groupIndex 2 is past the last group of the pattern, which has 1");
});

test("slice counts from 0, or from the end when its start is negative, to the end when it has no length", async () => {
  assert.deepEqual(await nodeOf(col("g").str.slice(0, 2)), substring(c("g"), 1, 2));
  assert.deepEqual(await nodeOf(col("g").str.slice(-2)), substring(c("g"), -2, -1));
  assert.deepEqual(await nodeOf(col("g").str.slice(3, undefined)), substring(c("g"), 4, -1));
});

test("slice refuses at the call a start or a length that is no whole number, and a negative start with a length", () => {
  const s = col("g").str;
  assert.equal(refused(() => s.slice("1" as never), TypeError), "str.slice: start must be a number, not string");
  assert.equal(refused(() => s.slice(0.5), RangeError), "str.slice: start must be a whole number from -2147483647 to 2147483646, not 0.5");
  assert.equal(refused(() => s.slice(0, -1), RangeError), "str.slice: length must be a whole number from 0 to 2147483647, not -1");
  assert.equal(
    refused(() => s.slice(-3, 2), UnsupportedOperation),
    "str.slice: a length beside a negative start is not supported; slice twice: str.slice(-3).str.slice(0, 2)",
  );
});

test("the string functions refuse at collect a value that is no string", async () => {
  const s = col("id").str;
  for (const [verb, e] of [
    ["str.contains", s.contains("a")],
    ["str.extract", s.extract("(a)", 1)],
    ["str.replace", s.replace("a", "b")],
    ["str.replaceAll", s.replaceAll("a", "b", true)],
    ["str.slice", s.slice(1)],
  ] as const) {
    assert.equal(await rejected(planned(e), TypeError), `${verb} needs a String expression, and this one is of type int64`);
  }
});

test("concatString joins with a comma and leaves nulls out unless told, naming the column after its first expression", async () => {
  assert.deepEqual(await columnOf(concatString(["g", "id"])), ["g", "string"]);
  assert.deepEqual(await nodeOf(concatString(["g"])), { k: "string_fn_n", op: "concat_ws", args: [litNode(","), c("g")] });
  assert.deepEqual(await nodeOf(concatString([lit(null), "g"])), { k: "string_fn_n", op: "concat_ws", args: [litNode(","), cast(litNode(null), "string"), c("g")] });
});

test("concatString with ignoreNulls false is null where an operand is null, and has no test for a literal", async () => {
  const joined = (args: Node[]): Node => ({ k: "string_fn_n", op: "concat", args });
  assert.deepEqual(await nodeOf(concatString([lit("a"), lit("b")], "-", false)), joined([litNode("a"), litNode("-"), litNode("b")]));
  assert.deepEqual(await nodeOf(concatString({ exprs: ["g", lit("b")], sep: "", ignoreNulls: false })), whenNode([[unary("is_null", c("g")), c("g")]], joined([c("g"), litNode("b")])));
});

test("concatString refuses no expression, a separator or an ignoreNulls of another type, and a value it does not write as text", async () => {
  assert.equal(refused(() => concatString("g" as never), TypeError), "concatString: exprs must be an array of column names and Exprs");
  assert.equal(refused(() => concatString([]), TypeError), "concatString needs at least one expression");
  assert.equal(refused(() => concatString(["g"], 1 as never), TypeError), "concatString: sep must be a string, not number");
  assert.equal(refused(() => concatString(["g"], ",", 1 as never), TypeError), "concatString: ignoreNulls must be a boolean");
  assert.equal(
    refused(() => concatString({ exprs: ["g"], separator: "," } as never), TypeError),
    `the concatString options has no option "separator"; its options are exprs, sep, ignoreNulls`,
  );
  assert.equal(await unsupported(concatString(["g", "flag"])), "concatString: 'flag' is of type bool, not a string or a number; cast it to one first");
});

// ---- dates -------------------------------------------------------------------------------

test("a date literal is a Date named date, and a literal of a JavaScript Date a Datetime of microseconds", async () => {
  assert.deepEqual(await columnOf(date(2026, 9, 1)), ["date", "date32"]);
  assert.deepEqual(await nodeOf(date(1, 1, 1)), litNode({ days: -719_162 }));
  assert.deepEqual(await nodeOf(date(9999, 12, 31)), litNode({ days: 2_932_896 }));
  assert.deepEqual(await columnOf(lit(new Date(5))), ["literal", "timestamp_us"]);
  assert.deepEqual(await nodeOf(col("t").eq(new Date(-5))), compare("eq", c("t"), litNode({ micros: -5000n })));
});

test("a Date column beside a JavaScript Date is compared by day when the Date is a midnight, and refused when it is not", async () => {
  assert.deepEqual(await nodeOf(col("d").gt(new Date("2026-09-01T00:00:00Z"))), compare("gt", c("d"), litNode({ days: 20697 })));
  assert.deepEqual(await nodeOf(lit(new Date(0)).ltEq(col("d")).alias("x")), compare("le", litNode({ days: 0 }), c("d")));
  assert.equal(
    await unsupported(col("d").gt(new Date("2026-09-01T00:00:01Z"))),
    "a comparison of a Date with a Datetime literal that is not a midnight is not supported; give the day with date(year, month, day)",
  );
  assert.deepEqual(await nodeOf(col("d").isIn([new Date(0)])), compare("eq", c("d"), litNode({ days: 0 })));
});

test("a Datetime with a time zone is not compared with a date literal, on either side or in a list", async () => {
  const why = "a comparison of a Datetime with the time zone UTC with a date literal is not supported: a literal has no time zone";
  for (const e of [col("tz").gt(new Date(0)), col("tz").gt(date(2026, 9, 1)), lit(new Date(0)).lt(col("tz")), col("tz").isIn([new Date(0)])]) {
    assert.equal(await unsupported(e), why);
  }
});

test("a difference with a date literal is a Duration of the column's unit", async () => {
  assert.equal(await typeOf(col("d").sub(date(2026, 9, 1))), "duration_us");
  assert.equal(await typeOf(date(2026, 9, 1).sub(col("d"))), "duration_us");
  assert.equal(await typeOf(col("tms").sub(new Date(0))), "duration_ms");
  assert.equal(await typeOf(lit(new Date(0)).sub(col("ts"))), "duration_s");
  assert.equal(await typeOf(lit(new Date(0)).sub(new Date(5))), "duration_us");
});

test("date literals refuse a day the calendar lacks, a part that is no number, and a Date with no time", async () => {
  assert.equal(refused(() => date(2027, 2, 29), RangeError), "date: 2027-2-29 is not a day of the calendar from year 1 to 9999");
  assert.equal(refused(() => date(0, 1, 1), RangeError), "date: 0-1-1 is not a day of the calendar from year 1 to 9999");
  assert.equal(refused(() => date(10000, 1, 1), RangeError), "date: 10000-1-1 is not a day of the calendar from year 1 to 9999");
  assert.equal(refused(() => date(2026.5, 1, 1), RangeError), "date: 2026.5-1-1 is not a day of the calendar from year 1 to 9999");
  assert.equal(
    refused(() => date("y" as never, 1, 1), UnsupportedOperation),
    "date takes a year, a month and a day as numbers, not string: a date made of columns is not supported",
  );
  assert.equal(refused(() => lit(new Date(NaN)), RangeError), "a literal Date must hold a time, and this one is an Invalid Date");
  const why = "is not supported: a Date or a Datetime takes - of one of its own kind, which gives a Duration";
  assert.equal(await unsupported(col("d").add(date(2026, 10, 1))), `a Date + a Date ${why}`);
  assert.equal(await unsupported(col("t").sub(date(2026, 10, 1))), `a Datetime('us') - a Date ${why}`);
  assert.equal(await unsupported(col("ts").sub(new Date(5))), "Datetime('s') - a Datetime literal that is not a whole number of its ticks is not supported");
});

test("dt.year, dt.month and dt.day are Int32 columns, and refuse a value with no date and one with a time zone", async () => {
  for (const [part, e, i, z] of [
    ["year", col("t").dt.year(), col("id").dt.year(), col("tz").dt.year()],
    ["month", col("t").dt.month(), col("id").dt.month(), col("tz").dt.month()],
    ["day", col("t").dt.day(), col("id").dt.day(), col("tz").dt.day()],
  ] as const) {
    assert.deepEqual(await columnOf(e), ["t", "int32"]);
    assert.equal(await rejected(planned(i), TypeError), `dt.${part} needs a Date or a Datetime expression, and this one is of type int64`);
    assert.equal(await unsupported(z), `dt.${part} of a Datetime with the time zone UTC is not supported`);
  }
});

// ---- casts and len -----------------------------------------------------------------------

test("a cast reads each number type from text, and only Float64 from a decimal", async () => {
  for (const [dtype, type] of [
    [DataType.Int32, "int32"],
    [DataType.Int64, "int64"],
    [DataType.Float32, "float32"],
    [DataType.Float64, "float64"],
  ] as const) {
    assert.equal(await typeOf(col("g").cast(dtype)), type);
    assert.equal(await typeOf(col("g").cast(dtype, true)), type);
  }
  assert.equal(await typeOf(col("dec").cast(DataType.Float64)), "float64");
  assert.equal(await unsupported(col("dec").cast(DataType.Int64)), "cast: a cast from decimal128 to int64 is not supported yet");
  assert.equal(await unsupported(col("g").cast(DataType.Int8)), "cast: a cast from string to int8 is not supported yet");
});

test("len is a count of the rows named len, an Int64, and is an aggregate already", async () => {
  assert.deepEqual(await columnOf(len()), ["len", "int64"]);
  assert.equal(refused(() => len().sum(), UnsupportedOperation), "sum: 'len' is already an aggregate; an aggregate of an aggregate is not supported");
});

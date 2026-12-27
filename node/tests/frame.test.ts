// The lazy frame's verbs and expressions as plans, with no library: frames are
// scans of a stand-in source whose schema is written here, and each test
// holds the plan a frame lowers to (plan_tree.ts's nodes) to a hand-written
// tree, as python/tests/pl/test_pl_verbs.py holds komira.pl's. For each verb
// and expression: the plan, its output names and the types it lowers by; and
// each refusal, of its class with its full message, at the call for an
// argument's shape and at the lowering for a column or a type.

import assert from "node:assert/strict";
import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";

import { UnsupportedOperation } from "../src/errors.ts";
import { Expr, LazyDataFrame, LazyGroupBy, col, lit, scanParquet } from "../src/index.ts";
import { planBytes, planOf } from "../src/frame.ts";
import {
  arith,
  boolOp,
  cast,
  col as c,
  columnsOf,
  compare,
  field,
  litNode,
  unary,
  when,
  type Agg,
  type Field,
  type Node,
  type Plan,
} from "../src/plan_tree.ts";
import { arrowId, decode, encode, type ArrowName, type Message } from "../src/plan_wire.ts";
import type { SourceReader } from "../src/scan.ts";
import { refused, rejected, scratch, windowsOf } from "./helpers.ts";

/** The stand-in file; never opened. */
const PATH = "/stand-in/t.parquet";

const TYPES: [string, ArrowName][] = [
  ["id", "int64"],
  ["x", "int64"],
  ["y", "float64"],
  ["g", "string"],
  ["flag", "bool"],
  ["i32", "int32"],
  ["f32", "float32"],
  ["i8", "int8"],
  ["u16", "uint16"],
];

const fieldsOf = (types: readonly (readonly [string, ArrowName])[]): Field[] => types.map(([n, t]) => field(n, arrowId(t), true));

/** A reader whose one file is PATH with the columns `fields`; a many-file source is `source`. */
function readerOf(fields: Field[], source: Message = {}): SourceReader & { calls: string[] } {
  const calls: string[] = [];
  return {
    calls,
    parquetSchema: (p) => {
      calls.push(`schema ${p}`);
      return Promise.resolve(encode("WireSchema", { fields }));
    },
    parquetSource: (p, hive) => {
      calls.push(`source ${p} ${hive}`);
      return Promise.resolve(encode("WireParquetSource", source));
    },
    boundSource: () => assert.fail("a frame of a path binds no source"),
    csvBinding: () => assert.fail("a Parquet frame reads no CSV binding"),
    jsonBinding: () => assert.fail("a Parquet frame reads no NDJSON binding"),
  };
}

const READER = readerOf(fieldsOf(TYPES));
/** The schema as the codec reads it back: each field without the values it holds at their defaults. */
const SCHEMA = decode("WireSchema", encode("WireSchema", { fields: fieldsOf(TYPES) }));
const SCAN: Plan = { k: "scan", path: PATH, source: { parquet: { paths: [PATH], schema: SCHEMA, fs_is_local: true } } };

/** The plan of `frame` over READER. */
const plan = (frame: LazyDataFrame, reader: SourceReader = READER): Promise<Plan> => planOf(frame, reader);
const frame = (): LazyDataFrame => scanParquet(PATH);

const project = (child: Plan, ...items: [string, Node][]): Plan => ({ k: "project", child, items });
const aggregate = (child: Plan, keys: string[], ...aggs: [string, Agg][]): Plan => ({ k: "aggregate", child, keys, aggs });
const filter = (child: Plan, predicate: Node): Plan => ({ k: "filter", child, predicate });
const i = (v: number): Node => litNode(BigInt(v));
const f = (v: number): Node => litNode({ float: v });

/** The plan of `select(id, e)`: the expression `e` lowered as the column `name`. */
async function lowered(e: Expr): Promise<Node> {
  const p = await plan(frame().select("id", e));
  assert.equal(p.k, "project");
  return ((p as Extract<Plan, { k: "project" }>).items[1] as [string, Node])[1];
}

// ---- the reader ---------------------------------------------------------------------

test("scanParquet of one file is a scan of its columns, read through komira_parquet_schema at collect", async () => {
  const lf = scanParquet(PATH);
  assert.ok(lf instanceof LazyDataFrame);
  const reader = readerOf(fieldsOf(TYPES));
  assert.deepEqual(await plan(lf, reader), SCAN);
  assert.deepEqual(reader.calls, [`schema ${PATH}`]);
});

test("scanParquet of a glob, a directory, or with hivePartitioning reads komira_parquet_source in its Hive mode", async () => {
  const dir = scratch();
  const file = path.join(dir, "one.parquet");
  writeFileSync(file, "");
  mkdirSync(path.join(dir, "d"));
  const source = { paths: ["/a.parquet", "/b.parquet"], schema: { fields: fieldsOf([["v", "int64"]]) }, fs_is_local: true };
  const cases: [string, { hivePartitioning?: boolean }, string][] = [
    [path.join(dir, "*.parquet"), {}, "2"],
    [path.join(dir, "d"), {}, "0"],
    [path.join(dir, "d"), { hivePartitioning: false }, "2"],
    [file, { hivePartitioning: true }, "1"],
    [path.join(dir, "{a,b}.parquet"), { hivePartitioning: true }, "1"],
  ];
  for (const [p, options, hive] of cases) {
    const reader = readerOf([], source);
    assert.deepEqual(await plan(scanParquet(p, options), reader), { k: "scan", path: p, source: { parquet: source } }, p);
    assert.deepEqual(reader.calls, [`source ${p} ${hive}`]);
  }
  // A file that exists is one file, whatever its name holds; and so is a path that names nothing.
  const odd = path.join(dir, "[x].parquet");
  writeFileSync(odd, "");
  for (const p of [odd, path.join(dir, "missing.parquet")]) {
    const reader = readerOf([]);
    await plan(scanParquet(p, { hivePartitioning: false }), reader);
    assert.deepEqual(reader.calls, [`schema ${p}`]);
  }
});

test("the scan of Hive partitions is of the files' columns then the partition columns", async () => {
  const parquet = {
    paths: ["/t/k=1/a.parquet"],
    schema: { fields: fieldsOf([["v", "int64"]]) },
    partition_cols: fieldsOf([["k", "int64"]]),
  };
  const bytes = await planBytes(scanParquet("/t/*/*.parquet", { hivePartitioning: true }), readerOf([], parquet));
  const scanned = decode("WirePlanEnvelope", bytes).plan as Message;
  assert.deepEqual(((scanned.output_schema as Message).fields as Message[]).map((x) => x.name), ["v", "k"]);
  assert.deepEqual((((scanned.scan as Message).schema as Message).fields as Message[]).map((x) => x.name), ["v", "k"]);
});

test("scanParquet resolves a relative path and a file: URL now, and refuses options of the wrong shape", () => {
  assert.equal(refused(() => scanParquet(PATH, { hivePartitioning: "yes" as unknown as boolean }), TypeError), "hivePartitioning must be a boolean");
  assert.equal(refused(() => scanParquet(PATH, { session: {} as never }), TypeError), "session must be a Session");
  refused(() => scanParquet(PATH, { colour: 1 } as never), TypeError);
  refused(() => scanParquet(3 as never), TypeError);
});

// ---- filter ---------------------------------------------------------------------

test("filter: a predicate is the filter's; a boolean column, by Expr or by name, is compared with true", async () => {
  assert.deepEqual(await plan(frame().filter(col("y").gt(10))), filter(SCAN, compare("gt", c("y"), i(10))));
  const isTrue = filter(SCAN, compare("eq", c("flag"), litNode(true)));
  assert.deepEqual(await plan(frame().filter("flag")), isTrue);
  assert.deepEqual(await plan(frame().filter(col("flag"))), isTrue);
  assert.deepEqual(await plan(frame().filter(lit(true))), filter(SCAN, litNode(true)));
  assert.deepEqual(await plan(frame().filter(col("g").isNull().alias("n"))), filter(SCAN, unary("is_null", c("g"))));
});

test("filter refuses a predicate of another type at collect, and an argument that is no expression at the call; an aggregate in it is a window of the whole frame", async () => {
  assert.equal(await rejected(plan(frame().filter(col("x"))), TypeError), "filter needs a boolean expression, and this one is of type int64");
  assert.equal(refused(() => frame().filter(3 as never), TypeError), "filter takes an expression or a column name, not number");
  assert.equal(await rejected(plan(frame().filter("nosuch")), RangeError), "no column named 'nosuch' in this frame; the frame's columns are: id, x, y, g, flag, i32, f32, i8, u16");
  const windowed = await plan(frame().filter(col("y").sum().gt(1)));
  assert.deepEqual(windowsOf(windowed), [["sum", []]]);
  assert.deepEqual(columnsOf(windowed), columnsOf(await plan(frame())));
});

// ---- select -------------------------------------------------------------------------

test("select: columns by name and by Expr, aliased and computed, in order; the frame's own columns in order are no node", async () => {
  assert.deepEqual(
    await plan(frame().select("g", col("y").alias("price"), ["id"])),
    project(SCAN, ["g", c("g")], ["price", c("y")], ["id", c("id")]),
  );
  assert.deepEqual(await plan(frame().select(TYPES.map(([n]) => n))), SCAN);
  assert.deepEqual(await plan(frame().select("id").select("id")), project(SCAN, ["id", c("id")]));
});

test("select: an integer literal of its own is an Int32 column; a float literal a Float64", async () => {
  assert.deepEqual(
    await plan(frame().select("id", lit(1).alias("one"), lit(2.5).alias("half"), lit(2n ** 40n).alias("big"))),
    project(SCAN, ["id", c("id")], ["one", cast(i(1), "int32")], ["half", f(2.5)], ["big", litNode(2n ** 40n)]),
  );
});

test("select of aggregates is one row: the aggregate alone when each item is one, else a projection over it", async () => {
  assert.deepEqual(
    await plan(frame().select(col("x").count().alias("n"), col("y").max())),
    aggregate(SCAN, [], ["n", { func: "count", args: [c("x")] }], ["y", { func: "max", args: [c("y")] }]),
  );
  assert.deepEqual(
    await plan(frame().select(col("y").max().add(1).alias("m"))),
    project(aggregate(SCAN, [], ["__komira_agg_0", { func: "max", args: [c("y")] }]), ["m", arith("add", c("__komira_agg_0"), i(1))]),
  );
});

test("select puts an aggregate beside a row's value as a window of the whole frame; it refuses literals only, no items, a name twice and an item of another kind", async () => {
  const broadcast = await plan(frame().select(col("y").sum(), "id"));
  assert.deepEqual(windowsOf(broadcast), [["sum", []]]);
  assert.deepEqual(columnsOf(broadcast), ["y", "id"]);
  assert.equal(
    await rejected(plan(frame().select(lit(1).alias("a"), lit(2).alias("b"))), UnsupportedOperation),
    "select: an expression of literals only has no rows of the frame to give it",
  );
  assert.equal(refused(() => frame().select(), RangeError), "select needs at least one column or expression");
  assert.equal(
    refused(() => frame().select("id", col("x").alias("id")), RangeError),
    "select: the output name 'id' is produced more than once; give each expression a name of its own with .alias(...)",
  );
  assert.equal(refused(() => frame().select(3 as never), TypeError), "select takes column names and expressions, not number");
  assert.equal(refused(() => frame().select([["id"]] as never), TypeError), "select takes column names and expressions, not a nested array");
  assert.equal(refused(() => frame().select(null as never), TypeError), "select takes column names and expressions, not null");
  assert.equal(await rejected(plan(frame().select(col("y").sum().alias("s"), col("nosuch").sum())), RangeError), "no column named 'nosuch' in this frame; the frame's columns are: id, x, y, g, flag, i32, f32, i8, u16");
});

// ---- groupBy and agg ---------------------------------------------------------------

test("groupBy().agg(): the keys, then each aggregate under its name, over the frame; the design's example", async () => {
  assert.deepEqual(
    await plan(frame().filter(col("y").gt(10)).groupBy("g").agg(col("y").sum())),
    project(
      aggregate(filter(SCAN, compare("gt", c("y"), i(10))), ["g"], ["__komira_agg_0", { func: "sum", args: [c("y")] }]),
      ["g", c("g")],
      ["y", when([[unary("is_null", c("__komira_agg_0")), f(0)]], c("__komira_agg_0"))],
    ),
  );
  assert.deepEqual(
    await plan(frame().groupBy(["g", col("flag")], false).agg([col("x").max(), col("y").min().alias("lo")])),
    aggregate(SCAN, ["g", "flag"], ["x", { func: "max", args: [c("x")] }], ["lo", { func: "min", args: [c("y")] }]),
  );
  assert.deepEqual(
    await plan(frame().groupBy("g", { maintainOrder: false }).agg(col("x").count())),
    aggregate(SCAN, ["g"], ["x", { func: "count", args: [c("x")] }]),
  );
});

test("groupBy().len() counts each group's rows, named len or as given", async () => {
  assert.ok(frame().groupBy("g") instanceof LazyGroupBy);
  assert.deepEqual(await plan(frame().groupBy("g").len()), aggregate(SCAN, ["g"], ["len", { func: "count", args: [] }]));
  assert.deepEqual(await plan(frame().groupBy("g").len("n")), aggregate(SCAN, ["g"], ["n", { func: "count", args: [] }]));
  assert.equal(refused(() => frame().groupBy("g").len(3 as never), TypeError), "len: the name must be a string");
});

test("a gathered aggregate's name keeps clear of every column and output name", async () => {
  const types: [string, ArrowName][] = [...TYPES, ["__komira_agg_0", "int64"], ["___komira_agg_0", "int64"]];
  const p = await plan(frame().select(col("x").max().add(1).alias("m")), readerOf(fieldsOf(types)));
  assert.equal(((p as Extract<Plan, { k: "project" }>).child as Extract<Plan, { k: "aggregate" }>).aggs[0]?.[0], "____komira_agg_0");
});

test("groupBy and agg refuse what polars would answer otherwise or that names no column", async () => {
  assert.equal(
    refused(() => frame().groupBy("g", true), UnsupportedOperation),
    "groupBy: maintainOrder true keeps the groups in input order, and a plan has no row order; sort the result instead",
  );
  refused(() => frame().groupBy("g", { maintainOrder: true }), UnsupportedOperation);
  assert.equal(refused(() => frame().groupBy("g", "yes" as never), TypeError), "groupBy: maintainOrder must be a boolean");
  refused(() => frame().groupBy("g", { order: true } as never), TypeError);
  assert.equal(refused(() => frame().groupBy([]), RangeError), "groupBy needs at least one column");
  assert.equal(refused(() => frame().groupBy([3] as never), TypeError), "groupBy takes column names and col(...), not number");
  assert.equal(refused(() => frame().groupBy("g").agg(), RangeError), "agg needs at least one expression");
  assert.equal(
    refused(() => frame().groupBy("g").agg(col("x").max().alias("g")), RangeError),
    "agg: the output name 'g' is produced more than once; give each expression a name of its own with .alias(...)",
  );
  const notAColumn =
    "groupBy: the key 'x' is not a column of the frame under its own name, which is not supported; group by column names";
  assert.equal(await rejected(plan(frame().groupBy(col("x").add(1)).agg(col("y").max())), UnsupportedOperation), notAColumn);
  assert.equal(
    await rejected(plan(frame().groupBy(col("g").alias("k")).agg(col("y").max())), UnsupportedOperation),
    "groupBy: the key 'k' is not a column of the frame under its own name, which is not supported; group by column names",
  );
  assert.equal(await rejected(plan(frame().groupBy(col("x").sum()).agg(col("y").max())), UnsupportedOperation), notAColumn);
  assert.equal(await rejected(plan(frame().groupBy(["g", "g"]).agg(col("y").max())), RangeError), "groupBy: the column 'g' is a key more than once");
  assert.equal(
    await rejected(plan(frame().groupBy("g").agg("y")), UnsupportedOperation),
    `agg: the column 'y' is not aggregated, and polars would give a list of each group's values, which is not supported; aggregate it, for example with col("y").max()`,
  );
});

// ---- expressions ---------------------------------------------------------------------

test("the comparisons widen an Int32 or Float32 operand; a string argument is a column, any other a literal", async () => {
  assert.deepEqual(await lowered(col("i32").eq(2)), compare("eq", cast(c("i32"), "int64"), i(2)));
  assert.deepEqual(await lowered(col("f32").neq(col("y"))), compare("ne", cast(c("f32"), "float64"), c("y")));
  assert.deepEqual(await lowered(col("x").gtEq("id")), compare("ge", c("x"), c("id")));
  assert.deepEqual(await lowered(col("g").lt(lit("m"))), compare("lt", c("g"), litNode("m")));
  assert.deepEqual(await lowered(col("y").ltEq(0.5)), compare("le", c("y"), f(0.5)));
  assert.deepEqual(await lowered(col("x").gt(-0)), compare("gt", c("x"), f(-0)));
  assert.deepEqual(await lowered(col("x").eq(null)), compare("eq", c("x"), litNode(null)));
  assert.deepEqual(await lowered(col("x").eq(2n ** 70n)), compare("eq", c("x"), litNode(2n ** 70n)));
  assert.deepEqual(await lowered(col("y").eq(2 ** 60)), compare("eq", c("y"), f(2 ** 60)));
});

test("every nodejs-polars spelling of an operator is the same expression as its short name", async () => {
  const pairs: [Expr, Expr][] = [
    [col("x").equals(1), col("x").eq(1)],
    [col("x").notEquals(1), col("x").neq(1)],
    [col("x").greaterThan(1), col("x").gt(1)],
    [col("x").greaterThanEquals(1), col("x").gtEq(1)],
    [col("x").lessThan(1), col("x").lt(1)],
    [col("x").lessThanEquals(1), col("x").ltEq(1)],
    [col("x").plus(1), col("x").add(1)],
    [col("x").minus(1), col("x").sub(1)],
    [col("x").multiplyBy(1), col("x").mul(1)],
    [col("y").divideBy(2), col("y").div(2)],
    [col("x").modulo(2), col("x").rem(2)],
    [col("x").as("z"), col("x").alias("z")],
  ];
  for (const [a, b] of pairs) {
    assert.deepEqual(await lowered(a), await lowered(b), String(a));
  }
});

test("add, sub and mul: computed wide and cast back where polars' type is Int32 or Float32", async () => {
  assert.deepEqual(await lowered(col("x").add(col("y"))), arith("add", c("x"), c("y")));
  assert.deepEqual(await lowered(col("i32").add(1)), cast(arith("add", cast(c("i32"), "int64"), i(1)), "int32"));
  assert.deepEqual(await lowered(col("i32").mul(col("x"))), arith("mul", cast(c("i32"), "int64"), c("x")));
  assert.deepEqual(await lowered(col("f32").sub(1)), cast(arith("sub", cast(c("f32"), "float64"), f(1)), "float32"));
  assert.deepEqual(await lowered(col("f32").sub(col("f32"))), cast(arith("sub", cast(c("f32"), "float64"), cast(c("f32"), "float64")), "float32"));
  assert.deepEqual(await lowered(col("f32").add(col("i32"))), arith("add", cast(c("f32"), "float64"), cast(c("i32"), "int64")));
  assert.deepEqual(await lowered(col("i32").add(0.5)), arith("add", cast(c("i32"), "int64"), f(0.5)));
  assert.deepEqual(await lowered(col("u16").add(1)), arith("add", c("u16"), i(1)));
  assert.deepEqual(await lowered(col("x").add(lit(1).add(2))), arith("add", c("x"), arith("add", i(1), i(2))));
  assert.equal(
    await rejected(lowered(col("g").add(1)), UnsupportedOperation),
    "add of a string is not supported yet; the operands must be numbers",
  );
});

test("div is true division over floats and, over two integers, the quotient truncated toward zero", async () => {
  assert.deepEqual(await lowered(col("y").div(4)), arith("div", c("y"), f(4)));
  assert.deepEqual(await lowered(col("x").div(0.5)), arith("div", cast(c("x"), "float64"), f(0.5)));
  assert.deepEqual(await lowered(col("f32").div(2)), cast(arith("div", cast(c("f32"), "float64"), f(2)), "float32"));
  assert.deepEqual(await lowered(col("x").div(col("i32"))), arith("div", c("x"), cast(c("i32"), "int64")));
  assert.deepEqual(await lowered(col("i32").div(2)), cast(arith("div", cast(c("i32"), "int64"), i(2)), "int32"));
  assert.equal(
    await rejected(lowered(col("g").div(2)), UnsupportedOperation),
    "div needs numbers (int32, int64, float32, float64), and an operand is of type string",
  );
  assert.equal(
    await rejected(lowered(col("x").div(null)), UnsupportedOperation),
    "div needs numbers (int32, int64, float32, float64), and an operand is of type null",
  );
});

test("rem has the sign of the divisor: the truncating remainder plus the divisor where their signs differ", async () => {
  const r = arith("mod", c("x"), i(3));
  assert.deepEqual(await lowered(col("x").rem(3)), arith("add", r, when([[compare("lt", r, i(0)), i(3)]], i(0))));
  const neg = arith("mod", c("x"), i(-2));
  assert.deepEqual(await lowered(col("x").rem(-2)), arith("add", neg, when([[compare("gt", neg, i(0)), i(-2)]], i(0))));
  assert.deepEqual(await lowered(col("x").rem(0)), arith("mod", c("x"), i(0)));
  assert.deepEqual(await lowered(col("y").rem(Number.NaN)), arith("mod", c("y"), f(Number.NaN)));
  const fr = arith("mod", c("y"), f(1.5));
  assert.deepEqual(await lowered(col("y").rem(1.5)), arith("add", fr, when([[compare("lt", fr, i(0)), f(1.5)]], f(0))));
  const wide = cast(c("i32"), "int64");
  const cr = arith("mod", c("x"), wide);
  const differs = boolOp(
    "or",
    boolOp("and", compare("lt", cr, i(0)), compare("gt", wide, i(0))),
    boolOp("and", compare("gt", cr, i(0)), compare("lt", wide, i(0))),
  );
  assert.deepEqual(await lowered(col("x").rem(col("i32"))), arith("add", cr, when([[differs, wide]], i(0))));
  const nr = arith("mod", cast(c("i32"), "int64"), i(2));
  assert.deepEqual(
    await lowered(col("i32").rem(2)),
    cast(arith("add", nr, when([[compare("lt", nr, i(0)), i(2)]], i(0))), "int32"),
  );
  const fx = arith("mod", cast(c("x"), "float64"), f(2.5));
  assert.deepEqual(
    await lowered(col("x").rem(2.5).add(0)),
    arith("add", arith("add", fx, when([[compare("lt", fx, i(0)), f(2.5)]], f(0))), i(0)),
  );
});

test("and, or and not take boolean expressions, a boolean column compared with true; another type is refused", async () => {
  const flag = compare("eq", c("flag"), litNode(true));
  assert.deepEqual(await lowered(col("flag").and(col("x").gt(1))), boolOp("and", flag, compare("gt", c("x"), i(1))));
  assert.deepEqual(await lowered(col("x").gt(1).or("flag")), boolOp("or", compare("gt", c("x"), i(1)), flag));
  assert.deepEqual(await lowered(col("flag").not()), unary("not", flag));
  assert.deepEqual(await lowered(col("x").isNotNull().not()), unary("not", unary("is_not_null", c("x"))));
  assert.equal(await rejected(lowered(col("x").and(true)), TypeError), "and needs a boolean expression, and this one is of type int64");
  assert.equal(await rejected(lowered(col("y").or(true)), TypeError), "or needs a boolean expression, and this one is of type float64");
  assert.equal(await rejected(lowered(col("g").not()), TypeError), "not needs a boolean expression, and this one is of type string");
});

test("isNull and isNotNull test for null; alias renames only", async () => {
  assert.deepEqual(await lowered(col("y").isNull()), unary("is_null", c("y")));
  assert.deepEqual(await lowered(col("y").isNotNull()), unary("is_not_null", c("y")));
  assert.equal(String(col("y").isNull().alias("n")), 'Expr("n")');
  assert.equal(refused(() => col("y").alias(""), RangeError), "alias: the name must not be empty");
  assert.equal(refused(() => col("y").alias(1 as never), TypeError), "alias: the name must be a string");
});

/** The aggregate and the finish of `e`, aggregated by groupBy("g"). */
async function aggOf(e: Expr): Promise<{ aggs: [string, Agg][]; item: Node | null }> {
  const p = await plan(frame().groupBy("g").agg(e));
  if (p.k === "aggregate") {
    return { aggs: p.aggs as [string, Agg][], item: null };
  }
  const inner = (p as Extract<Plan, { k: "project" }>).child as Extract<Plan, { k: "aggregate" }>;
  return { aggs: inner.aggs as [string, Agg][], item: ((p as Extract<Plan, { k: "project" }>).items[1] as [string, Node])[1] };
}

test("sum: 0 over no values, in polars' type: an Int32 widened and cast back, a boolean its trues", async () => {
  const s = c("__komira_agg_0");
  const zeroIfNull = (z: Node): Node => when([[unary("is_null", s), z]], s);
  assert.deepEqual(await aggOf(col("x").sum()), { aggs: [["__komira_agg_0", { func: "sum", args: [c("x")] }]], item: zeroIfNull(i(0)) });
  assert.deepEqual(await aggOf(col("i32").sum()), {
    aggs: [["__komira_agg_0", { func: "sum", args: [cast(c("i32"), "int64")] }]],
    item: cast(zeroIfNull(i(0)), "int32"),
  });
  assert.deepEqual(await aggOf(col("f32").sum()), {
    aggs: [["__komira_agg_0", { func: "sum", args: [cast(c("f32"), "float64")] }]],
    item: cast(zeroIfNull(f(0)), "float32"),
  });
  assert.deepEqual((await aggOf(col("i8").sum())).aggs, [["__komira_agg_0", { func: "sum", args: [c("i8")] }]]);
  assert.deepEqual((await aggOf(col("u16").sum())).aggs, [["__komira_agg_0", { func: "sum", args: [cast(c("u16"), "int64")] }]]);
  assert.deepEqual((await aggOf(col("flag").sum())).aggs, [
    ["__komira_agg_0", { func: "sum", args: [when([[compare("eq", c("flag"), litNode(true)), i(1)]], i(0))] }],
  ]);
  assert.deepEqual((await aggOf(col("x").gt(1).sum())).aggs, [
    ["__komira_agg_0", { func: "sum", args: [when([[compare("gt", c("x"), i(1)), i(1)]], i(0))] }],
  ]);
  assert.equal(await rejected(aggOf(col("g").sum().alias("total")), UnsupportedOperation), "sum of a column of type string is not supported yet");
});

test("min and max keep the type, an Int32 or Float32 compared wide; count and len count; nUnique counts a null as one value", async () => {
  assert.deepEqual(await aggOf(col("y").min()), { aggs: [["y", { func: "min", args: [c("y")] }]], item: null });
  assert.deepEqual(await aggOf(col("i32").max()), {
    aggs: [["__komira_agg_0", { func: "max", args: [cast(c("i32"), "int64")] }]],
    item: cast(c("__komira_agg_0"), "int32"),
  });
  assert.deepEqual((await aggOf(col("f32").min())).item, cast(c("__komira_agg_0"), "float32"));
  assert.deepEqual(await aggOf(col("x").count()), { aggs: [["x", { func: "count", args: [c("x")] }]], item: null });
  const n = await aggOf(col("x").nUnique());
  assert.deepEqual(n.aggs, [
    ["__komira_agg_0", { func: "count_distinct", args: [c("x")] }],
    ["__komira_agg_1", { func: "count", args: [] }],
    ["__komira_agg_2", { func: "count", args: [c("x")] }],
  ]);
  assert.deepEqual(
    n.item,
    arith("add", c("__komira_agg_0"), when([[compare("gt", c("__komira_agg_1"), c("__komira_agg_2")), i(1)]], i(0))),
  );
});

test("mean, median, std and var over the wide value; a Float32 statistic is cast back", async () => {
  const cases: [Expr, Agg["func"]][] = [
    [col("y").mean(), "mean"],
    [col("y").median(), "median"],
    [col("y").std(), "stddev_samp"],
    [col("y").var(), "var_samp"],
  ];
  for (const [e, func] of cases) {
    assert.deepEqual(await aggOf(e), { aggs: [["y", { func, args: [c("y")] }]], item: null });
  }
  assert.deepEqual((await aggOf(col("i32").mean())).aggs, [["i32", { func: "mean", args: [cast(c("i32"), "int64")] }]]);
  assert.deepEqual(await aggOf(col("f32").std()), {
    aggs: [["__komira_agg_0", { func: "stddev_samp", args: [cast(c("f32"), "float64")] }]],
    item: cast(c("__komira_agg_0"), "float32"),
  });
});

test("an expression over an aggregate is typed by the aggregate; an aggregate of an aggregate is refused at the call", async () => {
  assert.deepEqual((await aggOf(col("x").count().add(col("x").max()).alias("t"))).item, arith("add", c("__komira_agg_0"), c("__komira_agg_1")));
  for (const verb of ["sum", "min", "max", "count", "nUnique", "mean", "median", "std", "var"] as const) {
    const name = verb === "nUnique" ? "nUnique" : verb;
    assert.equal(
      refused(() => col("x").max()[verb](), UnsupportedOperation),
      `${name}: 'x' is already an aggregate; an aggregate of an aggregate is not supported`,
    );
  }
});

test("col names one column; lit holds null, a boolean, a number, a bigint or a string, and passes an Expr through", async () => {
  assert.equal(refused(() => col(1 as never), TypeError), "col takes one column name, a string; name each column with its own col()");
  assert.equal(
    refused(() => col("*"), UnsupportedOperation),
    'col("*") selects columns by pattern, which is not supported yet; name each column with its own col()',
  );
  refused(() => col("^x.*$"), UnsupportedOperation);
  const e = col("x");
  assert.equal(lit(e), e);
  assert.equal(String(lit(1)), 'Expr("literal")');
  assert.equal(refused(() => lit(undefined as never), TypeError), "a literal must be null, a boolean, a number, a bigint, a string or a Date, not undefined");
  assert.equal(refused(() => col("x").eq({}), TypeError), "a literal must be null, a boolean, a number, a bigint, a string or a Date, not object");
  assert.deepEqual(await lowered(col("x").add(lit(false).alias("q"))), arith("add", c("x"), litNode(false)));
  assert.deepEqual(await lowered(lit(2n ** 63n).add(col("x")).alias("u")), arith("add", litNode(2n ** 63n), c("x")));
});

test("each verb returns a new frame and leaves the one it was called on as it was", async () => {
  const base = frame();
  const filtered = base.filter("flag");
  assert.notEqual(filtered, base);
  assert.deepEqual(await plan(base), SCAN);
  assert.deepEqual(await plan(base.select("id")), project(SCAN, ["id", c("id")]));
});

// The verbs and expression methods by their nodejs-polars names, exactly: a
// name removed, or one added under a name nodejs-polars does not have, fails
// here. `sqrt` is polars' name, which nodejs-polars lacks.
const METHODS: readonly (readonly [string, object, readonly string[]])[] = [
  [
    "Expr",
    Expr.prototype,
    [
      "abs",
      "add",
      "alias",
      "and",
      "as",
      "backwardFill",
      "cast",
      "count",
      "cumCount",
      "cumMax",
      "cumMin",
      "cumSum",
      "diff",
      "div",
      "divideBy",
      "eq",
      "equals",
      "fillNull",
      "forwardFill",
      "greaterThan",
      "greaterThanEquals",
      "gt",
      "gtEq",
      "interpolate",
      "isIn",
      "isNotNull",
      "isNull",
      "lessThan",
      "lessThanEquals",
      "lt",
      "ltEq",
      "max",
      "mean",
      "median",
      "min",
      "minus",
      "modulo",
      "mul",
      "multiplyBy",
      "nUnique",
      "neq",
      "not",
      "notEquals",
      "or",
      "over",
      "plus",
      "pow",
      "rank",
      "rem",
      "rollingMax",
      "rollingMean",
      "rollingMin",
      "rollingSum",
      "round",
      "shift",
      "sqrt",
      "std",
      "sub",
      "sum",
      "toString",
      "var",
    ],
  ],
  ["ExprDateTimeNameSpace", Object.getPrototypeOf(col("a").dt) as object, ["day", "epoch", "month", "totalDays", "totalSeconds", "truncate", "year"]],
  [
    "ExprStringNameSpace",
    Object.getPrototypeOf(col("a").str) as object,
    [
      "contains",
      "endsWith",
      "extract",
      "lenChars",
      "replace",
      "replaceAll",
      "slice",
      "split",
      "startsWith",
      "stripChars",
      "stripCharsEnd",
      "stripCharsStart",
      "strptime",
      "toDate",
      "toDatetime",
      "toLowerCase",
      "toUpperCase",
    ],
  ],
  [
    "LazyDataFrame",
    LazyDataFrame.prototype,
    [
      "collect",
      "dropNulls",
      "filter",
      "groupBy",
      "head",
      "join",
      "limit",
      "select",
      "sinkCSV",
      "sinkNdJson",
      "sinkParquet",
      "sort",
      "unique",
      "unpivot",
      "withColumns",
    ],
  ],
  ["LazyGroupBy", LazyGroupBy.prototype, ["agg", "len"]],
];

/** Each class's getters by name: Expr's namespaces, `date` the nodejs-polars name of `dt`. */
const GETTERS: [string, object, string[]][] = [["Expr", Expr.prototype, ["date", "dt", "str"]]];

test("each frame verb, expression method and namespace function is there under its nodejs-polars name, and no other", () => {
  for (const [name, prototype, methods] of METHODS) {
    const getters = GETTERS.find(([n]) => n === name)?.[2] ?? [];
    const own = Object.getOwnPropertyNames(prototype).filter((m) => m !== "constructor" && !getters.includes(m));
    assert.deepEqual(own.sort(), [...methods].sort(), name);
    for (const m of methods) {
      assert.equal(typeof (prototype as Record<string, unknown>)[m], "function", `${name}.${m}`);
    }
  }
  for (const [name, prototype, getters] of GETTERS) {
    for (const g of getters) {
      assert.equal(typeof Object.getOwnPropertyDescriptor(prototype, g)?.get, "function", `${name}.${g}`);
    }
  }
  assert.equal(Object.getPrototypeOf(col("a").date), Object.getPrototypeOf(col("a").dt));
});

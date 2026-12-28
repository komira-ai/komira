// unique, dropNulls, unpivot and concat as plans, with no library, over a
// stand-in source: the plan each form of the arguments gives and the row
// order it keeps, and each refusal, of its class with its full message, at
// the call for an argument's shape and at collect for a column or a type.
// Their plans beside komira.pl's and their answers on the real engine are
// held by frame_goldens.test.ts and frame_reshape_run.test.ts.

import assert from "node:assert/strict";
import { test } from "node:test";

import { UnsupportedOperation } from "../src/errors.ts";
import { planBytes, planOf } from "../src/frame.ts";
import { Session, col, concat, scanParquet, type LazyDataFrame } from "../src/index.ts";
import {
  boolOp,
  cast,
  col as c,
  columnsOf,
  compare,
  field,
  litNode,
  planFields,
  unary,
  type Field,
  type Plan,
} from "../src/plan_tree.ts";
import { arrowId, decode, encode, type Message } from "../src/plan_wire.ts";
import type { SourceReader } from "../src/scan.ts";
import { refused, rejected, standInReader, windowsOf } from "./helpers.ts";

const PATH = "/stand-in/t.parquet";
const decimal = (name: string, precision: bigint): Field => ({
  ...field(name, arrowId("decimal128"), true),
  decimal_precision: precision,
  decimal_scale: 2n,
});
const FIELDS: Field[] = [
  field("id", arrowId("int64"), true),
  field("a", arrowId("float64"), true),
  field("b", arrowId("float64"), true),
  field("g", arrowId("string"), true),
  field("key", arrowId("int64"), false),
  field("name", arrowId("string"), false),
  { ...field("at", arrowId("timestamp_us"), true), tz: "UTC" },
  field("naive", arrowId("timestamp_us"), true),
  decimal("price", 10n),
  decimal("cost", 12n),
];
const READER: SourceReader = {
  ...standInReader([]),
  parquetSchema: () => Promise.resolve(encode("WireSchema", { fields: FIELDS })),
};

const frame = (...columns: string[]): LazyDataFrame => {
  const lf = scanParquet(PATH);
  return columns.length === 0 ? lf : lf.select(...columns);
};
const plan = (lf: LazyDataFrame): Promise<Plan> => planOf(lf, READER);
const notNull = (name: string) => unary("is_not_null", c(name));

// ---- dropNulls ------------------------------------------------------------------------

test("dropNulls is a filter of is not null of each named column in order, of every column when none is named, and no node for an empty array", async () => {
  const child = await plan(frame("id", "a", "g"));
  assert.deepEqual(await plan(frame("id", "a", "g").dropNulls()), {
    k: "filter",
    child,
    predicate: boolOp("and", boolOp("and", notNull("id"), notNull("a")), notNull("g")),
  });
  assert.deepEqual(await plan(frame("id", "a", "g").dropNulls(undefined)), await plan(frame("id", "a", "g").dropNulls()));
  const two: Plan = { k: "filter", child, predicate: boolOp("and", notNull("g"), notNull("a")) };
  assert.deepEqual(await plan(frame("id", "a", "g").dropNulls("g", "a")), two);
  assert.deepEqual(await plan(frame("id", "a", "g").dropNulls(["g", "a"])), two);
  assert.deepEqual(await plan(frame("id", "a", "g").dropNulls([])), child);
});

test("dropNulls of a sorted frame stays under its sort", async () => {
  const sorted = await plan(frame("id", "a").sort("a").dropNulls("a"));
  assert.equal(sorted.k, "sort");
  assert.equal((sorted as Extract<Plan, { k: "sort" }>).child.k, "filter");
});

test("dropNulls refuses an argument that is no name at the call, and a column the frame lacks at collect", async () => {
  assert.equal(refused(() => frame().dropNulls(col("a") as never), TypeError), "dropNulls takes column names, not object");
  assert.equal(refused(() => frame().dropNulls("a", undefined), TypeError), "dropNulls takes column names, not undefined");
  assert.equal(refused(() => frame().dropNulls([null] as never), TypeError), "dropNulls takes column names, not null");
  assert.equal(
    await rejected(plan(frame("id", "a").dropNulls("nosuch")), RangeError),
    "no column named 'nosuch' in this frame; the frame's columns are: id, a",
  );
});

// ---- unique ---------------------------------------------------------------------------

test("unique over every column, named or not, is a distinct of the frame below its sort, and is unordered", async () => {
  const want: Plan = { k: "distinct", child: await plan(frame("id", "g")) };
  for (const lf of [
    frame("id", "g").unique(),
    frame("id", "g").unique({}),
    frame("id", "g").unique(["g", "id"]),
    frame("id", "g").sort("id").unique(undefined, "any", false),
  ]) {
    assert.deepEqual(await plan(lf), want);
  }
  // Unordered: a filter after it does not sort again.
  assert.equal((await plan(frame("id", "g").sort("id").unique().filter(col("id").gt(1)))).k, "filter");
});

test("unique over some columns keeps the first of each value's rows by a window, and with keep none the rows a count finds once", async () => {
  const any = await plan(frame("id", "g", "a").unique(["g", col("a")]));
  assert.deepEqual(windowsOf(any), [["row_number", ["g", "a"]]]);
  const none = await plan(frame("id", "g").unique({ subset: "g", keep: "none" }));
  assert.deepEqual(windowsOf(none), [["count", ["g"]]]);
  // Every column with keep none is counted, not a distinct.
  assert.deepEqual(windowsOf(await plan(frame("id", "g").unique({ keep: "none" }))), [["count", ["id", "g"]]]);
  for (const p of [any, none]) {
    assert.equal(p.k, "project");
    const kept = (p as Extract<Plan, { k: "project" }>).child as Extract<Plan, { k: "filter" }>;
    assert.deepEqual(kept.predicate, compare("eq", (kept.predicate as Extract<typeof kept.predicate, { k: "compare" }>).left, litNode(1n)));
  }
  assert.deepEqual(columnsOf(any), ["id", "g", "a"]);
});

test("unique refuses, at the call, what reads the rows' order and an argument of the wrong shape", () => {
  const lf = frame();
  const cases: [() => unknown, new (...args: never[]) => Error, string][] = [
    [() => lf.unique("g", "first"), UnsupportedOperation, "unique: keep 'first' picks a row by row order, which a plan does not have; use keep 'any'"],
    [() => lf.unique({ keep: "last" }), UnsupportedOperation, "unique: keep 'last' picks a row by row order, which a plan does not have; use keep 'any'"],
    [
      () => lf.unique("g", "any", true),
      UnsupportedOperation,
      "unique: maintainOrder true keeps rows in input order, and a plan has no row order; sort the result instead",
    ],
    [() => lf.unique({ maintainOrder: 1 } as never), TypeError, "unique: maintainOrder must be a boolean"],
    [() => lf.unique("g", "all" as never), RangeError, "unique: keep must be 'any', 'first', 'last' or 'none', not 'all'"],
    [() => lf.unique("g", 1 as never), RangeError, "unique: keep must be 'any', 'first', 'last' or 'none', not number"],
    [() => lf.unique([]), RangeError, "unique needs at least one column"],
    [() => lf.unique(1 as never), TypeError, "unique takes column names and col(...), not number"],
    [() => lf.unique({ subset: "g" } as never, "none"), TypeError, "unique takes its options as arguments or in one object, not both"],
    [() => lf.unique({ by: "g" } as never), TypeError, 'the unique options has no option "by"; its options are keep, maintainOrder, subset'],
  ];
  for (const [f, cls, message] of cases) {
    assert.equal(refused(f, cls), message);
  }
});

test("unique refuses, at collect, a key that is no column under its own name, one named twice, and one the frame lacks", async () => {
  const key = (name: string): string =>
    `unique: the key '${name}' is not a column of the frame under its own name, which is not supported; name its columns`;
  assert.equal(await rejected(plan(frame().unique(col("a").add(1))), UnsupportedOperation), key("a"));
  assert.equal(await rejected(plan(frame().unique(col("a").sum())), UnsupportedOperation), key("a"));
  assert.equal(await rejected(plan(frame().unique(col("a").alias("z"))), UnsupportedOperation), key("z"));
  assert.equal(await rejected(plan(frame().unique(["a", "a"])), RangeError), "unique: the column 'a' is named more than once");
  assert.equal(
    await rejected(plan(frame("id").unique("a")), RangeError),
    "no column named 'a' in this frame; the frame's columns are: id",
  );
});

// ---- unpivot --------------------------------------------------------------------------

test("unpivot is a union of a projection per value column in order, and one projection for one", async () => {
  const child = await plan(frame("id", "a", "b"));
  const block = (name: string, variable = "variable", value = "value"): Plan => ({
    k: "project",
    child,
    items: [["id", c("id")], [variable, litNode(name)], [value, c(name)]],
  });
  const both: Plan = { k: "union", children: [block("b"), block("a")] };
  assert.deepEqual(await plan(frame("id", "a", "b").unpivot("id", ["b", "a"])), both);
  assert.deepEqual(await plan(frame("id", "a", "b").unpivot(["id"])), { k: "union", children: [block("a"), block("b")] });
  assert.deepEqual(await plan(frame("id", "a", "b").unpivot("id", "a", { variableName: "k", valueName: "v" })), block("a", "k", "v"));
  assert.deepEqual(await plan(frame("id", "a", "b").unpivot("id", "a", { variableName: null, valueName: null })), block("a"));
  assert.deepEqual(columnsOf(await plan(frame("a", "b").unpivot(null, null))), ["variable", "value"]);
});

test("unpivot reads a column that never holds a null through a try_cast to its own type beside one that can, so the value column allows them", async () => {
  const mixed = await plan(frame().unpivot([], ["id", "key"]));
  const [, second] = (mixed as Extract<Plan, { k: "union" }>).children as Extract<Plan, { k: "project" }>[];
  assert.deepEqual(second?.items[1], ["value", cast(c("key"), "int64", true)]);
  assert.deepEqual(planFields(mixed).map((f) => [f.name, f.nullable ?? false]), [["variable", false], ["value", true]]);
  const alone = await plan(frame().unpivot([], ["key"]));
  assert.deepEqual((alone as Extract<Plan, { k: "project" }>).items[1], ["value", c("key")]);
});

test("unpivot refuses, at the call, a name of the wrong type, a column named twice or on both sides, and an output name given twice", () => {
  const lf = frame();
  const cases: [() => unknown, new (...args: never[]) => Error, string][] = [
    [() => lf.unpivot(col("id") as never), TypeError, "unpivot takes column names, not object"],
    [() => lf.unpivot("id", [1] as never), TypeError, "unpivot takes column names, not number"],
    [() => lf.unpivot(["id", "id"]), UnsupportedOperation, "unpivot: idVars names the column 'id' twice; name each column once"],
    [() => lf.unpivot("id", ["a", "a"]), UnsupportedOperation, "unpivot: valueVars names the column 'a' twice; name each column once"],
    [
      () => lf.unpivot(["id", "a"], ["b", "a"]),
      UnsupportedOperation,
      "unpivot: the column 'a' is in both valueVars and idVars; a column is either unpivoted or kept beside the values",
    ],
    [() => lf.unpivot("id", "a", { variableName: 1 } as never), TypeError, "unpivot: variableName must be a string, not number"],
    [
      () => lf.unpivot("id", "a", { valueName: "id" }),
      RangeError,
      "unpivot: the output name 'id' is given to more than one column; pick another variableName or valueName",
    ],
    [() => lf.unpivot("id", "a", { name: "x" } as never), TypeError, 'the unpivot options has no option "name"; its options are valueName, variableName'],
  ];
  for (const [f, cls, message] of cases) {
    assert.equal(refused(f, cls), message);
  }
});

test("unpivot refuses, at collect, a column the frame lacks, no value column, columns of two types, and a type it cannot make allow nulls", async () => {
  const two = (x: string, y: string, tx: string, ty: string): string =>
    `unpivot: the value columns '${x}' and '${y}' are of two types, ${tx} and ${ty}, and the value column holds one type: cast them to one type first`;
  const none =
    "unpivot: valueVars names no column, and polars would give no rows and a value column of type Null, which a frame cannot hold; name at least one column";
  assert.equal(
    await rejected(plan(frame("id", "a").unpivot("id", "z")), RangeError),
    "no column named 'z' in this frame; the frame's columns are: id, a",
  );
  assert.equal(await rejected(plan(frame().unpivot("id", [])), UnsupportedOperation), none);
  assert.equal(await rejected(plan(frame("id").unpivot("id")), UnsupportedOperation), none);
  assert.equal(await rejected(plan(frame().unpivot("id", ["a", "b", "g"])), UnsupportedOperation), two("a", "g", "float64", "string"));
  assert.equal(
    await rejected(plan(frame().unpivot("id", ["at", "naive"])), UnsupportedOperation),
    two("at", "naive", "timestamp_us(UTC)", "timestamp_us"),
  );
  assert.equal(
    await rejected(plan(frame().unpivot("id", ["price", "cost"])), UnsupportedOperation),
    two("price", "cost", "decimal128(10, 2)", "decimal128(12, 2)"),
  );
  assert.equal(
    await rejected(plan(frame().unpivot("id", ["name", "g"])), UnsupportedOperation),
    "unpivot: the value column 'name' never holds a missing value and 'g' can, and the engine stacks only columns that allow " +
      "missing values alike, which komira cannot make string columns do yet",
  );
});

// ---- concat ---------------------------------------------------------------------------

test("concat is a union of the frames' plans, each as it is, over one read of a source they share, and is unordered; one frame is itself", async () => {
  const [x, y] = [frame("id", "g").sort("id").head(1), frame("id", "g").filter(col("id").gt(1))];
  let reads = 0;
  const reader: SourceReader = {
    ...READER,
    parquetSchema: (p) => {
      reads += 1;
      return READER.parquetSchema(p);
    },
  };
  assert.deepEqual(await planOf(concat([x, y], { how: "vertical", rechunk: true, parallel: false }), reader), {
    k: "union",
    children: [await plan(x), await plan(y)],
  });
  assert.equal(reads, 1);
  assert.equal((await plan(concat([x, y]).filter(col("id").gt(1)))).k, "filter");
  assert.equal(concat([x]), x);
  // The union's schema is its inputs', on the wire too.
  const wire = decode("WirePlanEnvelope", await planBytes(concat([x, y]), reader)).plan as Message;
  assert.equal(((wire.union_all as Message).children as Message[]).length, 2);
  assert.deepEqual(((wire.output_schema as Message).fields as Message[]).map((f) => f.name), ["id", "g"]);
});

test("concat refuses, at the call, no frame, what is no frame, another how, and a frame of another session", async () => {
  const lf = frame();
  await using s = new Session();
  const cases: [() => unknown, new (...args: never[]) => Error, string][] = [
    [() => concat([]), RangeError, "concat needs at least one frame"],
    [() => concat(lf as never), TypeError, "concat takes an array of LazyDataFrames, not object"],
    [() => concat([lf, "t"] as never), TypeError, "concat takes LazyDataFrames, not string"],
    [() => concat([undefined] as never), TypeError, "concat takes LazyDataFrames, not undefined"],
    [() => concat([lf, lf], { how: "diagonal" } as never), UnsupportedOperation, 'concat: how "diagonal" is not supported; only how "vertical" is'],
    [() => concat([lf, lf], { rechunk: 1 } as never), TypeError, "concat: rechunk must be a boolean"],
    [() => concat([lf, lf], { axis: 0 } as never), TypeError, 'the concat options has no option "axis"; its options are how, parallel, rechunk'],
    [
      () => concat([lf, lf, scanParquet(PATH, { session: s })]),
      UnsupportedOperation,
      "concat: frame 2 runs on another session than frame 0; frames of two sessions never meet",
    ],
  ];
  for (const [f, cls, message] of cases) {
    assert.equal(refused(f, cls), message);
  }
});

test("concat refuses, at collect, other columns, another order, another type or nullability, and one file read in two ways", async () => {
  const names = (i: number, theirs: string): string =>
    `concat: frame ${i} has the columns (${theirs}) and frame 0 has (id, g); how "vertical" needs the same names in the same order`;
  const base = frame("id", "g");
  assert.equal(await rejected(plan(concat([base, base, frame("id")])), UnsupportedOperation), names(2, "id"));
  assert.equal(await rejected(plan(concat([base, frame("g", "id")])), UnsupportedOperation), names(1, "g, id"));
  assert.equal(
    await rejected(plan(concat([base, frame().select("id", col("a").alias("g"))])), UnsupportedOperation),
    "concat: the column 'g' is of type float64 in frame 1 and string in frame 0; cast it to one type first",
  );
  const never = frame().select("id", col("name").alias("g"));
  const nulls = (holds: number, other: number): string =>
    `concat: the column 'g' can hold a null in frame ${holds} and never holds one in frame ${other}, and the engine's union takes columns that allow nulls alike`;
  assert.equal(await rejected(plan(concat([base, never])), UnsupportedOperation), nulls(0, 1));
  assert.equal(await rejected(plan(concat([never, base])), UnsupportedOperation), nulls(1, 0));
  assert.equal(
    await rejected(plan(concat([base, scanParquet(PATH, { hivePartitioning: true })])), UnsupportedOperation),
    `concat: the two frames read "${PATH}" in two ways (other reader options): read it once, and take both frames from that one`,
  );
});

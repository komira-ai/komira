// The lazy frame's readers of text files, its order verbs and Expr.cast as
// plans, with no library: frames are scans of stand-in sources whose schema
// or binding is written here, and each test holds the plan a frame lowers to
// (plan_tree.ts's nodes) to a hand-written tree, as python/tests/pl holds
// komira.pl's. scanCsv and scanNdjson: the binding they read and how; sort,
// head, limit and withColumns: the plan, and the row order the frame keeps
// through the verbs after them; cast: the cast each pair of types lowers to.
// Each refusal is held to its class and its full message, at the call for an
// argument's shape and at the lowering for a column or a type.

import assert from "node:assert/strict";
import path from "node:path";
import { test } from "node:test";

import { UnsupportedOperation } from "../src/errors.ts";
import { DataType, Expr, LazyDataFrame, Session, col, lit, scanCsv, scanNdjson, scanParquet } from "../src/index.ts";
import { planBytes, planOf } from "../src/frame.ts";
import {
  arith,
  cast,
  col as c,
  columnsOf,
  compare,
  exprField,
  field,
  litNode,
  unary,
  type Agg,
  type Field,
  type Node,
  type Plan,
  type SortKey,
} from "../src/plan_tree.ts";
import { arrowId, decode, encode, type ArrowName, type Message } from "../src/plan_wire.ts";
import type { SourceReader } from "../src/scan.ts";
import { refused, rejected, windowsOf } from "./helpers.ts";

/** The stand-in files; never opened. */
const PARQUET = "/stand-in/t.parquet";
const CSV = "/stand-in/t.csv";
const NDJSON = "/stand-in/t.ndjson";

const TYPES: [string, ArrowName][] = [
  ["id", "int64"],
  ["y", "float64"],
  ["g", "string"],
  ["flag", "bool"],
  ["i32", "int32"],
  ["f32", "float32"],
  ["i8", "int8"],
  ["u32", "uint32"],
  ["u16", "uint16"],
];

const FIELDS: Field[] = TYPES.map(([n, t]) => field(n, arrowId(t), true));

/** `SourceVariantTag` and `SourceOrientation` (plan_vocabulary.proto). */
const CSV_VARIANT = 4;
const JSON_VARIANT = 3;
const ROW = 2;
const COLUMNAR = 1;

/** A binding of the stand-in file `path` holding `extra`. */
const bindingOf = (path: string, extra: Message): Message => ({ kind_name: "stand-in", name: path, ...extra });

/** A reader of the stand-in files, recording each call: PARQUET of FIELDS, CSV and NDJSON of the bindings given. */
function readerOf(csv: Message, ndjson: Message = {}): SourceReader & { calls: string[] } {
  const calls: string[] = [];
  return {
    calls,
    parquetSchema: (p) => {
      calls.push(`schema ${p}`);
      return Promise.resolve(encode("WireSchema", { fields: FIELDS }));
    },
    parquetSource: () => assert.fail("no frame here reads many Parquet files"),
    boundSource: () => assert.fail("no frame here binds a source"),
    csvBinding: (p, delimiter, hasHeader) => {
      calls.push(`csv ${p} ${delimiter} ${hasHeader}`);
      return Promise.resolve(encode("WireScanBinding", csv));
    },
    jsonBinding: (p) => {
      calls.push(`json ${p}`);
      return Promise.resolve(encode("WireScanBinding", ndjson));
    },
  };
}

const CSV_BINDING = bindingOf(CSV, { schema: { fields: FIELDS }, variant_tag: CSV_VARIANT, orientation: ROW });
const NDJSON_BINDING = bindingOf(NDJSON, { schema: { fields: FIELDS }, variant_tag: JSON_VARIANT, orientation: COLUMNAR });
const READER = readerOf(CSV_BINDING, NDJSON_BINDING);

/** A binding as the codec reads it back. */
const decoded = (binding: Message): Message => decode("WireScanBinding", encode("WireScanBinding", binding));
const SCHEMA = decode("WireSchema", encode("WireSchema", { fields: FIELDS }));
const SCAN: Plan = { k: "scan", path: PARQUET, source: { parquet: { paths: [PARQUET], schema: SCHEMA, fs_is_local: true } } };

const plan = (frame: LazyDataFrame, reader: SourceReader = READER): Promise<Plan> => planOf(frame, reader);
const frame = (): LazyDataFrame => scanParquet(PARQUET);

const project = (child: Plan, ...items: [string, Node][]): Plan => ({ k: "project", child, items });
const filter = (child: Plan, predicate: Node): Plan => ({ k: "filter", child, predicate });
const sort = (child: Plan, ...keys: SortKey[]): Plan => ({ k: "sort", child, keys });
const limit = (child: Plan, n: number): Plan => ({ k: "limit", child, n, offset: 0 });
const key = (column: string, descending = false, nullsFirst = true): SortKey => ({ column, descending, nullsFirst });
const isTrue = (name: string): Node => compare("eq", c(name), litNode(true));
/** Every column of FIELDS kept, by name. */
const kept = (): [string, Node][] => TYPES.map(([n]) => [n, c(n)]);

// ---- scanCsv and scanNdjson ----------------------------------------------------------------

test("scanCsv is a scan of the file's binding, read at collect with its separator and header, laid out by row", async () => {
  const reader = readerOf(CSV_BINDING);
  const lf = scanCsv(CSV, { sep: ";", hasHeader: false });
  assert.ok(lf instanceof LazyDataFrame);
  assert.deepEqual(reader.calls, []);
  assert.deepEqual(await plan(lf, reader), { k: "scan", path: CSV, source: { binding: decoded(CSV_BINDING) } });
  assert.deepEqual(reader.calls, [`csv ${CSV} 59 false`]);
  const wire = decode("WirePlanEnvelope", await planBytes(lf, reader)).plan as Message;
  assert.deepEqual(wire, {
    output_schema: { fields: SCHEMA.fields },
    scan: { source: { binding: decoded(CSV_BINDING) }, has_schema: true, schema: SCHEMA, source_kind: ROW },
  });
});

test("scanCsv separates fields by a comma and reads a header unless told otherwise", async () => {
  const reader = readerOf(CSV_BINDING);
  await plan(scanCsv(CSV), reader);
  await plan(scanCsv(CSV, {}), reader);
  assert.deepEqual(reader.calls, [`csv ${CSV} 44 true`, `csv ${CSV} 44 true`]);
});

test("scanNdjson is a scan of the file's binding, laid out as the binding declares", async () => {
  const reader = readerOf(CSV_BINDING, NDJSON_BINDING);
  const lf = scanNdjson(NDJSON);
  assert.deepEqual(await plan(lf, reader), { k: "scan", path: NDJSON, source: { binding: decoded(NDJSON_BINDING) } });
  assert.deepEqual(reader.calls, [`json ${NDJSON}`]);
  const wire = decode("WirePlanEnvelope", await planBytes(lf, reader)).plan as Message;
  assert.equal((wire.scan as Message).source_kind, COLUMNAR);
});

test("a reader of text resolves a relative path and a file: URL now", async () => {
  const reader = readerOf(CSV_BINDING, NDJSON_BINDING);
  await plan(scanCsv("t.csv"), reader);
  await plan(scanNdjson(new URL("file:///stand-in/t.ndjson")), reader);
  assert.deepEqual(reader.calls, [`csv ${path.resolve("t.csv")} 44 true`, `json ${NDJSON}`]);
});

test("the verbs of a CSV frame lower over the binding's columns", async () => {
  const lf = scanCsv(CSV).filter(col("y").gt(1)).select("id");
  const scan: Plan = { k: "scan", path: CSV, source: { binding: decoded(CSV_BINDING) } };
  assert.deepEqual(await plan(lf), project(filter(scan, compare("gt", c("y"), litNode(1n))), ["id", c("id")]));
});

test("a binding of no schema is a scan of no columns; one of no columnar or row layout cannot be encoded", async () => {
  const bare = bindingOf(CSV, { orientation: ROW });
  const wire = decode("WirePlanEnvelope", await planBytes(scanCsv(CSV), readerOf(bare))).plan as Message;
  assert.deepEqual(wire.output_schema, {});
  assert.deepEqual((wire.scan as Message).schema, {});
  const noFields = bindingOf(CSV, { schema: { metadata_keys: ["k"], metadata_values: ["v"] }, orientation: ROW });
  const metadata = decode("WirePlanEnvelope", await planBytes(scanCsv(CSV), readerOf(noFields))).plan as Message;
  assert.deepEqual(metadata.output_schema, {});
  assert.deepEqual((metadata.scan as Message).schema, { metadata_keys: ["k"], metadata_values: ["v"] });
  for (const [binding, orientation] of [
    [bindingOf(CSV, { schema: { fields: FIELDS } }), 0],
    [bindingOf(CSV, { schema: { fields: FIELDS }, orientation: 7 }), 7],
  ] as const) {
    assert.equal(
      await rejected(planBytes(scanCsv(CSV), readerOf(binding)), UnsupportedOperation),
      `the binding of '${CSV}' declares no columnar or row layout (orientation ${orientation}), so its scan cannot be encoded`,
    );
  }
});

test("scanCsv and scanNdjson refuse options of the wrong shape at the call", () => {
  assert.equal(refused(() => scanCsv(CSV, { hasHeader: "yes" } as never), TypeError), "hasHeader must be a boolean");
  assert.equal(refused(() => scanCsv(CSV, { sep: 9 } as never), TypeError), "sep must be a string");
  for (const sep of ["", ";;", "\0", "é"]) {
    assert.equal(
      refused(() => scanCsv(CSV, { sep }), RangeError),
      `sep must be one ASCII character other than NUL, not ${JSON.stringify(sep)}`,
    );
  }
  assert.equal(
    refused(() => scanCsv(CSV, { separator: ";" } as never), TypeError),
    'the scanCsv options has no option "separator"; its options are cloudOptions, hasHeader, sep, session',
  );
  assert.equal(refused(() => scanCsv(CSV, { session: {} as Session }), TypeError), "session must be a Session");
  assert.equal(refused(() => scanCsv(1 as never), TypeError), "the path must be a string or a file: URL");
  assert.equal(
    refused(() => scanNdjson(NDJSON, { hasHeader: true } as never), TypeError),
    'the scanNdjson options has no option "hasHeader"; its options are cloudOptions, session',
  );
  assert.equal(refused(() => scanNdjson(NDJSON, { session: 1 } as never), TypeError), "session must be a Session");
  assert.equal(refused(() => scanNdjson("" as never), RangeError), "the path is empty");
});

// ---- sort ------------------------------------------------------------------------------

test("sort is a sort of the keys in order, each ascending with its nulls first unless told otherwise", async () => {
  assert.deepEqual(await plan(frame().sort("y")), sort(SCAN, key("y")));
  assert.deepEqual(await plan(frame().sort(["g", col("y")])), sort(SCAN, key("g"), key("y")));
  assert.deepEqual(await plan(frame().sort(col("id"))), sort(SCAN, key("id")));
});

test("sort takes descending and nullsLast as arguments, in an options object after by, or with by in one object", async () => {
  const want = sort(SCAN, key("g", true, false), key("y", true, false));
  assert.deepEqual(await plan(frame().sort(["g", "y"], true, true)), want);
  assert.deepEqual(await plan(frame().sort(["g", "y"], { descending: true, nullsLast: true })), want);
  assert.deepEqual(await plan(frame().sort({ by: ["g", "y"], descending: true, nullsLast: true })), want);
  assert.deepEqual(await plan(frame().sort("y", false, false, false)), sort(SCAN, key("y")));
  assert.deepEqual(await plan(frame().sort("y", { maintainOrder: false })), sort(SCAN, key("y")));
});

test("sort takes one value of each option per key", async () => {
  assert.deepEqual(
    await plan(frame().sort(["g", "y", "id"], [true, false, true], [false, true, true])),
    sort(SCAN, key("g", true, true), key("y", false, false), key("id", true, false)),
  );
});

test("descending and nullsLast each change the sort the plan's bytes carry", async () => {
  const sortOf = async (lf: LazyDataFrame): Promise<Message> =>
    (decode("WirePlanEnvelope", await planBytes(lf, READER)).plan as Message).sort as Message;
  const plain = await sortOf(frame().sort(["g", "y"]));
  assert.deepEqual([plain.keys, plain.descending, plain.nulls_first], [["g", "y"], [false, false], [true, true]]);
  const down = await sortOf(frame().sort(["g", "y"], { descending: [true, false] }));
  assert.deepEqual([down.descending, down.nulls_first], [[true, false], [true, true]]);
  const last = await sortOf(frame().sort(["g", "y"], { nullsLast: [false, true] }));
  assert.deepEqual([last.descending, last.nulls_first], [[false, false], [true, false]]);
  const wire = decode("WirePlanEnvelope", await planBytes(frame().sort("y"), READER)).plan as Message;
  assert.deepEqual(wire.output_schema, { fields: SCHEMA.fields });
});

test("sorting a sorted frame replaces its order; an alias of a column sorts by the column", async () => {
  assert.deepEqual(await plan(frame().sort("y").sort("g", true)), sort(SCAN, key("g", true)));
  assert.deepEqual(await plan(frame().sort(col("y").alias("z"))), sort(SCAN, key("y")));
});

test("sort refuses arguments of the wrong shape at the call", () => {
  assert.equal(refused(() => frame().sort([]), RangeError), "sort needs at least one column");
  assert.equal(refused(() => frame().sort(1 as never), TypeError), "sort takes column names and col(...), not number");
  assert.equal(refused(() => frame().sort([["y"]] as never), TypeError), "sort takes column names and col(...), not a nested array");
  assert.equal(refused(() => frame().sort({} as never), TypeError), "sort takes column names and col(...), not undefined");
  assert.equal(refused(() => frame().sort("y", "yes" as never), TypeError), "sort: descending must be a boolean or an array of booleans");
  assert.equal(refused(() => frame().sort("y", false, [1] as never), TypeError), "sort: nullsLast must be a boolean or an array of booleans");
  assert.equal(refused(() => frame().sort(["g", "y"], [true]), RangeError), "sort: descending has 1 values for 2 sort columns");
  assert.equal(refused(() => frame().sort("y", false, false, 1 as never), TypeError), "sort: maintainOrder must be a boolean");
  assert.equal(
    refused(() => frame().sort("y", { maintainOrder: true }), UnsupportedOperation),
    "sort: maintainOrder true keeps tied rows in input order, and no sort of a plan is stable; sort by more columns to break the ties",
  );
  const both = "sort takes its options as arguments or in one object, not both";
  assert.equal(refused(() => (frame().sort as (...a: unknown[]) => unknown)({ by: "y" }, true), TypeError), both);
  assert.equal(refused(() => frame().sort("y", { descending: true }, true), TypeError), both);
  assert.equal(
    refused(() => frame().sort("y", { reverse: true } as never), TypeError),
    'the sort options has no option "reverse"; its options are descending, nullsLast, maintainOrder',
  );
  assert.equal(
    refused(() => frame().sort({ by: "y", reverse: true } as never), TypeError),
    'the sort options has no option "reverse"; its options are by, descending, nullsLast, maintainOrder',
  );
});

test("sort refuses at collect an expression that is no column, an aggregate, and a column the frame lacks", async () => {
  assert.equal(
    await rejected(plan(frame().sort(col("y").add(1))), UnsupportedOperation),
    "sort: sorting by the expression 'y' is not supported; add it with withColumns(...) and sort by its name",
  );
  assert.equal(
    await rejected(plan(frame().sort(col("y").sum().alias("total"))), UnsupportedOperation),
    "sort: sorting by the expression 'total' is not supported; add it with withColumns(...) and sort by its name",
  );
  assert.match(await rejected(plan(frame().sort("nope")), RangeError), /^no column named 'nope' in this frame/);
});

// ---- head and limit ----------------------------------------------------------------------

test("head and limit are a limit of n rows, 5 when not given; head(0) is a limit of none", async () => {
  assert.deepEqual(await plan(frame().head(3)), limit(SCAN, 3));
  assert.deepEqual(await plan(frame().head()), limit(SCAN, 5));
  assert.deepEqual(await plan(frame().limit(7)), limit(SCAN, 7));
  assert.deepEqual(await plan(frame().limit()), limit(SCAN, 5));
  assert.deepEqual(await plan(frame().head(0)), limit(SCAN, 0));
  const wire = decode("WirePlanEnvelope", await planBytes(frame().sort("y").head(2), READER)).plan as Message;
  assert.deepEqual(wire.output_schema, { fields: SCHEMA.fields });
  assert.deepEqual(Object.keys(wire.limit as Message), ["n", "child"]);
  assert.equal((wire.limit as Message).n, 2n);
  const none = decode("WirePlanEnvelope", await planBytes(frame().head(0), READER)).plan as Message;
  assert.deepEqual(Object.keys(none.limit as Message), ["child"]);
});

test("head and limit refuse a count that is no whole number, and a negative one", () => {
  for (const verb of ["head", "limit"] as const) {
    assert.equal(refused(() => frame()[verb](2.5), TypeError), `${verb}: n must be a whole number, not 2.5`);
    assert.equal(refused(() => frame()[verb](Number.NaN), TypeError), `${verb}: n must be a whole number, not NaN`);
    assert.equal(refused(() => frame()[verb]("3" as never), TypeError), `${verb}: n must be a whole number, not string`);
    assert.equal(refused(() => frame()[verb](null as never), TypeError), `${verb}: n must be a whole number, not null`);
    assert.equal(
      refused(() => frame()[verb](-1), UnsupportedOperation),
      `${verb}: a negative n counts from the end of the frame, which is not supported`,
    );
  }
});

// ---- withColumns ---------------------------------------------------------------------------

test("withColumns replaces the column of an expression's name in place and adds the others after the frame's", async () => {
  const lf = frame().withColumns(col("y").mul(2).alias("double"), col("id").add(1).alias("id"), lit(1).alias("one"));
  const items = kept().map(([n, node]): [string, Node] => [n, n === "id" ? arith("add", c("id"), litNode(1n)) : node]);
  assert.deepEqual(
    await plan(lf),
    project(SCAN, ...items, ["double", arith("mul", c("y"), litNode(2n))], ["one", cast(litNode(1n), "int32")]),
  );
});

test("withColumns takes names and arrays; given nothing it is the frame itself, and a column as it is is still a projection", async () => {
  const base = frame();
  assert.equal(base.withColumns(), base);
  assert.equal(base.withColumns([]), base);
  assert.deepEqual(await plan(base.withColumns(["id"], col("g").alias("h"))), project(SCAN, ...kept(), ["h", c("g")]));
});

test("withColumns refuses an output name twice and an argument that is no expression at the call; an aggregate is a window of the whole frame beside each row", async () => {
  assert.equal(
    refused(() => frame().withColumns(col("y"), col("id").alias("y")), RangeError),
    "withColumns: the output name 'y' is produced more than once; give each expression a name of its own with .alias(...)",
  );
  assert.equal(refused(() => frame().withColumns(1 as never), TypeError), "withColumns takes column names and expressions, not number");
  const total = await plan(frame().withColumns(col("y").sum().alias("total")));
  assert.deepEqual(windowsOf(total), [["sum", []]]);
  assert.deepEqual(columnsOf(total), [...TYPES.map(([n]) => n), "total"]);
  assert.match(await rejected(plan(frame().withColumns(col("nope"))), RangeError), /^no column named 'nope' in this frame/);
});

// ---- row order ---------------------------------------------------------------------------------

test("a filter of a sorted frame goes below its sort", async () => {
  assert.deepEqual(await plan(frame().sort("y").filter("flag")), sort(filter(SCAN, isTrue("flag")), key("y")));
});

test("a select of a sorted frame goes below its sort when it keeps every key by name; else the order is lost", async () => {
  assert.deepEqual(await plan(frame().sort("y").select("g", "y")), sort(project(SCAN, ["g", c("g")], ["y", c("y")]), key("y")));
  assert.deepEqual(await plan(frame().sort("y").select("g")), project(sort(SCAN, key("y")), ["g", c("g")]));
  assert.deepEqual(await plan(frame().sort("y").select(TYPES.map(([n]) => n))), sort(SCAN, key("y")));
});

test("a select that renames a key of a sorted frame is sorted again by the key's new name", async () => {
  const p = project(sort(SCAN, key("y", true)), ["z", c("y")], ["g", c("g")]);
  assert.deepEqual(await plan(frame().sort("y", true).select(col("y").alias("z"), "g")), sort(p, key("z", true)));
});

test("withColumns of a sorted frame goes below its sort unless it replaces a key, which loses the order", async () => {
  assert.deepEqual(
    await plan(frame().sort("y").withColumns(col("g").alias("h"))),
    sort(project(SCAN, ...kept(), ["h", c("g")]), key("y")),
  );
  assert.deepEqual(await plan(frame().sort("y").withColumns("y")), sort(project(SCAN, ...kept()), key("y")));
  const replaced = kept().map(([n, node]): [string, Node] => [n, n === "y" ? c("id") : node]);
  assert.deepEqual(await plan(frame().sort("y").withColumns(col("id").alias("y"))), project(sort(SCAN, key("y")), ...replaced));
});

test("head and limit keep a sorted frame's order: a filter or select after them sorts the limited rows again", async () => {
  const top = limit(sort(SCAN, key("y")), 4);
  assert.deepEqual(await plan(frame().sort("y").head(4)), top);
  assert.deepEqual(await plan(frame().sort("y").head(4).filter("flag")), sort(filter(top, isTrue("flag")), key("y")));
  assert.deepEqual(await plan(frame().sort("y").limit(4).select("y")), sort(project(top, ["y", c("y")]), key("y")));
  assert.deepEqual(await plan(frame().sort("y").limit(4).select("g")), project(top, ["g", c("g")]));
  assert.deepEqual(await plan(frame().head(4).filter("flag")), filter(limit(SCAN, 4), isTrue("flag")));
});

test("an aggregate reads the rows below a sort, and its frame is not sorted", async () => {
  const count: Agg = { func: "count", args: [] };
  assert.deepEqual(await plan(frame().sort("y").groupBy("g").len()), { k: "aggregate", child: SCAN, keys: ["g"], aggs: [["len", count]] });
  assert.deepEqual(await plan(frame().sort("y").select(col("id").count())), {
    k: "aggregate",
    child: SCAN,
    keys: [],
    aggs: [["id", { func: "count", args: [c("id")] }]],
  });
  assert.deepEqual(
    await plan(frame().sort("y").groupBy("g").len().filter(col("len").gt(1))),
    filter({ k: "aggregate", child: SCAN, keys: ["g"], aggs: [["len", count]] }, compare("gt", c("len"), litNode(1n))),
  );
});

// ---- cast ------------------------------------------------------------------------------

/** The node `select(id, e)` lowers `e` to, `e` named `out`. */
async function lowered(e: Expr): Promise<Node> {
  const p = await plan(frame().select("id", e.alias("out")));
  return ((p as Extract<Plan, { k: "project" }>).items[1] as [string, Node])[1];
}

test("cast between Int32, Int64, Float32 and Float64; a float to an integer truncated first", async () => {
  assert.deepEqual(await lowered(col("i32").cast(DataType.Int64)), cast(c("i32"), "int64", true));
  assert.deepEqual(await lowered(col("id").cast(DataType.Float32)), cast(c("id"), "float32", true));
  assert.deepEqual(await lowered(col("y").cast(DataType.Int32)), cast(unary("trunc", c("y")), "int32", true));
  assert.deepEqual(await lowered(col("f32").cast(DataType.Int64)), cast(unary("trunc", c("f32")), "int64", true));
  assert.deepEqual(await lowered(col("f32").cast(DataType.Float64)), cast(c("f32"), "float64", true));
});

test("cast is strict only when told: strict true fails the query where a value does not convert", async () => {
  assert.deepEqual(await lowered(col("id").cast(DataType.Int32, true)), cast(c("id"), "int32"));
  assert.deepEqual(await lowered(col("id").cast(DataType.Int32, false)), cast(c("id"), "int32", true));
});

test("cast of a narrower integer to a number, and of a number to Utf8", async () => {
  assert.deepEqual(await lowered(col("i8").cast(DataType.Int32)), cast(c("i8"), "int32", true));
  assert.deepEqual(await lowered(col("u16").cast(DataType.Float64)), cast(c("u16"), "float64", true));
  assert.deepEqual(await lowered(col("u32").cast(DataType.Int64)), cast(c("u32"), "int64", true));
  assert.deepEqual(await lowered(col("y").cast(DataType.Utf8)), cast(c("y"), "string", true));
  assert.deepEqual(await lowered(col("id").cast(DataType.String, true)), cast(c("id"), "string"));
});

test("cast to the value's own type is the value itself; a string to Utf8 too", async () => {
  assert.deepEqual(await lowered(col("y").cast(DataType.Float64)), c("y"));
  assert.deepEqual(await lowered(col("flag").cast(DataType.Bool)), c("flag"));
  assert.deepEqual(await lowered(col("g").cast(DataType.Utf8)), c("g"));
});

test("cast refuses at collect a cast the engine does not run, reading a number from text among them", async () => {
  for (const [e, from, to] of [
    [col("g").cast(DataType.Int64), "string", "int64"],
    [col("flag").cast(DataType.Int32), "bool", "int32"],
    [col("u32").cast(DataType.Int32), "uint32", "int32"],
    [col("id").cast(DataType.UInt8), "int64", "uint8"],
    [col("i8").cast(DataType.Utf8), "int8", "string"],
    [col("id").cast(DataType.Bool), "int64", "bool"],
  ] as const) {
    assert.equal(await rejected(lowered(e), UnsupportedOperation), `cast: a cast from ${from} to ${to} is not supported yet`);
  }
});

test("cast refuses at the call a dtype that is no DataType and a strict that is no boolean", () => {
  assert.equal(refused(() => col("y").cast("int64" as never), TypeError), "cast takes a DataType, DataType.Int64 say, not string");
  assert.equal(refused(() => col("y").cast(null as never), TypeError), "cast takes a DataType, DataType.Int64 say, not null");
  assert.equal(refused(() => col("y").cast(DataType.Int64, 1 as never), TypeError), "cast: strict must be a boolean");
});

test("a cast keeps the expression's name and types its value: nullable where it may fail, a string with no DType", async () => {
  const lf = frame().select(
    col("y").cast(DataType.Int32),
    lit(1).cast(DataType.Float64, true).alias("strict"),
    lit(1).cast(DataType.Float64).alias("loose"),
    col("id").cast(DataType.Utf8).alias("text"),
  );
  const wire = decode("WirePlanEnvelope", await planBytes(lf, READER)).plan as Message;
  const fields = (wire.output_schema as Message).fields as Message[];
  assert.deepEqual(
    fields.map((f) => [f.name, f.arrow_type_id, f.nullable ?? false]),
    [
      ["y", arrowId("int32"), true],
      ["strict", arrowId("float64"), false],
      ["loose", arrowId("float64"), true],
      ["text", arrowId("string"), true],
    ],
  );
  const exprs = (wire.project as Message).exprs as Message[];
  const castOf = (e: Message): Message => ((e.alias as Message | undefined)?.child as Message | undefined)?.cast as Message;
  const first = castOf(exprs[0] as Message);
  assert.deepEqual(Object.keys(first), ["child", "target_dtype_code", "target_arrow_type_id", "try_cast"]);
  assert.equal(((first.child as Message).unary_op as Message).op, 7);
  assert.equal(castOf(exprs[1] as Message).try_cast, undefined);
  assert.deepEqual(Object.keys(castOf(exprs[3] as Message)), ["child", "target_arrow_type_id", "try_cast"]);
});

test("trunc keeps its operand's type and nullability, named trunc", () => {
  assert.deepEqual(exprField(unary("trunc", c("f32")), FIELDS), field("trunc", arrowId("float32"), true));
  assert.deepEqual(exprField(unary("trunc", litNode({ float: 2.5 })), FIELDS), field("trunc", arrowId("float64"), false));
});

// ---- DataType ------------------------------------------------------------------------------

test("DataType holds each type cast takes under its nodejs-polars name, and nothing else; none is made by a user", () => {
  const names = ["Bool", "Date", "Float32", "Float64", "Int16", "Int32", "Int64", "Int8", "String", "UInt16", "UInt32", "UInt64", "UInt8", "Utf8"];
  const own = Object.getOwnPropertyNames(DataType).filter((n) => !["length", "name", "prototype"].includes(n));
  assert.deepEqual(own.sort(), [...names, "Datetime"].sort());
  for (const n of names) {
    const t = (DataType as unknown as Record<string, DataType>)[n] as DataType;
    assert.ok(t instanceof DataType, n);
    assert.equal(String(t), n);
  }
  assert.deepEqual(Object.getOwnPropertyNames(DataType.prototype).sort(), ["constructor", "toString"]);
});

test("DataType.Datetime is a Datetime of its time unit, microseconds by default, and refuses another unit and a time zone", () => {
  assert.deepEqual([DataType.Datetime(), DataType.Datetime("ms"), DataType.Datetime("ns", null)].map(String), ["Datetime('us')", "Datetime('ms')", "Datetime('ns')"]);
  assert.equal(refused(() => DataType.Datetime("s" as never), RangeError), `Datetime: the time unit must be 'ms', 'us' or 'ns', not "s"`);
  assert.equal(
    refused(() => DataType.Datetime("us", "UTC"), UnsupportedOperation),
    `Datetime: the time zone "UTC" is not supported: a komira Datetime has no time zone`,
  );
});

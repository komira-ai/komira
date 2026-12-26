// The plan tree's fields and wire messages (src/plan_tree.ts) where no frame
// of the trips table reaches them: the field the engine derives for each
// arithmetic over decimals, intervals and an int literal past int32; the
// fields a column reference carries; each literal's scalar and its
// refusal; each aggregate's field over a decimal, a timestamp and a string;
// and each plan node's output schema and message.

import assert from "node:assert/strict";
import { test } from "node:test";

import { UnsupportedOperation } from "../src/errors.ts";
import {
  aggField,
  alias,
  arith,
  boolOp,
  cast,
  col,
  columnRefs,
  columnsOf,
  compare,
  encodeExpr,
  encodePlan,
  envelope,
  exprField,
  extract,
  field,
  isPredicate,
  litNode,
  planFields,
  same,
  pow,
  regexp,
  roundDigits,
  scalar,
  sqrt,
  stringFnN,
  substring,
  unary,
  when,
  type Field,
  type Node,
  type Plan,
} from "../src/plan_tree.ts";
import { arrowId, type ArrowName, type Message } from "../src/plan_wire.ts";
import { refused } from "./helpers.ts";

const id = (t: ArrowName): number => arrowId(t);

function dec(name: string, precision: number, scale: number, type: ArrowName = "decimal128"): Field {
  return { ...field(name, id(type), true), decimal_precision: BigInt(precision), decimal_scale: BigInt(scale) };
}

const FIELDS: Field[] = [
  dec("d", 10, 2),
  dec("e", 5, 4),
  dec("w", 40, 3, "decimal256"),
  dec("bad", 0, 0),
  field("i", id("int64"), true),
  field("i32", id("int32"), true),
  field("y", id("float64"), true),
  field("iv", id("interval_month_day_nano"), true),
  { ...field("ts", id("timestamp_us"), true), tz: "UTC" },
  field("s", id("string"), true),
  // As a decoded schema holds them: a null-typed column and a column not nullable, each without its default.
  { name: "nothing" },
  { name: "z", arrow_type_id: id("int64") },
  { ...field("st", id("struct"), true), child_names: ["a"], child_type_ids: [id("int64")], child_nullables: [true] },
];

/** The type name, precision and scale of `node`'s field. */
function typed(node: Node): [number, unknown, unknown] {
  const f = exprField(node, FIELDS);
  return [f.arrow_type_id as number, f.decimal_precision, f.decimal_scale];
}

test("a field's DType is its numeric type's own, int64 for a timestamp, none for any other type; its dictionary index INT32", () => {
  assert.deepEqual(field("a", id("int32"), false), { name: "a", arrow_type_id: id("int32"), dtype_code: 4, nullable: false, dict_index_type_id: 4 });
  assert.equal(field("t", id("timestamp_ns"), true).dtype_code, 5);
  assert.equal(field("s", id("string"), true).dtype_code, 0);
  assert.equal(field("b", id("bool"), true).dtype_code, 1);
});

test("a column reference carries the column's type, nullability, precision, scale, zone and children, and nothing else", () => {
  assert.deepEqual(exprField(col("ts"), FIELDS), { ...field("ts", id("timestamp_us"), true), decimal_precision: undefined, decimal_scale: undefined, tz: "UTC", child_names: undefined, child_type_ids: undefined, child_nullables: undefined });
  const st = exprField(col("st"), FIELDS);
  assert.deepEqual([st.child_names, st.child_type_ids, st.child_nullables], [["a"], [id("int64")], [true]]);
  assert.deepEqual([exprField(col("z"), FIELDS).nullable, exprField(col("nothing"), FIELDS).arrow_type_id], [false, 0]);
  assert.equal(exprField(alias(col("d"), "dd"), FIELDS).name, "dd");
  assert.equal(
    refused(() => exprField(col("nope"), FIELDS), RangeError),
    "no column named 'nope' in this frame; the frame's columns are: d, e, w, bad, i, i32, y, iv, ts, s, nothing, z, st",
  );
  // A name twice: the first column of the name.
  assert.equal(exprField(col("a"), [field("a", id("int8"), true), field("a", id("string"), true)]).arrow_type_id, id("int8"));
});

test("arithmetic over decimals: the engine's precision and scale for add, sub and mul, float64 for div, the left's for mod", () => {
  assert.deepEqual(typed(arith("add", col("d"), col("e"))), [id("decimal128"), 13n, 4n]);
  assert.deepEqual(typed(arith("sub", col("d"), col("e"))), [id("decimal128"), 13n, 4n]);
  assert.deepEqual(typed(arith("mul", col("d"), col("e"))), [id("decimal128"), 16n, 6n]);
  assert.deepEqual(typed(arith("div", col("d"), col("e"))), [id("float64"), undefined, undefined]);
  assert.deepEqual(typed(arith("mod", col("d"), col("e"))), [id("decimal128"), 10n, 2n]);
  // A sum of 38 digits stays at 38.
  const wide = [dec("p", 38, 0), dec("q", 38, 0)];
  assert.equal(exprField(arith("add", col("p"), col("q")), wide).decimal_precision, 38n);
});

test("arithmetic of a decimal with an int64, a float64 and another type", () => {
  assert.deepEqual(typed(arith("add", col("d"), col("i"))), [id("decimal128"), 22n, 2n]);
  assert.deepEqual(typed(arith("sub", col("i"), col("d"))), [id("decimal128"), 22n, 2n]);
  assert.deepEqual(typed(arith("mul", col("d"), col("i"))), [id("decimal128"), 30n, 2n]);
  assert.deepEqual(typed(arith("div", col("d"), col("i"))), [id("float64"), undefined, undefined]);
  assert.deepEqual(typed(arith("mod", col("d"), col("i"))), [id("decimal128"), 10n, 2n]);
  assert.deepEqual(typed(arith("add", col("y"), col("d"))), [id("float64"), undefined, undefined]);
  assert.deepEqual(typed(arith("add", col("d"), col("y"))), [id("float64"), undefined, undefined]);
  assert.deepEqual(typed(arith("add", col("i32"), col("d"))), [id("decimal128"), 10n, 2n]);
});

test("arithmetic of intervals, of numbers, and of an int32 with an int literal past int32", () => {
  assert.equal(typed(arith("add", col("iv"), col("iv")))[0], id("interval_month_day_nano"));
  assert.equal(typed(arith("sub", col("iv"), col("iv")))[0], id("interval_month_day_nano"));
  assert.equal(typed(arith("mul", col("iv"), col("iv")))[0], id("interval_month_day_nano"));
  assert.equal(typed(arith("add", col("i"), col("y")))[0], id("float64"));
  assert.equal(typed(arith("add", col("y"), col("i")))[0], id("float64"));
  assert.equal(typed(arith("add", col("i32"), litNode(5n)))[0], id("int32"));
  assert.equal(typed(arith("add", col("i32"), litNode(2n ** 40n)))[0], id("int64"));
  assert.equal(typed(arith("mod", col("i32"), litNode(2n ** 40n)))[0], id("int32"));
  assert.equal(typed(arith("add", col("i32"), litNode(2n ** 63n)))[0], id("int32"));
  assert.equal(typed(arith("add", col("i32"), litNode(-(2n ** 31n))))[0], id("int32"));
  assert.equal(typed(arith("add", col("i32"), litNode({ float: 1 })))[0], id("float64"));
  assert.equal(typed(arith("add", col("i32"), col("i")))[0], id("int32"));
});

test("the fields of comparisons, booleans, null checks, casts and CASEs", () => {
  const f = (n: Node): [unknown, unknown, unknown] => {
    const x = exprField(n, FIELDS);
    return [x.name, x.arrow_type_id, x.nullable];
  };
  assert.deepEqual(f(compare("eq", col("i"), litNode(1n))), ["expr", id("bool"), true]);
  assert.deepEqual(f(boolOp("and", litNode(true), litNode(false))), ["expr", id("bool"), true]);
  assert.deepEqual(f(unary("not", litNode(true))), ["not", id("bool"), true]);
  assert.deepEqual(f(unary("is_null", col("i"))), ["is_null", id("bool"), false]);
  assert.deepEqual(f(unary("is_not_null", col("i"))), ["is_not_null", id("bool"), false]);
  assert.deepEqual(f(cast(col("i"), "int32")), ["i", id("int32"), true]);
  assert.deepEqual(f(when([[litNode(true), col("y")]], litNode(0n))), ["case", id("float64"), true]);
});

test("a literal's scalar: each kind, uint64 past int64, and an integer past uint64 refused", () => {
  const base = { kind: 1, time_unit: 3 };
  assert.deepEqual(scalar(null), { ...base, null_dtype_code: 5 });
  assert.deepEqual(scalar(true), { ...base, dtype_code: 1, bool_val: true });
  assert.deepEqual(scalar(-7n), { ...base, dtype_code: 5, int_val: -7n });
  assert.deepEqual(scalar(2n ** 64n - 1n), { ...base, dtype_code: 9, int_val: -1n });
  assert.deepEqual(scalar({ float: 0.5 }), { ...base, dtype_code: 12, float_val: 0.5 });
  assert.deepEqual(scalar("x"), { kind: 5, time_unit: 3, string_val: "x" });
  for (const v of [2n ** 64n, -(2n ** 63n) - 1n]) {
    assert.equal(
      refused(() => scalar(v), UnsupportedOperation),
      `a literal integer ${v} cannot be encoded: it is outside int64 and uint64; pass it as a float`,
    );
  }
  const literal = (n: Node): unknown => exprField(n, FIELDS).arrow_type_id;
  assert.deepEqual(
    [litNode(null), litNode(false), litNode(1n), litNode(2n ** 63n), litNode({ float: 1 }), litNode("t")].map(literal),
    [id("int64"), id("bool"), id("int64"), id("uint64"), id("float64"), id("string")],
  );
  assert.equal(exprField(litNode("t"), FIELDS).nullable, false);
});

test("each aggregate's field: a count int64 never null, the statistics float64, a sum int64 over a narrow int, min and max the input's", () => {
  const agg = (func: Parameters<typeof aggField>[1]["func"], arg: Node | null): Field =>
    aggField("a", { func, args: arg === null ? [] : [arg] }, FIELDS);
  assert.deepEqual(agg("count", null), field("a", id("int64"), false));
  assert.deepEqual(agg("count_distinct", col("s")), field("a", id("int64"), false));
  for (const func of ["mean", "median", "stddev_samp", "var_samp"] as const) {
    assert.deepEqual(agg(func, col("i")), field("a", id("float64"), true));
  }
  assert.deepEqual(aggField("a", { func: "sum", args: [col("i8")] }, [field("i8", id("int8"), true)]), field("a", id("int64"), true));
  assert.deepEqual(agg("sum", col("y")), field("a", id("float64"), true));
  assert.deepEqual(agg("min", col("s")), field("a", id("string"), true));
  assert.deepEqual(agg("max", col("ts")), { ...field("a", id("timestamp_us"), true), tz: "UTC" });
  assert.deepEqual(agg("min", col("d")), { ...field("a", id("decimal128"), true), decimal_precision: 10n, decimal_scale: 2n });
  assert.deepEqual(agg("max", col("w")), { ...field("a", id("decimal256"), true), decimal_precision: 40n, decimal_scale: 3n });
  assert.deepEqual(agg("max", col("bad")), field("a", id("decimal128"), true));
  const overScale = [dec("o", 5, 6)];
  assert.deepEqual(aggField("a", { func: "min", args: [col("o")] }, overScale), field("a", id("decimal128"), true));
  const tooWide = [dec("o", 39, 0)];
  assert.deepEqual(aggField("a", { func: "min", args: [col("o")] }, tooWide), field("a", id("decimal128"), true));
});

const SOURCE: Message = { parquet: { paths: ["/t.parquet"], schema: { fields: [field("i", id("int64"), true), field("s", id("string"), true)] }, fs_is_local: true } };
const SCAN: Plan = { k: "scan", path: "/t.parquet", source: SOURCE };

const names = (fields: Field[]): unknown[] => fields.map((f) => f.name);

test("each plan node's columns and output schema: scan, filter, project, aggregate", () => {
  const filter: Plan = { k: "filter", child: SCAN, predicate: compare("gt", col("i"), litNode(1n)) };
  const project: Plan = { k: "project", child: filter, items: [["s", col("s")], ["j", arith("add", col("i"), litNode(1n))]] };
  const aggregate: Plan = { k: "aggregate", child: project, keys: ["s"], aggs: [["n", { func: "count", args: [] }]] };
  assert.deepEqual(columnsOf(SCAN), ["i", "s"]);
  assert.deepEqual(columnsOf(filter), ["i", "s"]);
  assert.deepEqual(columnsOf(project), ["s", "j"]);
  assert.deepEqual(columnsOf(aggregate), ["s", "n"]);
  assert.deepEqual(names(planFields(aggregate)), ["s", "n"]);
  const wire = encodePlan(aggregate);
  const agg = wire.aggregate as Message;
  assert.deepEqual(agg.agg_exprs, [{ func: 2, has_alias_name: true, alias_name: "n" }]);
  const projected = (agg.child as Message).project as Message;
  // An item that is no column of its own name is aliased to it.
  assert.deepEqual((projected.exprs as Message[]).map((e) => Object.keys(e)[0]), ["col_ref", "alias"]);
  assert.deepEqual(envelope(SCAN).format_version, 4);
});

test("an aggregate's argument is its child0; a scan with no schema scans no column; Hive partition columns follow the files'", () => {
  const sum: Plan = { k: "aggregate", child: SCAN, keys: [], aggs: [["t", { func: "sum", args: [col("i")] }]] };
  const expr = ((encodePlan(sum).aggregate as Message).agg_exprs as Message[])[0] as Message;
  assert.deepEqual([expr.has_child0, (expr.child0 as Message).col_ref], [true, { name: "i", side: 1 }]);
  const bare: Plan = { k: "scan", path: "/x", source: { parquet: { paths: ["/x"] } } };
  assert.deepEqual(encodePlan(bare), {
    output_schema: { fields: [] },
    scan: { source: bare.source, has_schema: true, schema: {}, source_kind: 1 },
  });
  const hive: Plan = { k: "scan", path: "/h", source: { parquet: { paths: ["/h"], partition_cols: [field("k", id("int64"), true)] } } };
  assert.deepEqual(names(planFields(hive)), ["k"]);
});

test("the predicates, the column references, and the comparison of trees", () => {
  assert.deepEqual(
    [compare("eq", col("a"), col("b")), boolOp("or", col("a"), col("b")), unary("is_null", col("a")), litNode(null), litNode(true), alias(litNode(false), "f"), col("a"), litNode(1n), arith("add", col("a"), col("b")), cast(col("a"), "int64"), when([[col("a"), col("b")]], col("c"))].map(isPredicate),
    [true, true, true, true, true, true, false, false, false, false, false],
  );
  assert.deepEqual(columnRefs(when([[col("a"), col("b")]], arith("add", col("c"), litNode(1n)))), ["a", "b", "c"]);
  assert.deepEqual(columnRefs(cast(alias(col("x"), "y"), "int64")), ["x"]);
  assert.equal(same([1], { 0: 1 }), false);
  assert.equal(same({ a: 1 }, { a: 1, b: 2 }), false);
  assert.equal(same(null, {}), false);
  assert.equal(same({ a: [1, { b: 2 }] }, { a: [1, { b: 2 }] }), true);
  assert.equal(same(1, 2), false);
  assert.equal(
    refused(() => encodeExpr(col("nope"), [field("a", id("int64"), true)]), RangeError),
    "no column named 'nope' in this frame; the frame's columns are: a",
  );
});

test("the functions of one row: each one's field, its message and its column references", () => {
  const ref = (name: string): Message => ({ col_ref: { name, side: 1 } });
  const [i, y, str] = [ref("i"), ref("y"), ref("s")];
  const cases: [Node, string, ArrowName, Message, string[]][] = [
    [sqrt(col("y")), "math_fn", "float64", { math_fn: { op: 3, child: y } }, ["y"]],
    [pow(col("y"), col("i")), "math_fn", "float64", { math_fn2: { op: 2, left: y, right: i } }, ["y", "i"]],
    [roundDigits("round", col("y"), 2), "round", "float64", { round_digits: { op: 1, child: y, digits: 2 } }, ["y"]],
    [roundDigits("round_half_even", col("y"), 0), "round", "float64", { round_digits: { op: 3, child: y, digits: 0 } }, ["y"]],
    [unary("abs", col("i")), "abs", "int64", { unary_op: { op: 5, child: i } }, ["i"]],
    [substring(col("s"), -2, -1), "substring", "string", { substring: { child: str, start: -2, length: -1 } }, ["s"]],
    [stringFnN("concat", [col("s"), col("i")]), "string_fn_n", "string", { string_fn_n: { op: 1, args: [str, i] } }, ["s", "i"]],
    [extract("year", col("ts")), "extract", "int64", { extract: { unit: 1, child: ref("ts") } }, ["ts"]],
  ];
  for (const [node, name, type, message, refs] of cases) {
    assert.deepEqual(exprField(node, FIELDS), field(name, id(type), true), name);
    assert.deepEqual(encodeExpr(node, FIELDS), message, name);
    assert.deepEqual(columnRefs(node), refs, name);
    assert.equal(isPredicate(node), false, name);
  }
  assert.equal(exprField(unary("abs", col("z")), FIELDS).nullable, false);
  assert.deepEqual(exprField(regexp("full_match", col("s"), "a"), FIELDS), field("regexp_full_match", id("bool"), true));
  assert.deepEqual(exprField(regexp("like", col("s"), "a"), FIELDS), field("regexp_like", id("bool"), true));
  assert.deepEqual(exprField(regexp("substr", col("s"), "a"), FIELDS), field("regexp_substr", id("string"), true));
  assert.equal(isPredicate(regexp("like", col("s"), "a")), true);
});

test("a date and a time literal: the days and the microseconds since the epoch, before it too, and their fields", () => {
  assert.deepEqual([scalar({ days: -1 }).kind, scalar({ days: -1 }).date32_val], [3, -1]);
  assert.deepEqual([scalar({ micros: -5n }).kind, scalar({ micros: -5n }).ts_micros], [4, -5n]);
  assert.deepEqual(exprField(litNode({ days: 0 }), FIELDS), field("literal", id("date32"), false));
  assert.deepEqual(exprField(litNode({ micros: 0n }), FIELDS), field("literal", id("timestamp_us"), false));
  assert.equal(same(litNode({ float: NaN }), litNode({ float: NaN })), true);
  assert.equal(same(litNode({ float: 0 }), litNode({ float: -0 })), false);
});

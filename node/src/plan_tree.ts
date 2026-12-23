// The plan a frame builds, as a tree of nodes, and that tree as the
// `komira.plan.v1` messages the plan door reads (plan_wire.ts).
//
// The nodes are the ones komira's Python plan builder has (python/komira/_ops)
// for what a frame of the polars shape writes, and they encode as
// python/komira/_plan encodes them, so the same plan is the same bytes from
// either language. Each plan node carries the schema of its output, which
// the engine derives again from the node's inputs and compares, refusing the
// plan when they differ, so every field here is derived by the engine's own
// rules (`walk_expr_field`, src/plan_expr/expr_walk.mojo, and the node
// factories of src/plan_ir/logical_plan.mojo):
//
//   Scan       the source libkomira described, its whole schema, read with no
//              projection, filter or row count: the schema of Parquet files,
//              or the binding of a CSV or NDJSON file
//   Filter     the child's fields
//   Sort       the child's fields
//   Limit      the child's fields
//   Project    one field per item; an item that is not a column of its own
//              name is aliased to it
//   Aggregate  the keys' fields, then one per aggregate
//
// Nothing is optimized or reordered: the engine's optimizer gets the plan as
// the tree says it.

import { UnsupportedOperation } from "./errors.ts";
import {
  AGG_FN,
  BINARY_OP,
  COL_SIDE,
  DTYPE,
  SCALAR_KIND,
  SCALAR_TIME_UNIT,
  SOURCE_KIND,
  UNARY_OP,
  arrowId,
  arrowName,
  type ArrowName,
  type Message,
} from "./plan_wire.ts";

// ---- expressions ---------------------------------------------------------------

/** A literal's value: null, a boolean, an integer (a bigint), a float, or a string. */
export type LitValue = null | boolean | bigint | { readonly float: number } | string;

/** The comparison operators. */
export type CompareOp = "eq" | "ne" | "lt" | "le" | "gt" | "ge";
/** The arithmetic operators. */
export type ArithOp = "add" | "sub" | "mul" | "div" | "mod";
/** The unary operators a frame writes. */
export type UnaryOp = "not" | "is_null" | "is_not_null" | "trunc";
/** The types a cast of a frame targets: a primitive type, or the Arrow string type. */
export type CastTarget =
  | "bool"
  | "int8"
  | "int16"
  | "int32"
  | "int64"
  | "uint8"
  | "uint16"
  | "uint32"
  | "uint64"
  | "float32"
  | "float64"
  | "string";

/** An expression node. */
export type Node =
  | { readonly k: "col"; readonly name: string }
  | { readonly k: "lit"; readonly value: LitValue }
  | { readonly k: "compare"; readonly op: CompareOp; readonly left: Node; readonly right: Node }
  | { readonly k: "arith"; readonly op: ArithOp; readonly left: Node; readonly right: Node }
  | { readonly k: "bool"; readonly op: "and" | "or"; readonly left: Node; readonly right: Node }
  | { readonly k: "unary"; readonly op: UnaryOp; readonly child: Node }
  | { readonly k: "cast"; readonly child: Node; readonly target: CastTarget; readonly tryCast?: true }
  | { readonly k: "when"; readonly cases: readonly (readonly [Node, Node])[]; readonly otherwise: Node }
  | { readonly k: "alias"; readonly child: Node; readonly name: string };

/** The aggregate functions a frame writes. */
export type AggFunc = keyof typeof AGG_FN;

/** An aggregate: its function and its arguments (none for a count of rows). */
export interface Agg {
  readonly func: AggFunc;
  readonly args: readonly Node[];
}

/** A reference to the column `name`. */
export const col = (name: string): Node => ({ k: "col", name });
/** A literal. */
export const litNode = (value: LitValue): Node => ({ k: "lit", value });
/** A comparison of two values. */
export const compare = (op: CompareOp, left: Node, right: Node): Node => ({ k: "compare", op, left, right });
/** Arithmetic of two numbers. */
export const arith = (op: ArithOp, left: Node, right: Node): Node => ({ k: "arith", op, left, right });
/** AND or OR of two predicates. */
export const boolOp = (op: "and" | "or", left: Node, right: Node): Node => ({ k: "bool", op, left, right });
/** NOT, or a test for null. */
export const unary = (op: UnaryOp, child: Node): Node => ({ k: "unary", op, child });
/** `child` as the type `target`; with `tryCast`, null where a value does not convert. */
export const cast = (child: Node, target: CastTarget, tryCast = false): Node =>
  tryCast ? { k: "cast", child, target, tryCast: true } : { k: "cast", child, target };
/** The value of the first case whose predicate holds, else `otherwise`. */
export const when = (cases: readonly (readonly [Node, Node])[], otherwise: Node): Node => ({ k: "when", cases, otherwise });
/** `child` under the name `name`. */
export const alias = (child: Node, name: string): Node => ({ k: "alias", child, name });

/** Whether two nodes, aggregates or plans are the same tree. */
export function same(a: unknown, b: unknown): boolean {
  if (a === b) {
    return true;
  }
  if (typeof a !== "object" || typeof b !== "object" || a === null || b === null) {
    return false;
  }
  if (Array.isArray(a) !== Array.isArray(b)) {
    return false;
  }
  const ka = Object.keys(a);
  const kb = Object.keys(b);
  if (ka.length !== kb.length) {
    return false;
  }
  return ka.every((k) => same((a as Record<string, unknown>)[k], (b as Record<string, unknown>)[k]));
}

/** Whether `node` is known to give a boolean: a comparison, `and`, `or`, `not`, a null check, a boolean or null literal. */
export function isPredicate(node: Node): boolean {
  switch (node.k) {
    case "compare":
    case "bool":
      return true;
    case "unary":
      return node.op === "not" || node.op === "is_null" || node.op === "is_not_null";
    case "lit":
      return node.value === null || typeof node.value === "boolean";
    case "alias":
      return isPredicate(node.child);
    default:
      return false;
  }
}

/** The column references of `node`, in the order a walk meets them. */
export function columnRefs(node: Node): string[] {
  switch (node.k) {
    case "col":
      return [node.name];
    case "lit":
      return [];
    case "compare":
    case "arith":
    case "bool":
      return [...columnRefs(node.left), ...columnRefs(node.right)];
    case "when":
      return [...node.cases.flatMap(([c, r]) => [...columnRefs(c), ...columnRefs(r)]), ...columnRefs(node.otherwise)];
    default:
      return columnRefs(node.child);
  }
}

// ---- plans ---------------------------------------------------------------------

/** One key of a sort: a column, its direction and where its nulls go. */
export interface SortKey {
  readonly column: string;
  readonly descending: boolean;
  readonly nullsFirst: boolean;
}

/** A plan node. */
export type Plan =
  | { readonly k: "scan"; readonly path: string; readonly source: Message }
  | { readonly k: "filter"; readonly child: Plan; readonly predicate: Node }
  | { readonly k: "project"; readonly child: Plan; readonly items: readonly (readonly [string, Node])[] }
  | { readonly k: "aggregate"; readonly child: Plan; readonly keys: readonly string[]; readonly aggs: readonly (readonly [string, Agg])[] }
  | { readonly k: "sort"; readonly child: Plan; readonly keys: readonly SortKey[] }
  | { readonly k: "limit"; readonly child: Plan; readonly n: number; readonly offset: number };

/** The column names of `plan`'s output, in order. */
export function columnsOf(plan: Plan): string[] {
  switch (plan.k) {
    case "scan":
      return scanSchema(plan).map((f) => f.name as string);
    case "project":
      return plan.items.map(([name]) => name);
    case "aggregate":
      return [...plan.keys, ...plan.aggs.map(([name]) => name)];
    case "filter":
    case "sort":
    case "limit":
      return columnsOf(plan.child);
  }
}

// ---- fields --------------------------------------------------------------------

/** A `WireField`. */
export type Field = Message;

const NUMERIC = new Set<string>(Object.keys(DTYPE).filter((t) => t !== "invalid"));
const TIMESTAMPS = new Set(["timestamp", "timestamp_s", "timestamp_ms", "timestamp_us", "timestamp_ns"]);

/** The INT32 raw type id: every field's dictionary index type, the engine's default. */
const DICT_INDEX_INT32 = arrowId("int32");

const BOOL = arrowId("bool");
const INT8 = arrowId("int8");
const INT32 = arrowId("int32");
const INT64 = arrowId("int64");
const FLOAT64 = arrowId("float64");
const STRING = arrowId("string");
const DECIMAL128 = arrowId("decimal128");
const DECIMAL256 = arrowId("decimal256");
const INTERVAL_MDN = arrowId("interval_month_day_nano");

const DEC128_MAX_PRECISION = 38n;
const INT32_MIN = -(2n ** 31n);
const INT64_MIN = -(2n ** 63n);
const UINT64_END = 2n ** 64n;

/**
 * The field the engine builds from a name, an Arrow type and nullability
 * (`Field(name, arrow_type, nullable)`, src/arrow/schema.mojo): its DType the
 * type's own for a numeric type, int64 for a timestamp, none otherwise; its
 * dictionary index type INT32.
 */
export function field(name: string, typeId: number, nullable: boolean): Field {
  const arrow = arrowName(typeId);
  const code = NUMERIC.has(arrow) ? DTYPE[arrow as keyof typeof DTYPE] : TIMESTAMPS.has(arrow) ? DTYPE.int64 : DTYPE.invalid;
  return { name, arrow_type_id: typeId, dtype_code: code, nullable, dict_index_type_id: DICT_INDEX_INT32 };
}

/** The input columns by name, the first of each name, as a reference reads them. */
export type Columns = ReadonlyMap<string, Field>;

/** The columns of `fields` by name, the first of each name. */
export function columnsByName(fields: readonly Field[]): Columns {
  const out = new Map<string, Field>();
  for (const f of fields) {
    if (!out.has(f.name as string)) {
      out.set(f.name as string, f);
    }
  }
  return out;
}

/** The error for a column the frame lacks. */
export function unknownColumn(name: string, columns: readonly string[]): RangeError {
  return new RangeError(`no column named '${name}' in this frame; the frame's columns are: ${columns.join(", ")}`);
}

/** Throws `unknownColumn` for the first column `node` names that `columns` lacks. */
function checkColumns(node: Node, columns: Columns): void {
  for (const name of columnRefs(node)) {
    if (!columns.has(name)) {
      throw unknownColumn(name, [...columns.keys()]);
    }
  }
}

const num = (v: unknown): bigint => (typeof v === "bigint" ? v : BigInt((v as number | undefined) ?? 0));

/** The field a column reference resolves to: the column's type, nullability, precision, scale, zone and children, and nothing else. */
function carry(column: Field, name: string): Field {
  const f = field(name, typeOf(column), (column.nullable as boolean | undefined) ?? false);
  f.decimal_precision = column.decimal_precision;
  f.decimal_scale = column.decimal_scale;
  f.tz = column.tz;
  f.child_names = column.child_names;
  f.child_type_ids = column.child_type_ids;
  f.child_nullables = column.child_nullables;
  return f;
}

function typeOf(f: Field): number {
  return (f.arrow_type_id as number | undefined) ?? 0;
}

function decimal(precision: bigint, scale: bigint): Field {
  const f = field("expr", DECIMAL128, true);
  f.decimal_precision = precision;
  f.decimal_scale = scale;
  return f;
}

const max = (a: bigint, b: bigint): bigint => (a > b ? a : b);
const min = (a: bigint, b: bigint): bigint => (a < b ? a : b);

function decimalAdd(p1: bigint, s1: bigint, p2: bigint, s2: bigint): Field {
  const scale = max(s1, s2);
  return decimal(min(max(p1 - s1, p2 - s2) + scale + 1n, DEC128_MAX_PRECISION), scale);
}

function decimalMul(p1: bigint, s1: bigint, p2: bigint, s2: bigint): Field {
  return decimal(min(p1 + p2 + 1n, DEC128_MAX_PRECISION), s1 + s2);
}

/** An int literal the wire carries as int64 that int32 cannot hold. */
function intOutsideInt32(node: Node): boolean {
  if (node.k !== "lit" || typeof node.value !== "bigint") {
    return false;
  }
  const v = node.value;
  return v >= INT64_MIN && v < -INT64_MIN && !(v >= INT32_MIN && v < -INT32_MIN);
}

function arithField(node: Extract<Node, { k: "arith" }>, columns: Columns): Field {
  const left = fieldOf(node.left, columns);
  const right = fieldOf(node.right, columns);
  const lt = typeOf(left);
  const rt = typeOf(right);
  const op = node.op;
  if (lt === INTERVAL_MDN && rt === INTERVAL_MDN && (op === "add" || op === "sub")) {
    return field("expr", INTERVAL_MDN, true);
  }
  const p = (f: Field): bigint => num(f.decimal_precision);
  const s = (f: Field): bigint => num(f.decimal_scale);
  if (lt === DECIMAL128 && rt === DECIMAL128) {
    if (op === "add" || op === "sub") {
      return decimalAdd(p(left), s(left), p(right), s(right));
    }
    if (op === "mul") {
      return decimalMul(p(left), s(left), p(right), s(right));
    }
    if (op === "div") {
      return field("expr", FLOAT64, true);
    }
    return decimal(p(left), s(left));
  }
  if (lt === DECIMAL128 || rt === DECIMAL128) {
    if (lt === FLOAT64 || rt === FLOAT64) {
      return field("expr", FLOAT64, true);
    }
    const [dec, other] = lt === DECIMAL128 ? [left, rt] : [right, lt];
    if (other === INT64) {
      if (op === "div") {
        return field("expr", FLOAT64, true);
      }
      if (op === "mul") {
        return decimalMul(p(dec), s(dec), 19n, 0n);
      }
      if (op === "add" || op === "sub") {
        return decimalAdd(p(dec), s(dec), 19n + s(dec), s(dec));
      }
    }
    return decimal(p(dec), s(dec));
  }
  let result = lt === FLOAT64 || rt === FLOAT64 ? FLOAT64 : lt;
  if (result === INT32 && op !== "mod" && intOutsideInt32(node.right)) {
    result = INT64;
  }
  return field("expr", result, true);
}

/** A boolean: `not` nullable, a null check never; `trunc` of its operand's type, named `trunc`. */
function unaryField(node: Extract<Node, { k: "unary" }>, columns: Columns): Field {
  if (node.op === "trunc") {
    const child = fieldOf(node.child, columns);
    return field("trunc", typeOf(child), child.nullable as boolean);
  }
  return node.op === "not" ? field("not", BOOL, true) : field(node.op, BOOL, false);
}

/**
 * A CASE is of its first result's type, nullable. The engine makes an int or
 * NULL literal result a float64 in a CASE with a float64 result; the CASEs a
 * frame writes never pair such a literal with a float64 result (each zero
 * they hold is of their work type), so no literal here is promoted.
 */
function whenField(node: Extract<Node, { k: "when" }>, columns: Columns): Field {
  return field("case", typeOf(fieldOf((node.cases[0] as readonly [Node, Node])[1], columns)), true);
}

/** The field of `node` over `columns`, whose names `checkColumns` found in it. */
function fieldOf(node: Node, columns: Columns): Field {
  switch (node.k) {
    case "col":
      return carry(columns.get(node.name) as Field, node.name);
    case "alias": {
      const f = fieldOf(node.child, columns);
      f.name = node.name;
      return f;
    }
    case "lit":
      return literalField(scalar(node.value));
    case "compare":
    case "bool":
      return field("expr", BOOL, true);
    case "arith":
      return arithField(node, columns);
    case "unary":
      return unaryField(node, columns);
    case "cast": {
      // A cast that may fail is null where it does.
      const child = fieldOf(node.child, columns);
      return field(child.name as string, arrowId(node.target), (child.nullable as boolean) || node.tryCast === true);
    }
    case "when":
      return whenField(node, columns);
  }
}

/** The output field the engine derives for `node` over the input columns `fields`. */
export function exprField(node: Node, fields: readonly Field[]): Field {
  const columns = columnsByName(fields);
  checkColumns(node, columns);
  return fieldOf(node, columns);
}

/** The name of the Arrow type the engine derives for `node` over `fields`. */
export function arrowTypeOf(node: Node, fields: readonly Field[]): string {
  return arrowName(typeOf(exprField(node, fields)));
}

// ---- literals ------------------------------------------------------------------

function refuseLiteral(what: string, why: string): UnsupportedOperation {
  return new UnsupportedOperation(`a literal ${what} cannot be encoded: ${why}`);
}

/**
 * The `WireScalar` of a literal value: an integer an int64, or a uint64 past
 * int64's range; a float a float64; a NULL of no type an int64 NULL.
 */
export function scalar(value: LitValue): Message {
  const s: Message = { kind: SCALAR_KIND.dtype, time_unit: SCALAR_TIME_UNIT.micro };
  if (value === null) {
    s.null_dtype_code = DTYPE.int64;
  } else if (typeof value === "boolean") {
    s.dtype_code = DTYPE.bool;
    s.bool_val = value;
  } else if (typeof value === "bigint") {
    if (value < INT64_MIN || value >= UINT64_END) {
      throw refuseLiteral(`integer ${value}`, "it is outside int64 and uint64; pass it as a float");
    }
    if (value < -INT64_MIN) {
      s.dtype_code = DTYPE.int64;
      s.int_val = value;
    } else {
      // uint64 travels as its two's-complement bit pattern in int_val.
      s.dtype_code = DTYPE.uint64;
      s.int_val = value - UINT64_END;
    }
  } else if (typeof value === "string") {
    s.kind = SCALAR_KIND.string;
    s.string_val = value;
  } else {
    s.dtype_code = DTYPE.float64;
    s.float_val = value.float;
  }
  return s;
}

/** The field the engine types a literal with: named `literal`, never nullable, typed by its DType (a NULL by the type it stands for). */
function literalField(s: Message): Field {
  if (s.kind === SCALAR_KIND.string) {
    return field("literal", STRING, false);
  }
  const code = (s.dtype_code ?? s.null_dtype_code) as number;
  const name = (Object.keys(DTYPE) as (keyof typeof DTYPE)[]).find((k) => DTYPE[k] === code) as ArrowName;
  return field("literal", arrowId(name), false);
}

// ---- expressions on the wire -------------------------------------------------------

function encodeNode(node: Node, columns: Columns): Message {
  switch (node.k) {
    case "col":
      return { col_ref: { name: node.name, side: COL_SIDE.none } };
    case "lit":
      return { literal: scalar(node.value) };
    case "compare":
    case "arith":
    case "bool":
      return {
        binary_op: { op: BINARY_OP[node.op], left: encodeNode(node.left, columns), right: encodeNode(node.right, columns) },
      };
    case "unary":
      return { unary_op: { op: UNARY_OP[node.op], child: encodeNode(node.child, columns) } };
    case "cast":
      // A cast to a string carries no DType: the engine has none for it.
      return {
        cast: {
          child: encodeNode(node.child, columns),
          target_dtype_code: node.target === "string" ? DTYPE.invalid : DTYPE[node.target],
          target_arrow_type_id: arrowId(node.target),
          try_cast: node.tryCast === true,
        },
      };
    case "when": {
      return {
        when: {
          cases: node.cases.map(([c, r]) => ({ condition: encodeNode(c, columns), result: encodeNode(r, columns) })),
          default_expr: encodeNode(node.otherwise, columns),
        },
      };
    }
    case "alias":
      return { alias: { child: encodeNode(node.child, columns), name: node.name } };
  }
}

/** `node` as a `WireExpr` over the input columns `fields`; RangeError (unknownColumn) for a column they lack. */
export function encodeExpr(node: Node, fields: readonly Field[]): Message {
  const columns = columnsByName(fields);
  checkColumns(node, columns);
  return encodeNode(node, columns);
}

// ---- aggregates ------------------------------------------------------------------

const SUM_TO_INT64 = new Set(["bool", "int8", "int16", "int32"].map((t) => arrowId(t as ArrowName)));
const TIMESTAMP_IDS = new Set([...TIMESTAMPS].map((t) => arrowId(t as ArrowName)));
const DECIMAL_MAX = new Map([
  [DECIMAL128, 38n],
  [DECIMAL256, 76n],
]);

function validDecimal(f: Field): boolean {
  const top = DECIMAL_MAX.get(typeOf(f));
  const p = num(f.decimal_precision);
  const s = num(f.decimal_scale);
  return top !== undefined && 1n <= p && p <= top && 0n <= s && s <= p;
}

/**
 * The output field the engine derives for the aggregate `agg` named `name`
 * over the input columns `fields` (`_infer_agg_field`,
 * src/plan_ir/logical_plan.mojo): a count is an int64 that is never null, a
 * mean, median and the statistics float64, a sum an int64 over a narrower
 * signed int (the sums a frame writes are of int8, int16, int64 or float64:
 * the frame widens every other type first, expr.ts), and min and max the
 * input's type.
 */
export function aggField(name: string, agg: Agg, fields: readonly Field[]): Field {
  const { func } = agg;
  if (func === "count" || func === "count_distinct") {
    return field(name, INT64, false);
  }
  if (func === "mean" || func === "median" || func === "stddev_samp" || func === "var_samp") {
    return field(name, FLOAT64, true);
  }
  const arg = exprField(agg.args[0] as Node, fields);
  const t = typeOf(arg);
  if (func === "sum") {
    return field(name, SUM_TO_INT64.has(t) ? INT64 : t, true);
  }
  const out = field(name, t, true);
  if (TIMESTAMP_IDS.has(t)) {
    out.tz = arg.tz;
  }
  if (validDecimal(arg)) {
    out.decimal_precision = arg.decimal_precision;
    out.decimal_scale = arg.decimal_scale;
  }
  return out;
}

function aggExpr(name: string, agg: Agg, fields: readonly Field[]): Message {
  const out: Message = { func: AGG_FN[agg.func] };
  agg.args.forEach((arg, slot) => {
    out[`has_child${slot}`] = true;
    out[`child${slot}`] = encodeExpr(arg, fields);
  });
  out.has_alias_name = true;
  out.alias_name = name;
  return out;
}

// ---- plans on the wire -----------------------------------------------------------

/** The format version of a plan that carries no write target (`PLAN_WIRE_FORMAT_VERSION`). */
export const FORMAT_VERSION = 4;

/** The columns a scan reads: a binding's schema; Parquet files' columns, then their Hive partition columns. */
export function scanSchema(scan: Extract<Plan, { k: "scan" }>): Field[] {
  const binding = scan.source.binding as Message | undefined;
  if (binding !== undefined) {
    return ((binding.schema as Message | undefined)?.fields as Field[] | undefined) ?? [];
  }
  const parquet = scan.source.parquet as Message;
  const schema = (parquet.schema as Message | undefined) ?? {};
  return [...((schema.fields as Field[] | undefined) ?? []), ...((parquet.partition_cols as Field[] | undefined) ?? [])];
}

/** The layouts a scan of a binding takes: the binding's own, columnar or by row. */
const LAYOUTS: readonly number[] = [SOURCE_KIND.columnar, SOURCE_KIND.row];

/**
 * A scan: the whole schema, read with no projection, filter or row count;
 * Parquet files laid out by column, a binding as it declares.
 */
function encodeScan(scan: Extract<Plan, { k: "scan" }>): Message {
  const fields = scanSchema(scan);
  const binding = scan.source.binding as Message | undefined;
  if (binding !== undefined) {
    const layout = (binding.orientation as number | undefined) ?? 0;
    if (!LAYOUTS.includes(layout)) {
      throw new UnsupportedOperation(
        `the binding of '${scan.path}' declares no columnar or row layout (orientation ${layout}), so its scan cannot be encoded`,
      );
    }
    return {
      output_schema: { fields },
      scan: { source: scan.source, has_schema: true, schema: binding.schema ?? {}, source_kind: layout },
    };
  }
  const parquet = scan.source.parquet as Message;
  const own = (parquet.schema as Message | undefined) ?? {};
  const schema = parquet.partition_cols === undefined ? own : { ...own, fields };
  return {
    output_schema: { fields },
    scan: { source: scan.source, has_schema: true, schema, source_kind: SOURCE_KIND.columnar },
  };
}

function outputFields(plan: Message): Field[] {
  return ((plan.output_schema as Message).fields as Field[] | undefined) ?? [];
}

/** A project item as the expression the engine names `name`: a column of that name, else aliased. */
function itemExpr(name: string, node: Node): Node {
  return node.k === "col" && node.name === name ? node : alias(node, name);
}

/** `plan` as a `WirePlan`, each node with the output schema the engine derives for it. */
export function encodePlan(plan: Plan): Message {
  if (plan.k === "scan") {
    return encodeScan(plan);
  }
  const child = encodePlan(plan.child);
  const fields = outputFields(child);
  switch (plan.k) {
    case "filter":
      return { output_schema: { fields }, filter: { predicate: encodeExpr(plan.predicate, fields), child } };
    case "sort":
      return {
        output_schema: { fields },
        sort: {
          keys: plan.keys.map((key) => key.column),
          descending: plan.keys.map((key) => key.descending),
          nulls_first: plan.keys.map((key) => key.nullsFirst),
          child,
        },
      };
    case "limit":
      return { output_schema: { fields }, limit: { n: plan.n, offset: plan.offset, child } };
    case "project": {
      const items = plan.items.map(([name, node]) => itemExpr(name, node));
      return {
        output_schema: { fields: items.map((item) => exprField(item, fields)) },
        project: { exprs: items.map((item) => encodeExpr(item, fields)), child },
      };
    }
    case "aggregate":
      return {
        output_schema: {
          fields: [...plan.keys.map((k) => exprField(col(k), fields)), ...plan.aggs.map(([name, agg]) => aggField(name, agg, fields))],
        },
        aggregate: {
          group_by: plan.keys.map((k) => encodeExpr(col(k), fields)),
          agg_exprs: plan.aggs.map(([name, agg]) => aggExpr(name, agg, fields)),
          child,
        },
      };
  }
}

/** The output fields of `plan`, as the engine derives them. */
export function planFields(plan: Plan): Field[] {
  return outputFields(encodePlan(plan));
}

/** `plan` as the `WirePlanEnvelope` the plan door takes. */
export function envelope(plan: Plan): Message {
  return { format_version: FORMAT_VERSION, plan: encodePlan(plan) };
}

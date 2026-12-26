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
//   Distinct   the child's fields: distinct over every column
//   Union      the first input's fields, which every input has: the same
//              names, types and nullability
//   Project    one field per item; an item that is not a column of its own
//              name is aliased to it. A window item is computed by a
//              partition-by node under it, which appends the window's column
//              (`window_stack`, python/komira/_plan/_window.py)
//   Aggregate  the keys' fields, then one per aggregate
//   Join       the left fields, then the right ones unless the join is a semi
//              or anti join, as they are (join.ts names the right side apart
//              from the left first); the side an outer join pads with nulls
//              is nullable
//
// A plan that writes its rows carries the write target in its envelope,
// whose format version is then the one that has a write target.
//
// Nothing is optimized or reordered: the engine's optimizer gets the plan as
// the tree says it.

import { UnsupportedOperation } from "./errors.ts";
import { windowStack } from "./plan_window.ts";
import {
  AGG_FN,
  BINARY_OP,
  COL_SIDE,
  DTYPE,
  EXTRACT,
  FRAME_BOUND,
  FRAME_UNITS,
  JOIN_ALGO,
  JOIN_TYPE,
  REGEXP_OP,
  SCALAR_KIND,
  SCALAR_TIME_UNIT,
  SOURCE_KIND,
  STRING_FN,
  STRING_OP,
  UNARY_OP,
  WINDOW_FN,
  WRITE_CODEC,
  WRITE_FORMAT,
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
/**
 * The types a cast of a frame targets: a primitive type, or an Arrow type
 * alone: the string type, the date, and a timestamp or a duration of a unit.
 */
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
  | "string"
  | "date32"
  | `timestamp_${TimeUnit}`
  | `duration_${TimeUnit}`;

/** The units of a timestamp or a duration. */
export type TimeUnit = "s" | "ms" | "us" | "ns";
/** The truncations an extract of a frame reads: `dt.truncate`'s. */
export type ExtractUnit = "trunc_day" | "trunc_month" | "trunc_week";
/** The string tests against a literal pattern. */
export type StringOpName = keyof typeof STRING_OP;
/** The regular expressions a frame writes. */
export type RegexpName = keyof typeof REGEXP_OP;
/** The one-argument string functions a frame writes. */
export type StringFnName = keyof typeof STRING_FN;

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
  | { readonly k: "alias"; readonly child: Node; readonly name: string }
  | { readonly k: "extract"; readonly unit: ExtractUnit; readonly child: Node }
  | { readonly k: "string_op"; readonly op: StringOpName; readonly child: Node; readonly pattern: string }
  | {
      readonly k: "regexp";
      readonly op: RegexpName;
      readonly child: Node;
      readonly pattern: string;
      readonly replacement: string;
      readonly flags: string;
      readonly group: number;
    }
  | { readonly k: "string_fn"; readonly op: StringFnName; readonly child: Node };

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
/** A part of a date or a timestamp, or its truncation to a unit. */
export const extract = (unit: ExtractUnit, child: Node): Node => ({ k: "extract", unit, child });
/** A test of a string against the literal text `pattern`. */
export const stringOp = (op: StringOpName, child: Node, pattern: string): Node => ({ k: "string_op", op, child, pattern });
/** A regular expression over a string: its replacement, flags and group as the op takes them. */
export const regexp = (op: RegexpName, child: Node, pattern: string, replacement = "", flags = "", group = 0): Node => ({
  k: "regexp",
  op,
  child,
  pattern,
  replacement,
  flags,
  group,
});
/** A string function of one string. */
export const stringFn = (op: StringFnName, child: Node): Node => ({ k: "string_fn", op, child });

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
    case "string_op":
      return true;
    case "regexp":
      return node.op === "full_match";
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

/** The window functions a frame writes. */
export type WindowFunc = keyof typeof WINDOW_FN;

/** A bound of a window frame: unbounded, the current row, or an offset of rows before or after it. */
export type FrameBound = keyof typeof FRAME_BOUND;

/** The rows a window reads around each row: by row count or by value, from `start` to `end`. */
export interface WindowFrame {
  readonly units: keyof typeof FRAME_UNITS;
  readonly start: FrameBound;
  readonly end: FrameBound;
  readonly startOffset: number;
  readonly endOffset: number;
}

/**
 * A window: the function `func` of the column `arg` (none for a ranking),
 * over each partition of the columns `partitionBy`, its rows ordered by
 * `orderBy`, reading `frame` (the engine's default when null); `offset` is
 * the row distance of a lag or a lead. Only an item of a projection is one.
 */
export interface Window {
  readonly k: "window";
  readonly func: WindowFunc;
  readonly arg: string | null;
  readonly offset: number;
  readonly partitionBy: readonly string[];
  readonly orderBy: readonly SortKey[];
  readonly frame: WindowFrame | null;
}

/** An item of a projection: an expression, or a window. */
export type Item = Node | Window;

/** The join kinds a plan's join takes. */
export type JoinHow = keyof typeof JOIN_TYPE;

/** A plan node. */
export type Plan =
  | { readonly k: "scan"; readonly path: string; readonly source: Message }
  | { readonly k: "filter"; readonly child: Plan; readonly predicate: Node }
  | { readonly k: "project"; readonly child: Plan; readonly items: readonly (readonly [string, Item])[] }
  | { readonly k: "aggregate"; readonly child: Plan; readonly keys: readonly string[]; readonly aggs: readonly (readonly [string, Agg])[] }
  | { readonly k: "sort"; readonly child: Plan; readonly keys: readonly SortKey[] }
  | { readonly k: "limit"; readonly child: Plan; readonly n: number; readonly offset: number }
  | { readonly k: "distinct"; readonly child: Plan }
  | { readonly k: "union"; readonly children: readonly Plan[] }
  | {
      readonly k: "join";
      readonly left: Plan;
      readonly right: Plan;
      readonly how: JoinHow;
      readonly leftOn: readonly string[];
      readonly rightOn: readonly string[];
    };

/** The joins whose output holds the left columns only. */
const LEFT_ONLY: ReadonlySet<JoinHow> = new Set(["semi", "anti"]);

/** The column names of `plan`'s output, in order. */
export function columnsOf(plan: Plan): string[] {
  switch (plan.k) {
    case "scan":
      return scanSchema(plan).map((f) => f.name as string);
    case "project":
      return plan.items.map(([name]) => name);
    case "aggregate":
      return [...plan.keys, ...plan.aggs.map(([name]) => name)];
    case "join": {
      const left = columnsOf(plan.left);
      if (LEFT_ONLY.has(plan.how)) {
        return left;
      }
      // joinPlan names each right column apart from the left's.
      return [...left, ...columnsOf(plan.right)];
    }
    case "union":
      return columnsOf(plan.children[0] as Plan);
    case "filter":
    case "sort":
    case "limit":
    case "distinct":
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
const LIST = arrowId("list");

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

/** A literal a float64 CASE makes a float64: a NULL (the CASEs a frame builds hold no integer literal beside a float64). */
function promotable(node: Node): boolean {
  return node.k === "lit" && node.value === null;
}

/**
 * Whether a CASE is a float64, a result or its default being one: its NULL
 * literal results are then float64 literals, as the SQL binder
 * makes them (`promotes`, python/komira/_plan/_field.py).
 */
function promotes(node: Extract<Node, { k: "when" }>, columns: Columns): boolean {
  return [...node.cases.map(([, r]) => r), node.otherwise].some((r) => typeOf(fieldOf(r, columns)) === FLOAT64);
}

/** A CASE is of its first result's type, a literal one as `promotes` makes it, nullable. */
function whenField(node: Extract<Node, { k: "when" }>, columns: Columns): Field {
  const first = (node.cases[0] as readonly [Node, Node])[1];
  const type = promotable(first) && promotes(node, columns) ? FLOAT64 : typeOf(fieldOf(first, columns));
  return field("case", type, true);
}

/** The field of a regular expression: a boolean, a string, or a list of strings, named by its op. */
function regexpField(node: Extract<Node, { k: "regexp" }>): Field {
  switch (node.op) {
    case "full_match":
      return field("regexp_full_match", BOOL, true);
    case "replace":
      return field("regexp_replace", STRING, true);
    case "extract":
      return field("regexp", STRING, true);
    case "split_to_array": {
      const f = field("regexp_split", LIST, true);
      f.child_names = ["item"];
      f.child_type_ids = [STRING];
      f.child_nullables = [true];
      return f;
    }
  }
}

/** A truncation keeps its operand's field, named `date_trunc`. */
function extractField(node: Extract<Node, { k: "extract" }>, columns: Columns): Field {
  const f = fieldOf(node.child, columns);
  f.name = "date_trunc";
  return f;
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
    case "string_op":
      return field("str_op", BOOL, true);
    case "regexp":
      return regexpField(node);
    case "string_fn":
      return field("string_fn", node.op === "length" ? INT64 : STRING, true);
    case "extract":
      return extractField(node, columns);
  }
}

/** The output field the engine derives for `node` over the input columns `fields`. */
export function exprField(node: Node, fields: readonly Field[]): Field {
  const columns = columnsByName(fields);
  checkColumns(node, columns);
  return fieldOf(node, columns);
}

// ---- literals ------------------------------------------------------------------

function refuseLiteral(what: string, why: string): UnsupportedOperation {
  return new UnsupportedOperation(`a literal ${what} cannot be encoded: ${why}`);
}

/**
 * The `WireScalar` of a literal value: an integer an int64, or a uint64 past
 * int64's range; a float a float64; a NULL of no type an int64 NULL, or with
 * `asFloat` a float64 NULL: the NULL results of a float64 CASE. (The CASEs a
 * frame builds hold no integer literal beside a float64 result: scope.ts
 * makes it a float literal first.)
 */
export function scalar(value: LitValue, asFloat = false): Message {
  const s: Message = { kind: SCALAR_KIND.dtype, time_unit: SCALAR_TIME_UNIT.micro };
  if (value === null) {
    s.null_dtype_code = asFloat ? DTYPE.float64 : DTYPE.int64;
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

/**
 * The DType a cast to an Arrow type alone carries beside it
 * (`_arrow_to_physical_dtype`, src/plan_expr/expr.mojo): a date's int32, a
 * timestamp's and a duration's int64, none for a string.
 */
function castDtype(target: CastTarget): number {
  if (target in DTYPE) {
    return DTYPE[target as keyof typeof DTYPE];
  }
  if (target === "date32") {
    return DTYPE.int32;
  }
  return target === "string" ? DTYPE.invalid : DTYPE.int64;
}

/** A CASE's result `node`: a NULL literal one as a float64 when the CASE `promote`s it. */
function encodeResult(node: Node, columns: Columns, promote: boolean): Message {
  return promote && node.k === "lit" ? { literal: scalar(node.value, true) } : encodeNode(node, columns);
}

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
      return {
        cast: {
          child: encodeNode(node.child, columns),
          target_dtype_code: castDtype(node.target),
          target_arrow_type_id: arrowId(node.target),
          try_cast: node.tryCast === true,
        },
      };
    case "when": {
      const promote = promotes(node, columns);
      return {
        when: {
          cases: node.cases.map(([c, r]) => ({ condition: encodeNode(c, columns), result: encodeResult(r, columns, promote) })),
          default_expr: encodeResult(node.otherwise, columns, promote),
        },
      };
    }
    case "alias":
      return { alias: { child: encodeNode(node.child, columns), name: node.name } };
    case "extract":
      return { extract: { unit: EXTRACT[node.unit], child: encodeNode(node.child, columns) } };
    case "string_op":
      return { string_op: { op: STRING_OP[node.op], child: encodeNode(node.child, columns), pattern: node.pattern } };
    case "regexp":
      return {
        regexp: {
          op: REGEXP_OP[node.op],
          child: encodeNode(node.child, columns),
          pattern: node.pattern,
          replacement: node.replacement,
          flags: node.flags,
          group: node.group,
        },
      };
    case "string_fn":
      return { string_fn: { op: STRING_FN[node.op], child: encodeNode(node.child, columns) } };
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

/** The format version of a plan that carries a write target (`PLAN_WIRE_WRITE_TARGET_MIN_VERSION`). */
export const WRITE_FORMAT_VERSION = 5;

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

/** The output fields a `WirePlan` declares. */
export function outputFields(plan: Message): Field[] {
  return ((plan.output_schema as Message).fields as Field[] | undefined) ?? [];
}

/** A project item as the expression the engine names `name`: a column of that name, else aliased. */
function itemExpr(name: string, node: Node): Node {
  return node.k === "col" && node.name === name ? node : alias(node, name);
}

// ---- joins -------------------------------------------------------------------------

const LEFT_PADDED: ReadonlySet<JoinHow> = new Set(["right", "full"]);
const RIGHT_PADDED: ReadonlySet<JoinHow> = new Set(["left", "full"]);

/** A join: its output the left fields, then the right ones unless it is a semi or anti join, each nullable on a padded side. */
function encodeJoin(plan: Extract<Plan, { k: "join" }>): Message {
  const left = encodePlan(plan.left);
  const right = encodePlan(plan.right);
  const fields = outputFields(left).map((f) => (LEFT_PADDED.has(plan.how) ? { ...f, nullable: true } : { ...f }));
  if (!LEFT_ONLY.has(plan.how)) {
    // joinPlan names each right column apart from the left's.
    fields.push(...outputFields(right).map((f) => (RIGHT_PADDED.has(plan.how) ? { ...f, nullable: true } : { ...f })));
  }
  return {
    output_schema: { fields },
    join: { left, right, left_on: plan.leftOn, right_on: plan.rightOn, join_type: JOIN_TYPE[plan.how], algo_hint: JOIN_ALGO.auto },
  };
}

/** `plan` as a `WirePlan`, each node with the output schema the engine derives for it. */
export function encodePlan(plan: Plan): Message {
  if (plan.k === "scan") {
    return encodeScan(plan);
  }
  if (plan.k === "join") {
    return encodeJoin(plan);
  }
  if (plan.k === "union") {
    // Its inputs are of one schema, which concatPlan and unpivotPlan (reshape.ts) see to.
    const children = plan.children.map(encodePlan);
    return { output_schema: { fields: outputFields(children[0] as Message) }, union_all: { children } };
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
    case "distinct":
      return { output_schema: { fields }, distinct: { child } };
    case "limit":
      return { output_schema: { fields }, limit: { n: plan.n, offset: plan.offset, child } };
    case "project": {
      const [below, nodes] = windowStack(plan.items, child);
      const inputs = outputFields(below);
      const items = nodes.map(([name, node]) => itemExpr(name, node));
      return {
        output_schema: { fields: items.map((item) => exprField(item, inputs)) },
        project: { exprs: items.map((item) => encodeExpr(item, inputs)), child: below },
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

/** The write formats of a plan that writes its rows. */
export type WriteFormat = keyof typeof WRITE_FORMAT;
/** The compressions a write target names. */
export type WriteCodec = keyof typeof WRITE_CODEC;

/** Where a plan's rows are written: a local path, a format and a compression. */
export interface WriteTarget {
  readonly path: string;
  readonly format: WriteFormat;
  readonly codec: WriteCodec;
}

/** `plan` as the `WirePlanEnvelope` the plan door takes; with `target`, the envelope of a plan that writes its rows there. */
export function envelope(plan: Plan, target?: WriteTarget): Message {
  if (target === undefined) {
    return { format_version: FORMAT_VERSION, plan: encodePlan(plan) };
  }
  return {
    format_version: WRITE_FORMAT_VERSION,
    plan: encodePlan(plan),
    write_target: { path: target.path, format: WRITE_FORMAT[target.format], codec: WRITE_CODEC[target.codec] },
  };
}

// The expressions of a plan: their nodes, the field the engine derives for
// each, and each as a `WireExpr` (plan_wire.ts).
//
// The nodes are the ones komira's Python plan builder has
// (python/komira/_ops/_expr.py) for what a frame of the polars shape writes,
// and they encode as python/komira/_plan/_expr.py encodes them. The engine
// derives a projection's fields again from its expressions and refuses a plan
// that says otherwise, so every field here is derived by its own rules
// (`walk_expr_field`, src/plan_expr/expr_walk.mojo; the same as
// python/komira/_plan/_field.py).

import { UnsupportedOperation } from "./errors.ts";
import {
  BINARY_OP,
  COL_SIDE,
  DTYPE,
  EXTRACT,
  MATH_FN,
  MATH_FN2,
  REGEXP_OP,
  ROUND_DIGITS,
  SCALAR_KIND,
  SCALAR_TIME_UNIT,
  STRING_FN,
  STRING_FN_N,
  STRING_OP,
  UNARY_OP,
  arrowId,
  arrowName,
  type ArrowName,
  type Message,
} from "./plan_wire.ts";

// ---- nodes ---------------------------------------------------------------

/**
 * A literal's value: null, a boolean, an integer (a bigint), a float, a
 * string, a date (its days since the Unix epoch) or a time (its microseconds
 * since the epoch).
 */
export type LitValue = null | boolean | bigint | { readonly float: number } | string | { readonly days: number } | { readonly micros: bigint };

/** The comparison operators. */
export type CompareOp = "eq" | "ne" | "lt" | "le" | "gt" | "ge";
/** The arithmetic operators. */
export type ArithOp = "add" | "sub" | "mul" | "div" | "mod";
/** The unary operators a frame writes. */
export type UnaryOp = "not" | "is_null" | "is_not_null" | "abs" | "trunc";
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
/** The parts of a date an extract of a frame reads, and the truncations `dt.truncate` does. */
export type ExtractUnit = "year" | "month" | "day" | "trunc_day" | "trunc_month" | "trunc_week";
/** The string tests against a literal pattern. */
export type StringOpName = keyof typeof STRING_OP;
/** The regular expressions a frame writes. */
export type RegexpName = keyof typeof REGEXP_OP;
/** The one-argument string functions a frame writes. */
export type StringFnName = keyof typeof STRING_FN;
/** The string functions of several strings a frame writes. */
export type StringFnNName = keyof typeof STRING_FN_N;
/** The roundings to a digit count a frame writes. */
export type RoundDigitsOp = keyof typeof ROUND_DIGITS;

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
  | { readonly k: "string_fn"; readonly op: StringFnName; readonly child: Node }
  | { readonly k: "string_fn_n"; readonly op: StringFnNName; readonly args: readonly Node[] }
  | { readonly k: "substring"; readonly child: Node; readonly start: number; readonly length: number }
  | { readonly k: "round_digits"; readonly op: RoundDigitsOp; readonly child: Node; readonly digits: number }
  | { readonly k: "math_fn"; readonly op: keyof typeof MATH_FN; readonly child: Node }
  | { readonly k: "math_fn2"; readonly op: keyof typeof MATH_FN2; readonly left: Node; readonly right: Node };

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
/** NOT, a test for null, the absolute value, or a float truncated toward zero. */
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
/** A string function of several strings, in order. */
export const stringFnN = (op: StringFnNName, args: readonly Node[]): Node => ({ k: "string_fn_n", op, args });
/** The `length` characters of `child` (-1: every one to the end) from the 1-based `start`, which counts from the end when negative. */
export const substring = (child: Node, start: number, length: number): Node => ({ k: "substring", child, start, length });
/** `child` rounded to `digits` decimal places: a tie away from zero (`round`) or to the even digit (`round_half_even`). */
export const roundDigits = (op: RoundDigitsOp, child: Node, digits: number): Node => ({ k: "round_digits", op, child, digits });
/** The square root of a Float64. */
export const sqrt = (child: Node): Node => ({ k: "math_fn", op: "sqrt", child });
/** `left` raised to `right`, both Float64. */
export const pow = (left: Node, right: Node): Node => ({ k: "math_fn2", op: "pow", left, right });

/** Whether two nodes, aggregates or plans are the same tree. */
export function same(a: unknown, b: unknown): boolean {
  // Not ===: a NaN literal is itself, and -0 is not 0.
  if (Object.is(a, b)) {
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

/** Whether `node` is known to give a boolean: a comparison, `and`, `or`, `not`, a null check, a test of a string, a boolean or null literal. */
export function isPredicate(node: Node): boolean {
  switch (node.k) {
    case "compare":
    case "bool":
    case "string_op":
      return true;
    case "regexp":
      return node.op === "full_match" || node.op === "like";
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
    case "math_fn2":
      return [...columnRefs(node.left), ...columnRefs(node.right)];
    case "string_fn_n":
      return node.args.flatMap(columnRefs);
    case "when":
      return [...node.cases.flatMap(([c, r]) => [...columnRefs(c), ...columnRefs(r)]), ...columnRefs(node.otherwise)];
    default:
      return columnRefs(node.child);
  }
}

// ---- fields --------------------------------------------------------------------

/** A `WireField`. */
export type Field = Message;

const NUMERIC = new Set<string>(Object.keys(DTYPE).filter((t) => t !== "invalid"));
/** The timestamp types. */
export const TIMESTAMPS = new Set(["timestamp", "timestamp_s", "timestamp_ms", "timestamp_us", "timestamp_ns"]);

/** The INT32 raw type id: every field's dictionary index type, the engine's default. */
const DICT_INDEX_INT32 = arrowId("int32");

const BOOL = arrowId("bool");
const INT32 = arrowId("int32");
/** The raw type id of an int64. */
export const INT64 = arrowId("int64");
/** The raw type id of a float64. */
export const FLOAT64 = arrowId("float64");
const STRING = arrowId("string");
/** The raw type id of a decimal128. */
export const DECIMAL128 = arrowId("decimal128");
/** The raw type id of a decimal256. */
export const DECIMAL256 = arrowId("decimal256");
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

/** A number field of a message as a bigint, 0 when unset. */
export const num = (v: unknown): bigint => (typeof v === "bigint" ? v : BigInt((v as number | undefined) ?? 0));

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

/** The raw type id of `f`. */
export function typeOf(f: Field): number {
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

/** The field `name` of `child`'s type and nullability. */
function named(name: string, child: Node, columns: Columns): Field {
  const f = fieldOf(child, columns);
  return field(name, typeOf(f), f.nullable as boolean);
}

/** A boolean: `not` nullable, a null check never; `abs` and `trunc` of their operand's type, named by the op. */
function unaryField(node: Extract<Node, { k: "unary" }>, columns: Columns): Field {
  if (node.op === "abs" || node.op === "trunc") {
    return named(node.op, node.child, columns);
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
    case "like":
      return field("regexp_like", BOOL, true);
    case "replace":
      return field("regexp_replace", STRING, true);
    case "extract":
      return field("regexp", STRING, true);
    case "substr":
      return field("regexp_substr", STRING, true);
    case "split_to_array": {
      const f = field("regexp_split", LIST, true);
      f.child_names = ["item"];
      f.child_type_ids = [STRING];
      f.child_nullables = [true];
      return f;
    }
  }
}

/** A truncation keeps its operand's field, named `date_trunc`; a part is an int64. */
function extractField(node: Extract<Node, { k: "extract" }>, columns: Columns): Field {
  if (!node.unit.startsWith("trunc_")) {
    return field("extract", INT64, true);
  }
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
    case "string_fn_n":
      return field("string_fn_n", STRING, true);
    case "substring":
      return field("substring", STRING, true);
    case "round_digits":
      return named("round", node.child, columns);
    case "math_fn":
    case "math_fn2":
      return field("math_fn", FLOAT64, true);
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
 * int64's range; a float a float64; a date its days and a time its
 * microseconds since the epoch; a NULL of no type an int64 NULL, or with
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
  } else if ("days" in value) {
    s.kind = SCALAR_KIND.date32;
    s.date32_val = value.days;
  } else if ("micros" in value) {
    s.kind = SCALAR_KIND.timestamp;
    s.ts_micros = value.micros;
  } else {
    s.dtype_code = DTYPE.float64;
    s.float_val = value.float;
  }
  return s;
}

/** The Arrow type of each kind of literal that has one of its own. */
const LITERAL_TYPES = new Map<unknown, number>([
  [SCALAR_KIND.string, STRING],
  [SCALAR_KIND.date32, arrowId("date32")],
  [SCALAR_KIND.timestamp, arrowId("timestamp_us")],
]);

/** The field the engine types a literal with: named `literal`, never nullable, typed by its kind, else by its DType (a NULL by the type it stands for). */
function literalField(s: Message): Field {
  const own = LITERAL_TYPES.get(s.kind);
  if (own !== undefined) {
    return field("literal", own, false);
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
    case "string_fn_n":
      return { string_fn_n: { op: STRING_FN_N[node.op], args: node.args.map((a) => encodeNode(a, columns)) } };
    case "substring":
      return { substring: { child: encodeNode(node.child, columns), start: node.start, length: node.length } };
    case "round_digits":
      return { round_digits: { op: ROUND_DIGITS[node.op], child: encodeNode(node.child, columns), digits: node.digits } };
    case "math_fn":
      return { math_fn: { op: MATH_FN[node.op], child: encodeNode(node.child, columns) } };
    case "math_fn2":
      return { math_fn2: { op: MATH_FN2[node.op], left: encodeNode(node.left, columns), right: encodeNode(node.right, columns) } };
  }
}

/** `node` as a `WireExpr` over the input columns `fields`; RangeError (unknownColumn) for a column they lack. */
export function encodeExpr(node: Node, fields: readonly Field[]): Message {
  const columns = columnsByName(fields);
  checkColumns(node, columns);
  return encodeNode(node, columns);
}

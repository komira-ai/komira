// Expr, the expression of a lazy frame in the shape of nodejs-polars, and
// `col` and `lit`, which make one.
//
// An Expr names columns but no frame, as a polars expression does. It holds
// how to lower itself to a node of the plan tree (plan_tree.ts) against the
// columns of the frame a verb gives it, its output name and whether it holds
// an aggregate. The lowering is komira's polars-shaped Python frame's
// (python/komira/pl/_expr.py, _types.py and _scope.py), rule for rule, so a
// program written in either language is the same plan; nothing here builds or
// reads SQL text.
//
// The output name is polars': an alias, else the name of the leftmost column
// of the expression, `literal` for a literal. The types are polars' where the
// engine can give them: an Int32 or Float32 operand is computed as Int64 or
// Float64 and the result cast back where polars' type is Int32 or Float32; a
// count is an Int64 (polars: UInt32); the sum of no values is 0.
//
// As in nodejs-polars, the argument of an operator is an Expr, a string,
// which names a column, or any other value, which is a literal: a number that
// is a safe integer is an integer literal (an Int32 when it is a column of its
// own, else the type of the column beside it), any other number a Float64.

import { castTarget, type DataType } from "./datatypes.ts";
import { UnsupportedOperation } from "./errors.ts";
import {
  aggField,
  arith,
  arrowTypeOf,
  boolOp,
  cast,
  col as colNode,
  compare,
  isPredicate,
  litNode,
  unary,
  unknownColumn,
  when,
  type Agg,
  type ArithOp,
  type CastTarget,
  type CompareOp,
  type Field,
  type LitValue,
  type Node,
} from "./plan_tree.ts";

// ---- the types the lowering reads (python/komira/pl/_types.py) ---------------------

const DYN_INT = "dyn_int";
const DYN_FLOAT = "dyn_float";
const NULL = "null";
const NUM4 = new Set(["int32", "int64", "float32", "float64"]);
const NUMBERS = new Set([...NUM4, DYN_INT, DYN_FLOAT]);
const SMALL_INTEGERS = new Set(["int8", "int16", "uint8", "uint16", "uint32"]);
const STRINGS = new Set(["string", "large_string", "utf8_view"]);

const INT32_MIN = -(2n ** 31n);
const INT32_END = 2n ** 31n;

/**
 * The scope an expression is lowered in: the columns of one frame, and what
 * the verb gathers. A row scope reads columns and refuses an aggregate; an
 * aggregate scope (a `select` of aggregates) gathers each aggregate under a
 * name of its own; a grouped scope (`groupBy().agg()`) does too and refuses a
 * column outside an aggregate.
 */
export class Scope {
  readonly #fields: readonly Field[];
  readonly #columns: readonly string[];
  readonly #verb: string;
  readonly #aggregates: [string, Agg][] | null;
  readonly #grouped: boolean;
  readonly #taken: Set<string>;

  constructor(fields: readonly Field[], verb: string, mode: "row" | "aggregates" | "grouped" = "row") {
    this.#fields = fields;
    this.#columns = fields.map((f) => f.name as string);
    this.#verb = verb;
    this.#aggregates = mode === "row" ? null : [];
    this.#grouped = mode === "grouped";
    this.#taken = new Set(this.#columns);
  }

  /** The aggregates gathered so far, each under its own name. */
  get aggregates(): readonly (readonly [string, Agg])[] {
    return this.#aggregates ?? [];
  }

  /** Keeps the names of gathered aggregates apart from `names` too. */
  reserve(names: Iterable<string>): void {
    for (const n of names) {
      this.#taken.add(n);
    }
  }

  /** A scope over the same columns that gathers nothing: an aggregate's argument's. */
  row(): Scope {
    return new Scope(this.#fields, this.#verb);
  }

  /** A reference to the column `name`; Broadcast in an aggregate scope, refused in a grouped one. */
  column(name: string): Node {
    if (!this.#columns.includes(name)) {
      throw unknownColumn(name, this.#columns);
    }
    if (this.#grouped) {
      throw new UnsupportedOperation(
        `${this.#verb}: the column '${name}' is not aggregated, and polars would give a list of each group's values, ` +
          `which is not supported; aggregate it, for example with col(${JSON.stringify(name)}).max()`,
      );
    }
    if (this.#aggregates !== null) {
      throw new Broadcast();
    }
    return colNode(name);
  }

  /** The name of the Arrow type the engine derives for `node` (over the gathered aggregates in a scope that gathers them). */
  arrowType(node: Node): string {
    const fields = this.#aggregates === null ? this.#fields : this.#aggregates.map(([slot, agg]) => aggField(slot, agg, this.#fields));
    return arrowTypeOf(node, fields);
  }

  /** `node` as a predicate: a boolean value is compared with true; another type is a TypeError naming `what`. */
  predicate(node: Node, what: string): Node {
    if (isPredicate(node)) {
      return node;
    }
    const found = this.arrowType(node);
    if (found === "bool") {
      return compare("eq", node, litNode(true));
    }
    throw new TypeError(`${what} needs a boolean expression, and this one is of type ${found}`);
  }

  /** A reference to the aggregate `agg` of an expression named `name`: gathered under a slot of its own, or refused in a row scope. */
  aggregate(agg: Agg, name: string): Node {
    if (this.#aggregates === null) {
      throw new UnsupportedOperation(
        `${this.#verb}: the aggregate of '${name}' is a value of the whole frame beside each row (a window), ` +
          "which is not supported yet; aggregate in groupBy().agg(...) or in a select of aggregates only",
      );
    }
    let slot = `__komira_agg_${this.#aggregates.length}`;
    while (this.#taken.has(slot)) {
      slot = "_" + slot;
    }
    this.#taken.add(slot);
    this.#aggregates.push([slot, agg]);
    return colNode(slot);
  }
}

/** Thrown in an aggregate scope when an expression reads a column outside an aggregate: the select is a broadcast. */
export class Broadcast extends Error {}

/** The type of `node` as the lowering reads it: a dynamic literal, a null, or the Arrow type the engine derives. */
function kind(node: Node, scope: Scope): string {
  if (node.k === "lit") {
    const v = node.value;
    if (v === null) {
      return NULL;
    }
    if (typeof v === "boolean") {
      return "bool";
    }
    if (typeof v === "bigint") {
      return v >= INT32_MIN && v < INT32_END ? DYN_INT : "int64";
    }
    if (typeof v === "object") {
      return DYN_FLOAT;
    }
  }
  return scope.arrowType(node);
}

/** (work type, polars' result type) of two numbers of the types `kinds`. */
function numericTypes(kinds: readonly string[]): [string, string] {
  const columns = kinds.filter((k) => NUM4.has(k));
  let final: string;
  if (columns.includes("float64")) {
    final = "float64";
  } else if (columns.includes("float32")) {
    final = columns.includes("int32") || columns.includes("int64") ? "float64" : "float32";
  } else if (kinds.includes(DYN_FLOAT)) {
    final = "float64";
  } else if (columns.includes("int64")) {
    final = "int64";
  } else {
    final = "int32";
  }
  return [final.startsWith("float") ? "float64" : "int64", final];
}

/** `node`, of type `k`, as a value of the work type `work` (int64 or float64). */
function toWork(node: Node, k: string, work: string): Node {
  if (k === DYN_INT && work === "float64") {
    return litNode({ float: Number((node as Extract<Node, { k: "lit" }>).value as bigint) });
  }
  // A literal is already of the work type the literal's own kind gives.
  return k === work || k === DYN_INT || k === DYN_FLOAT ? node : cast(node, work as CastTarget);
}

/** `node`, computed in `work`, as polars' type `final`. */
function finish(node: Node, work: string, final: string): Node {
  return work === final ? node : cast(node, final as CastTarget);
}

/** An Int32 or Float32 value as Int64 or Float64; any other node itself. */
function wide(node: Node, k: string): Node {
  if (k === "int32") {
    return cast(node, "int64");
  }
  if (k === "float32") {
    return cast(node, "float64");
  }
  return node;
}

function asFloat64(node: Node, k: string): Node {
  return toWork(node, k, "float64");
}

/** (kind of a, kind of b, polars' type) of an arithmetic operator over two numbers; UnsupportedOperation otherwise. */
function numbers(a: Node, b: Node, scope: Scope, verb: string): [string, string, string] {
  const ka = kind(a, scope);
  const kb = kind(b, scope);
  for (const k of [ka, kb]) {
    if (!NUMBERS.has(k)) {
      throw new UnsupportedOperation(`${verb} needs numbers (int32, int64, float32, float64), and an operand is of type ${k}`);
    }
  }
  return [ka, kb, numericTypes([ka, kb])[1]];
}

/** `a <op> b` computed as Int64 (an Int32 answer) or Float64 (a Float32 one), cast to `final`. */
function narrowArith(op: ArithOp, a: Node, ka: string, b: Node, kb: string, final: string): Node {
  if (final === "int32") {
    return cast(arith(op, toWork(a, ka, "int64"), toWork(b, kb, "int64")), "int32");
  }
  return cast(arith(op, asFloat64(a, ka), asFloat64(b, kb)), final as CastTarget);
}

type Build = (a: Node, b: Node, scope: Scope) => Node;

/** `+`, `-` and `*`: an Int32 or Float32 operand computed wide, cast back where polars' type is narrow. */
function plain(op: "add" | "sub" | "mul", verb: string): Build {
  return (a, b, scope) => {
    const ka = kind(a, scope);
    const kb = kind(b, scope);
    if (ka === "string" || kb === "string") {
      throw new UnsupportedOperation(`${verb} of a string is not supported yet; the operands must be numbers`);
    }
    if (NUMBERS.has(ka) && NUMBERS.has(kb) && [ka, kb].some((k) => k === "int32" || k === "float32")) {
      const final = numericTypes([ka, kb])[1];
      if (final === "int32" || final === "float32") {
        return narrowArith(op, a, ka, b, kb, final);
      }
      return arith(op, wide(a, ka), wide(b, kb));
    }
    return arith(op, a, b);
  };
}

/** `div`, as nodejs-polars divides: true division over floats, the quotient truncated toward zero over integers. */
function divide(a: Node, b: Node, scope: Scope): Node {
  const [ka, kb, final] = numbers(a, b, scope, "div");
  if (final === "float32") {
    return narrowArith("div", a, ka, b, kb, final);
  }
  if (final === "float64") {
    return arith("div", asFloat64(a, ka), asFloat64(b, kb));
  }
  return finish(arith("div", toWork(a, ka, "int64"), toWork(b, kb, "int64")), "int64", final);
}

/** The predicate that the remainder `r` of a division by `b` is not 0 and has the other sign from `b`; null when it never holds. */
function signDiffers(r: Node, b: Node, zero: Node): Node | null {
  if (b.k === "lit") {
    const v = b.value as bigint | { float: number };
    const n = typeof v === "bigint" ? Number(v) : v.float;
    // A divisor of 0 or NaN leaves no remainder to correct.
    if (!(n > 0 || n < 0)) {
      return null;
    }
    return compare(n > 0 ? "lt" : "gt", r, zero);
  }
  return boolOp(
    "or",
    boolOp("and", compare("lt", r, zero), compare("gt", b, zero)),
    boolOp("and", compare("gt", r, zero), compare("lt", b, zero)),
  );
}

/** `rem`, the remainder with the sign of the divisor, as polars and Python give it: the truncating remainder plus `b` where their signs differ. */
function modulo(a: Node, b: Node, scope: Scope): Node {
  const [ka, kb, final] = numbers(a, b, scope, "rem");
  const work = final.startsWith("float") ? "float64" : "int64";
  const aw = work === "float64" ? asFloat64(a, ka) : toWork(a, ka, work);
  const bw = work === "float64" ? asFloat64(b, kb) : toWork(b, kb, work);
  const r = arith("mod", aw, bw);
  // A literal divisor's sign is read against the literal 0 (python/komira/pl/_expr.py).
  const differs = signDiffers(r, bw, litNode(0n));
  const out = differs === null ? r : arith("add", r, when([[differs, bw]], work === "float64" ? litNode({ float: 0 }) : litNode(0n)));
  return finish(out, work, final);
}

function comparison(op: CompareOp): Build {
  return (a, b, scope) => compare(op, wide(a, kind(a, scope)), wide(b, kind(b, scope)));
}

function logical(op: "and" | "or"): Build {
  return (a, b, scope) => boolOp(op, scope.predicate(a, op), scope.predicate(b, op));
}

/** A boolean value as a predicate: itself when it is one, else compared with true. */
function isTrue(node: Node): Node {
  return isPredicate(node) ? node : compare("eq", node, litNode(true));
}

/**
 * `node` cast to `target` where the engine runs that cast
 * (python/komira/pl/_expr.py, `_checked_cast`): a value of the type itself
 * as it is; between int32, int64, float32 and float64, a float to an integer
 * truncated toward zero first, as polars casts it; a narrower integer to one
 * of those; and one of those to a string. Reading a number from text, and
 * every other cast, is refused.
 */
function checkedCast(node: Node, scope: Scope, target: CastTarget, tryCast: boolean): Node {
  const source = scope.arrowType(node);
  if (source === target || (STRINGS.has(source) && target === "string")) {
    return node;
  }
  if (NUM4.has(source) && NUM4.has(target)) {
    const truncated = source.startsWith("float") && target.startsWith("int") ? unary("trunc", node) : node;
    return cast(truncated, target, tryCast);
  }
  if (SMALL_INTEGERS.has(source) && NUM4.has(target) && !(source === "uint32" && target === "int32")) {
    return cast(node, target, tryCast);
  }
  if (NUM4.has(source) && target === "string") {
    return cast(node, target, tryCast);
  }
  throw new UnsupportedOperation(`cast: a cast from ${source} to ${target} is not supported yet`);
}

// ---- the sums and statistics (python/komira/pl/_expr.py) ---------------------------

/** The sum of each input type: [the type it is summed as, or null for itself; polars' type]. */
const SUMS: Record<string, [CastTarget | null, string]> = {
  bool: [null, "int64"],
  int8: [null, "int64"],
  int16: [null, "int64"],
  int32: ["int64", "int32"],
  int64: [null, "int64"],
  uint8: ["int64", "int64"],
  uint16: ["int64", "int64"],
  uint32: ["int64", "int64"],
  float32: ["float64", "float32"],
  float64: [null, "float64"],
};

const STATISTICS = { mean: "mean", median: "median", std: "stddev_samp", var: "var_samp" } as const;

type Finish = (ref: Node) => Node;
const keep: Finish = (ref) => ref;

// ---- Expr --------------------------------------------------------------------

type Lower = (scope: Scope) => Node;

/** What an Expr's lowering needs of it, for the verbs of frame.ts. */
export interface ExprParts {
  readonly lower: Lower;
  readonly name: string;
  readonly hasAgg: boolean;
}

let partsOf: (e: Expr) => ExprParts;
let makeExpr: (lower: Lower, name: string, hasAgg: boolean) => Expr;

/** A literal value an operator or `lit` takes. */
export type LiteralValue = null | boolean | number | bigint | string;

/**
 * An expression of a lazy frame, in the shape of nodejs-polars: a column, a
 * literal, an operator over expressions, or an aggregate. Made by `col`, `lit`
 * and the methods of an Expr, and lowered by the LazyDataFrame verb it is
 * given to, against that frame's columns: a column the frame lacks, or an
 * operand of a type the operator does not take, rejects the frame's
 * `collect()`.
 *
 * The argument of an operator is an Expr, a string (a column's name, as in
 * nodejs-polars), or a literal: null, a boolean, a number or a bigint; a
 * string literal is written `lit("text")`.
 */
export class Expr {
  readonly #lower: Lower;
  readonly #name: string;
  readonly #hasAgg: boolean;

  static {
    partsOf = (e) => ({ lower: e.#lower, name: e.#name, hasAgg: e.#hasAgg });
    makeExpr = (lower, name, hasAgg) => new Expr(lower, name, hasAgg);
  }

  private constructor(lower: Lower, name: string, hasAgg: boolean) {
    this.#lower = lower;
    this.#name = name;
    this.#hasAgg = hasAgg;
  }

  /** `Expr('<output name>')`. */
  toString(): string {
    return `Expr(${JSON.stringify(this.#name)})`;
  }

  #binary(other: unknown, build: Build): Expr {
    const right = operand(other);
    const a = this.#lower;
    const b = right.#lower;
    return new Expr((s) => build(a(s), b(s), s), this.#name, this.#hasAgg || right.#hasAgg);
  }

  #unary(build: (a: Node, s: Scope) => Node): Expr {
    const a = this.#lower;
    return new Expr((s) => build(a(s), s), this.#name, this.#hasAgg);
  }

  // ---- comparisons ----

  /** Whether the value equals `other`; null where either is null. */
  eq(other: unknown): Expr {
    return this.#binary(other, comparison("eq"));
  }
  /** The same as `eq`. */
  equals(other: unknown): Expr {
    return this.eq(other);
  }
  /** Whether the value differs from `other`; null where either is null. */
  neq(other: unknown): Expr {
    return this.#binary(other, comparison("ne"));
  }
  /** The same as `neq`. */
  notEquals(other: unknown): Expr {
    return this.neq(other);
  }
  /** Whether the value is greater than `other`. */
  gt(other: unknown): Expr {
    return this.#binary(other, comparison("gt"));
  }
  /** The same as `gt`. */
  greaterThan(other: unknown): Expr {
    return this.gt(other);
  }
  /** Whether the value is greater than or equal to `other`. */
  gtEq(other: unknown): Expr {
    return this.#binary(other, comparison("ge"));
  }
  /** The same as `gtEq`. */
  greaterThanEquals(other: unknown): Expr {
    return this.gtEq(other);
  }
  /** Whether the value is less than `other`. */
  lt(other: unknown): Expr {
    return this.#binary(other, comparison("lt"));
  }
  /** The same as `lt`. */
  lessThan(other: unknown): Expr {
    return this.lt(other);
  }
  /** Whether the value is less than or equal to `other`. */
  ltEq(other: unknown): Expr {
    return this.#binary(other, comparison("le"));
  }
  /** The same as `ltEq`. */
  lessThanEquals(other: unknown): Expr {
    return this.ltEq(other);
  }

  // ---- arithmetic ----

  /** The sum of the value and `other`, numbers only. */
  add(other: unknown): Expr {
    return this.#binary(other, plain("add", "add"));
  }
  /** The same as `add`. */
  plus(other: unknown): Expr {
    return this.add(other);
  }
  /** The value less `other`. */
  sub(other: unknown): Expr {
    return this.#binary(other, plain("sub", "sub"));
  }
  /** The same as `sub`. */
  minus(other: unknown): Expr {
    return this.sub(other);
  }
  /** The product of the value and `other`. */
  mul(other: unknown): Expr {
    return this.#binary(other, plain("mul", "mul"));
  }
  /** The same as `mul`. */
  multiplyBy(other: unknown): Expr {
    return this.mul(other);
  }
  /**
   * The value divided by `other`, as nodejs-polars divides: true division
   * when either is a float, and over two integers the quotient truncated
   * toward zero, an integer.
   */
  div(other: unknown): Expr {
    return this.#binary(other, divide);
  }
  /** The same as `div`. */
  divideBy(other: unknown): Expr {
    return this.div(other);
  }
  /** The remainder of the value divided by `other`, with the sign of `other`, as polars gives it. */
  rem(other: unknown): Expr {
    return this.#binary(other, modulo);
  }
  /** The same as `rem`. */
  modulo(other: unknown): Expr {
    return this.rem(other);
  }

  // ---- booleans ----

  /** Whether both the value and `other` are true; a boolean column is a predicate of its own. */
  and(other: unknown): Expr {
    return this.#binary(other, logical("and"));
  }
  /** Whether the value or `other` is true. */
  or(other: unknown): Expr {
    return this.#binary(other, logical("or"));
  }
  /** The negation of a boolean value. */
  not(): Expr {
    return this.#unary((a, s) => unary("not", s.predicate(a, "not")));
  }

  // ---- missing values ----

  /** Whether the value is null. A NaN is not null. */
  isNull(): Expr {
    return this.#unary((a) => unary("is_null", a));
  }
  /** Whether the value is not null. */
  isNotNull(): Expr {
    return this.#unary((a) => unary("is_not_null", a));
  }

  // ---- names ----

  /** The same expression under the output name `name`, a non-empty string. */
  alias(name: string): Expr {
    if (typeof name !== "string") {
      throw new TypeError("alias: the name must be a string");
    }
    if (name === "") {
      throw new RangeError("alias: the name must not be empty");
    }
    return new Expr(this.#lower, name, this.#hasAgg);
  }
  /** The same as `alias`. */
  as(name: string): Expr {
    return this.alias(name);
  }

  // ---- types ----

  /**
   * The value as the type `dtype`, a DataType. As in nodejs-polars, `strict`
   * is false unless given: a value that does not convert is then null; with
   * `strict` true it fails the query. A float becomes an integer truncated
   * toward zero, as in polars. The casts are among Int32, Int64, Float32 and
   * Float64, from a narrower integer to one of those, and from one of those
   * to Utf8; a cast to the value's own type changes nothing. Any other cast,
   * reading a number from text among them, rejects `collect()` with an
   * UnsupportedOperation.
   */
  cast(dtype: DataType, strict?: boolean): Expr {
    const target = castTarget(dtype, "cast");
    if (strict !== undefined && typeof strict !== "boolean") {
      throw new TypeError("cast: strict must be a boolean");
    }
    const tryCast = strict !== true;
    return this.#unary((a, s) => checkedCast(a, s, target, tryCast));
  }

  // ---- aggregates ----

  #noAgg(verb: string): void {
    if (this.#hasAgg) {
      throw new UnsupportedOperation(`${verb}: '${this.#name}' is already an aggregate; an aggregate of an aggregate is not supported`);
    }
  }

  #aggregate(verb: string, build: (arg: Node, found: string) => [Agg, Finish]): Expr {
    this.#noAgg(verb);
    const inner = this.#lower;
    const name = this.#name;
    return new Expr(
      (scope) => {
        const row = scope.row();
        const arg = inner(row);
        const [agg, done] = build(arg, row.arrowType(arg));
        return done(scope.aggregate(agg, name));
      },
      name,
      true,
    );
  }

  /** The sum, 0 over no values, in polars' type for the input's (Int64 where polars gives UInt32); a boolean sums its trues. */
  sum(): Expr {
    return this.#aggregate("sum", (arg, found) => {
      const plan = SUMS[found];
      if (plan === undefined) {
        throw new UnsupportedOperation(`sum of a column of type ${found} is not supported yet`);
      }
      const [widen, final] = plan;
      const work = final.startsWith("float") ? "float64" : "int64";
      const summed = found === "bool" ? when([[isTrue(arg), litNode(1n)]], litNode(0n)) : widen === null ? arg : cast(arg, widen);
      const done: Finish = (ref) => {
        const zero = work === "float64" ? litNode({ float: 0 }) : litNode(0n);
        return finish(when([[unary("is_null", ref), zero]], ref), work, final);
      };
      return [{ func: "sum", args: [summed] }, done];
    });
  }

  #pick(func: "min" | "max"): Expr {
    return this.#aggregate(func, (arg, found) => {
      if (found === "int32" || found === "float32") {
        return [{ func, args: [wide(arg, found)] }, (ref) => cast(ref, found)];
      }
      return [{ func, args: [arg] }, keep];
    });
  }

  /** The smallest value; null over no values. */
  min(): Expr {
    return this.#pick("min");
  }
  /** The largest value; null over no values. */
  max(): Expr {
    return this.#pick("max");
  }
  /** The number of values that are not null, an Int64 (polars: UInt32). */
  count(): Expr {
    return this.#aggregate("count", (arg) => [{ func: "count", args: [arg] }, keep]);
  }
  /** The number of distinct values, a null counted as one, an Int64 (polars: UInt32). */
  nUnique(): Expr {
    this.#noAgg("nUnique");
    const inner = this.#lower;
    const name = this.#name;
    return new Expr(
      (scope) => {
        const arg = inner(scope.row());
        // The nulls are the rows less the values: three aggregates the engine's sinks serve.
        const distinct = scope.aggregate({ func: "count_distinct", args: [arg] }, name);
        const rows = scope.aggregate({ func: "count", args: [] }, name);
        const values = scope.aggregate({ func: "count", args: [arg] }, name);
        return arith("add", distinct, when([[compare("gt", rows, values), litNode(1n)]], litNode(0n)));
      },
      name,
      true,
    );
  }

  #statistic(verb: keyof typeof STATISTICS): Expr {
    return this.#aggregate(verb, (arg, found) => [
      { func: STATISTICS[verb], args: [wide(arg, found)] },
      found === "float32" ? (ref) => cast(ref, "float32") : keep,
    ]);
  }

  /** The mean; null over no values. */
  mean(): Expr {
    return this.#statistic("mean");
  }
  /** The median; null over no values. */
  median(): Expr {
    return this.#statistic("median");
  }
  /** The sample standard deviation (one degree of freedom). */
  std(): Expr {
    return this.#statistic("std");
  }
  /** The sample variance (one degree of freedom). */
  var(): Expr {
    return this.#statistic("var");
  }
}

/** What an Expr's lowering needs of it. */
export function exprParts(e: Expr): ExprParts {
  return partsOf(e);
}

/** The literal value of `value`: TypeError for a value no literal holds. */
function literalOf(value: unknown): LitValue {
  if (value === null || typeof value === "boolean" || typeof value === "string" || typeof value === "bigint") {
    return value;
  }
  if (typeof value === "number") {
    // An integer JavaScript holds exactly is an integer literal; any other number, a float.
    return Number.isSafeInteger(value) && !Object.is(value, -0) ? BigInt(value) : { float: value };
  }
  throw new TypeError(
    `a literal must be null, a boolean, a number, a bigint or a string, not ${value === undefined ? "undefined" : typeof value}`,
  );
}

/** An operator's argument as an Expr: an Expr itself, a string a column, anything else a literal. */
function operand(value: unknown): Expr {
  if (value instanceof Expr) {
    return value;
  }
  if (typeof value === "string") {
    return col(value);
  }
  return lit(value as LiteralValue);
}

/**
 * The column `name` of the frame the expression is given to. One name: a
 * wildcard or a pattern is not supported yet.
 */
export function col(name: string): Expr {
  if (typeof name !== "string") {
    throw new TypeError("col takes one column name, a string; name each column with its own col()");
  }
  if (name === "*" || (name.startsWith("^") && name.endsWith("$"))) {
    throw new UnsupportedOperation(
      `col(${JSON.stringify(name)}) selects columns by pattern, which is not supported yet; name each column with its own col()`,
    );
  }
  return makeExpr((s) => s.column(name), name, false);
}

/**
 * The constant `value`, named `literal`: null, a boolean, a string, a bigint
 * (an integer), or a number, an integer when it is a safe integer (an Int32
 * when it is a column of its own, else the type of the column beside it) and
 * a Float64 otherwise. An Expr is returned as it is.
 */
export function lit(value: LiteralValue | Expr): Expr {
  if (value instanceof Expr) {
    return value;
  }
  const constant = litNode(literalOf(value));
  return makeExpr(() => constant, "literal", false);
}

/** The number of rows of a group, an Int64 named `len`: what LazyGroupBy.len aggregates. */
export function lenExpr(): Expr {
  return makeExpr((s) => s.aggregate({ func: "count", args: [] }, "len"), "len", true);
}

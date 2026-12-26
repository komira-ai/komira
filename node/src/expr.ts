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
import { dateNamespace, temporalArith, type ExprDateTimeNameSpace } from "./dates.ts";
import { UnsupportedOperation } from "./errors.ts";
import { optionsOf } from "./options.ts";
import {
  arith,
  boolOp,
  cast,
  compare,
  litNode,
  unary,
  when,
  type Agg,
  type ArithOp,
  type CastTarget,
  type CompareOp,
  type LitValue,
  type Node,
} from "./plan_tree.ts";
import {
  NUM4,
  NUMBERS,
  SMALL_INTEGERS,
  STRINGS,
  SUMS,
  finish,
  isTrue,
  kind,
  numericTypes,
  toWork,
  wide,
  type Scope,
} from "./scope.ts";
import { stringNamespace, type ExprStringNameSpace } from "./text.ts";
import {
  RANK_METHODS,
  cumulative,
  diff,
  fill,
  interpolate,
  over,
  rank,
  rolling,
  shift,
  type OverOrder,
  type Parts,
  type Rolling,
  type Running,
} from "./window.ts";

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
    const temporal = temporalArith(op, a, b, scope);
    if (temporal !== null) {
      return temporal;
    }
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

const STATISTICS = { mean: "mean", median: "median", std: "stddev_samp", var: "var_samp" } as const;

type Finish = (ref: Node) => Node;
const keep: Finish = (ref) => ref;

// ---- Expr --------------------------------------------------------------------

type Lower = (scope: Scope) => Node;

/** What an Expr's lowering needs of it, for the verbs of frame.ts. */
export type ExprParts = Parts;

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

  // ---- windows (window.ts) ----

  #parts(): Parts {
    return { lower: this.#lower, name: this.#name, hasAgg: this.#hasAgg };
  }

  static #of(parts: Parts): Expr {
    return new Expr(parts.lower, parts.name, parts.hasAgg);
  }

  /**
   * This expression computed per partition of the columns `partitionBy`
   * (names or `col(name)`): an aggregate is broadcast over its partition's
   * rows. Given as arguments, or as one options object whose `orderBy` (with
   * `descending` and `nullsLast`) is the order the running and rolling
   * windows inside read rows in. `mappingStrategy` other than
   * "group_to_rows" is refused.
   */
  over(...partitionBy: (string | Expr | readonly (string | Expr)[])[]): Expr;
  over(options: OverOptions): Expr;
  over(...args: unknown[]): Expr {
    const [first] = args;
    if (args.length === 1 && typeof first === "object" && first !== null && !Array.isArray(first) && !(first instanceof Expr)) {
      const o = optionsOf("the over options", first, ["descending", "mappingStrategy", "nullsLast", "orderBy", "partitionBy"]);
      const strategy = o["mappingStrategy"] ?? "group_to_rows";
      if (strategy !== "group_to_rows") {
        throw new UnsupportedOperation(
          `over: mappingStrategy ${JSON.stringify(strategy)} changes the number of rows or gives a list; only mappingStrategy 'group_to_rows' is supported`,
        );
      }
      const descending = flagOf("over", "descending", o["descending"]);
      const nullsLast = flagOf("over", "nullsLast", o["nullsLast"]);
      const keys = keysOf("over", o["partitionBy"] === undefined ? [] : [o["partitionBy"]]);
      const ordering = keysOf("over", o["orderBy"] === undefined ? [] : [o["orderBy"]]);
      const order: OverOrder | null = ordering.length === 0 ? null : { keys: ordering, descending, nullsLast };
      return Expr.#of(over(this.#parts(), keys, order));
    }
    return Expr.#of(over(this.#parts(), keysOf("over", args), null));
  }

  /**
   * The rank of each value among the frame's (or, inside `over`, its
   * partition's): "average" (the default), "min", "max" or "dense". A null
   * ranks null. An Int64 (polars: UInt32), a Float64 for "average".
   * "ordinal" and "random" are refused, as a plan has no row order.
   */
  rank(method?: RankMethod, descending?: boolean): Expr;
  rank(options: { readonly method?: RankMethod | undefined; readonly descending?: boolean | undefined; readonly seed?: number | undefined }): Expr;
  rank(...args: unknown[]): Expr {
    const [first, second] = args;
    let o: Record<string, unknown> = { method: first, descending: second };
    if (typeof first === "object" && first !== null) {
      o = optionsOf("the rank options", first, ["descending", "method", "seed"]);
    }
    const method = o["method"] ?? "average";
    if (!(RANK_METHODS as readonly unknown[]).includes(method)) {
      throw new RangeError(`rank: method must be one of ${RANK_METHODS.map((m) => `'${m}'`).join(", ")}, not ${JSON.stringify(method)}`);
    }
    if (o["seed"] !== undefined) {
      throw new UnsupportedOperation("rank: seed is for the method 'random', which is not supported");
    }
    return Expr.#of(rank(this.#parts(), method as RankMethod, flagOf("rank", "descending", o["descending"])));
  }

  #running(func: Running, reverse: unknown): Expr {
    const verb = `cum${func[0]?.toUpperCase() as string}${func.slice(1)}`;
    const r = typeof reverse === "object" && reverse !== null ? optionsOf(`the ${verb} options`, reverse, ["reverse"])["reverse"] : reverse;
    return Expr.#of(cumulative(this.#parts(), func, flagOf(verb, "reverse", r)));
  }

  /** The running sum in the frame's sorted order (or `over({ orderBy })`), null where the value is null; `reverse` reads the rows from the last. */
  cumSum(reverse?: boolean | { readonly reverse?: boolean | undefined }): Expr {
    return this.#running("sum", reverse);
  }
  /** The running count of values that are not null, an Int64 (polars: UInt32). */
  cumCount(reverse?: boolean | { readonly reverse?: boolean | undefined }): Expr {
    return this.#running("count", reverse);
  }
  /** The running minimum, null where the value is null. */
  cumMin(reverse?: boolean | { readonly reverse?: boolean | undefined }): Expr {
    return this.#running("min", reverse);
  }
  /** The running maximum, null where the value is null. */
  cumMax(reverse?: boolean | { readonly reverse?: boolean | undefined }): Expr {
    return this.#running("max", reverse);
  }

  #rolling(func: Rolling, args: readonly unknown[]): Expr {
    const verb = `rolling${func[0]?.toUpperCase() as string}${func.slice(1)}`;
    const [first] = args;
    let o: Record<string, unknown>;
    if (typeof first === "object" && first !== null) {
      o = optionsOf(`the ${verb} options`, first, ["center", "minPeriods", "minSamples", "weights", "windowSize"]);
    } else {
      o = { windowSize: first, weights: args[1], minPeriods: args[2], center: args[3] };
    }
    const size = countArg(verb, "windowSize", o["windowSize"]);
    const given = o["minSamples"] ?? o["minPeriods"];
    const least = given === undefined || given === null ? size : countArg(verb, "minPeriods", given);
    if (least > size) {
      throw new RangeError(`${verb}: minPeriods (${least}) must be at most windowSize (${size})`);
    }
    if (o["weights"] !== undefined && o["weights"] !== null) {
      throw new UnsupportedOperation(`${verb}: weights are not supported; a window frame has no weights`);
    }
    if (flagOf(verb, "center", o["center"])) {
      throw new UnsupportedOperation(`${verb}: center true is not supported; the window is the rows up to the current one`);
    }
    return Expr.#of(rolling(this.#parts(), func, size, least));
  }

  /**
   * The sum of the `windowSize` rows up to this one, in the frame's sorted
   * order (or `over({ orderBy })`); null where fewer than `minPeriods` of
   * them (`windowSize` when undefined) are not null. `weights` and `center`
   * are refused.
   */
  rollingSum(windowSize: number, weights?: null, minPeriods?: number, center?: boolean): Expr;
  rollingSum(options: RollingOptions): Expr;
  rollingSum(...args: unknown[]): Expr {
    return this.#rolling("sum", args);
  }
  /** The mean of the `windowSize` rows up to this one, as `rollingSum`. */
  rollingMean(windowSize: number, weights?: null, minPeriods?: number, center?: boolean): Expr;
  rollingMean(options: RollingOptions): Expr;
  rollingMean(...args: unknown[]): Expr {
    return this.#rolling("mean", args);
  }
  /** The minimum of the `windowSize` rows up to this one, as `rollingSum`. */
  rollingMin(windowSize: number, weights?: null, minPeriods?: number, center?: boolean): Expr;
  rollingMin(options: RollingOptions): Expr;
  rollingMin(...args: unknown[]): Expr {
    return this.#rolling("min", args);
  }
  /** The maximum of the `windowSize` rows up to this one, as `rollingSum`. */
  rollingMax(windowSize: number, weights?: null, minPeriods?: number, center?: boolean): Expr;
  rollingMax(options: RollingOptions): Expr;
  rollingMax(...args: unknown[]): Expr {
    return this.#rolling("max", args);
  }

  /**
   * The value `periods` rows (1 when undefined) before this one in the
   * frame's sorted order (or `over({ orderBy })`), `-periods` rows after it
   * when negative; null where there is no such row. It keeps the column's
   * type.
   */
  shift(periods?: number | { readonly periods?: number | undefined }): Expr {
    const n = typeof periods === "object" && periods !== null ? optionsOf("the shift options", periods, ["periods"])["periods"] : periods;
    return Expr.#of(shift(this.#parts(), rowsArg("shift", n ?? 1)));
  }

  /**
   * The value less its `shift(n)` (1 when undefined), in the column's type;
   * null where there is no such row (`nullBehavior` "ignore"). "drop"
   * changes the number of rows and is refused.
   */
  diff(n?: number, nullBehavior?: "ignore" | "drop"): Expr;
  diff(options: { readonly n?: number | undefined; readonly nullBehavior?: "ignore" | "drop" | undefined }): Expr;
  diff(...args: unknown[]): Expr {
    const [first, second] = args;
    const o = typeof first === "object" && first !== null ? optionsOf("the diff options", first, ["n", "nullBehavior"]) : { n: first, nullBehavior: second };
    const behavior = o["nullBehavior"] ?? "ignore";
    if (behavior === "drop") {
      throw new UnsupportedOperation(
        "diff: nullBehavior 'drop' leaves out the first rows, which changes the number of rows; only nullBehavior 'ignore' is supported",
      );
    }
    if (behavior !== "ignore") {
      throw new RangeError(`diff: nullBehavior must be 'ignore' or 'drop', not ${JSON.stringify(behavior)}`);
    }
    return Expr.#of(diff(this.#parts(), rowsArg("diff", o["n"] ?? 1)));
  }

  /** Each null replaced by the nearest value before it in the frame's sorted order (or `over({ orderBy })`); `limit` is refused. */
  forwardFill(limit?: number): Expr {
    if (limit !== undefined) {
      throw new UnsupportedOperation("forwardFill: a limit is not supported; every null is filled");
    }
    return Expr.#of(fill(this.#parts(), true));
  }

  /** Each null replaced by the nearest value after it, as `forwardFill`. */
  backwardFill(limit?: number): Expr {
    if (limit !== undefined) {
      throw new UnsupportedOperation("backwardFill: a limit is not supported; every null is filled");
    }
    return Expr.#of(fill(this.#parts(), false));
  }

  /** Each null between two values on the line between them by row position ("linear"); nulls before the first and after the last stay null. */
  interpolate(method: "linear" | "nearest" = "linear"): Expr {
    if (method === "nearest") {
      throw new UnsupportedOperation("interpolate: the method 'nearest' is not supported; only 'linear' is");
    }
    if (method !== "linear") {
      throw new RangeError(`interpolate: method must be 'linear' or 'nearest', not ${JSON.stringify(method)}`);
    }
    return Expr.#of(interpolate(this.#parts()));
  }

  // ---- namespaces ----

  /** The string functions of this expression (text.ts). */
  get str(): ExprStringNameSpace {
    return stringNamespace(this.#parts(), (lower, name, hasAgg) => new Expr(lower, name, hasAgg));
  }

  /** The temporal functions of this expression (dates.ts). */
  get dt(): ExprDateTimeNameSpace {
    return dateNamespace(this.#parts(), (lower, name, hasAgg) => new Expr(lower, name, hasAgg));
  }

  /** The same as `dt`: nodejs-polars' name of the temporal functions. */
  get date(): ExprDateTimeNameSpace {
    return this.dt;
  }
}

/** The rank methods polars has; "ordinal" and "random" are refused. */
export type RankMethod = "average" | "min" | "max" | "dense" | "ordinal" | "random";

/** The options of `over`, in the shape of nodejs-polars. */
export interface OverOptions {
  /** The partition columns: names or `col(name)`, one or an array. */
  readonly partitionBy?: string | Expr | readonly (string | Expr)[] | undefined;
  /** The order the running and rolling windows inside read rows in: columns, one or an array. */
  readonly orderBy?: string | Expr | readonly (string | Expr)[] | undefined;
  /** Whether `orderBy` sorts from the largest value; false when undefined. */
  readonly descending?: boolean | undefined;
  /** Whether the nulls of `orderBy` come last; false (nulls first) when undefined. */
  readonly nullsLast?: boolean | undefined;
  /** "group_to_rows": any other strategy is refused. */
  readonly mappingStrategy?: "group_to_rows" | "join" | "explode" | undefined;
}

/** The options of the rolling functions, in the shape of nodejs-polars. */
export interface RollingOptions {
  /** The number of rows each window reads, at least 1. */
  readonly windowSize: number;
  /** Refused: a window frame has no weights. */
  readonly weights?: null | undefined;
  /** The fewest rows that are not null a window needs, from 1 to `windowSize`; `windowSize` when undefined. */
  readonly minPeriods?: number | undefined;
  /** The same as `minPeriods`, polars' newer name. */
  readonly minSamples?: number | undefined;
  /** Refused: the window is the rows up to the current one. */
  readonly center?: boolean | undefined;
}

function flagOf(verb: string, what: string, value: unknown): boolean {
  if (value === undefined) {
    return false;
  }
  if (typeof value !== "boolean") {
    throw new TypeError(`${verb}: ${what} must be a boolean`);
  }
  return value;
}

/** A count of rows at least 1. */
function countArg(verb: string, what: string, value: unknown): number {
  if (typeof value !== "number" || !Number.isSafeInteger(value)) {
    throw new TypeError(`${verb}: ${what} must be a whole number`);
  }
  if (value < 1) {
    throw new RangeError(`${verb}: ${what} must be at least 1, not ${value}`);
  }
  return value;
}

/** A row distance, a whole number. */
function rowsArg(verb: string, value: unknown): number {
  if (typeof value !== "number" || !Number.isSafeInteger(value)) {
    throw new TypeError(`${verb}: n must be a whole number, the number of rows`);
  }
  return value;
}

/** The parts of the key columns `values` names: names and `col(name)`, in arrays or not. */
function keysOf(verb: string, values: readonly unknown[]): Parts[] {
  return values.flat().map((item) => {
    if (typeof item === "string") {
      return partsOf(col(item));
    }
    if (!(item instanceof Expr)) {
      throw new TypeError(`${verb} takes column names and col(...), not ${item === null ? "null" : typeof item}`);
    }
    return partsOf(item);
  });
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

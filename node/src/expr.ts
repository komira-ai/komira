// Expr, the expression of a lazy frame in the shape of nodejs-polars, and
// `col`, `lit` and `len`, which make one.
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

import { checkedCast } from "./casts.ts";
import { castTarget, type DataType } from "./datatypes.ts";
import { dateNamespace, type ExprDateTimeNameSpace } from "./dates.ts";
import { UnsupportedOperation } from "./errors.ts";
import { abs, isIn, pow, round, sqrt, type RoundMode } from "./functions.ts";
import { comparison, divide, logical, modulo, plain, type Build } from "./operators.ts";
import { optionsOf } from "./options.ts";
import { arith, cast, compare, litNode, unary, when, type Agg, type LitValue, type Node } from "./plan_tree.ts";
import { SUMS, caseOf, finish, isTrue, wide, type Scope } from "./scope.ts";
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

// ---- the sums and statistics (python/komira/pl/_expr.py) ---------------------------

const STATISTICS = { mean: "mean", median: "median", std: "stddev_samp", var: "var_samp" } as const;

type Finish = (ref: Node) => Node;
const keep: Finish = (ref) => ref;

// ---- Expr --------------------------------------------------------------------

type Lower = (scope: Scope) => Node;

/** What an Expr's lowering needs of it, for the verbs of frame.ts. */
export type ExprParts = Parts;

let partsOf: (e: Expr) => ExprParts;
let makeExpr: (parts: ExprParts) => Expr;

/** A literal value an operator or `lit` takes. */
export type LiteralValue = null | boolean | number | bigint | string | Date;

/**
 * An expression of a lazy frame, in the shape of nodejs-polars: a column, a
 * literal, an operator over expressions, or an aggregate. Made by `col`, `lit`
 * and the methods of an Expr, and lowered by the LazyDataFrame verb it is
 * given to, against that frame's columns: a column the frame lacks, or an
 * operand of a type the operator does not take, rejects the frame's
 * `collect()`.
 *
 * The argument of an operator is an Expr, a string (a column's name, as in
 * nodejs-polars), or a literal: null, a boolean, a number, a bigint or a
 * JavaScript Date; a string literal is written `lit("text")`.
 */
export class Expr {
  readonly #lower: Lower;
  readonly #name: string;
  readonly #hasAgg: boolean;

  static {
    partsOf = (e) => ({ lower: e.#lower, name: e.#name, hasAgg: e.#hasAgg });
    makeExpr = (parts) => Expr.#of(parts);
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

  /**
   * The value, or `value` where it is null, in the type polars gives the two
   * together: numbers, or strings. A string is a text, not a column, as in
   * nodejs-polars, but for the strategies "forward" and "backward", which
   * fill as `forwardFill` and `backwardFill` do; the other strategies ("mean",
   * "min", "max", "zero" and "one") and a `limit` are refused.
   */
  fillNull(value: LiteralValue | Expr, limit?: number): Expr {
    if (value === undefined || value === null) {
      throw new TypeError("fillNull needs a value or a strategy");
    }
    if (limit !== undefined) {
      throw new UnsupportedOperation("fillNull: a limit is not supported; every null is filled");
    }
    if (value === "forward" || value === "backward") {
      return Expr.#of(fill(this.#parts(), value === "forward"));
    }
    if (REFUSED_STRATEGIES.includes(value)) {
      throw new UnsupportedOperation(
        `fillNull: the strategy '${value as string}' is not supported; 'forward' and 'backward' are, or fill with a value`,
      );
    }
    return this.#binary(lit(value), (a, b, s) => caseOf([[unary("is_null", a), b]], a, s, "fillNull"));
  }

  /**
   * Whether the value equals one of `values`, an array of at most 64
   * literals; null where the value is null. A null among them equals nothing.
   * An empty array, or one of nulls only, gives false for every row. `nullsEquals` true and a list
   * column are refused.
   */
  isIn(values: readonly LiteralValue[], nullsEquals?: boolean): Expr {
    if (!Array.isArray(values)) {
      throw new UnsupportedOperation(`isIn takes an array of values, not ${typeof values}: a list column is not supported`);
    }
    if (flagOf("isIn", "nullsEquals", nullsEquals)) {
      throw new UnsupportedOperation("isIn: nullsEquals true is not supported: a null is in no list; add .or(expr.isNull()) to keep it");
    }
    return this.#unary(isIn(values.map(literalOf)));
  }

  // ---- math ----

  /** The absolute value of a number, in its type. */
  abs(): Expr {
    return this.#unary(abs);
  }

  /**
   * The number rounded to `decimals` decimal places, in its type: a tie goes
   * to the even digit ("halftoeven", the default) or away from zero
   * ("halfawayfromzero"). An integer is left as it is.
   */
  round(decimals: number, mode?: RoundMode): Expr;
  round(options: { readonly decimals: number; readonly mode?: RoundMode | undefined }): Expr;
  round(...args: unknown[]): Expr {
    const [first, second] = args;
    const o = typeof first === "object" && first !== null ? optionsOf("the round options", first, ["decimals", "mode"]) : { decimals: first, mode: second };
    return this.#unary(round(o["decimals"], o["mode"] ?? "halftoeven"));
  }

  /** The square root, a Float32 of a Float32, else a Float64: NaN of a negative number. */
  sqrt(): Expr {
    return this.#unary(sqrt);
  }

  /** The number raised to the number `exponent`, a Float32 of a Float32, else a Float64. */
  pow(exponent: number): Expr;
  pow(options: { readonly exponent: number }): Expr;
  pow(exponent: unknown): Expr {
    const o = typeof exponent === "object" && exponent !== null ? optionsOf("the pow options", exponent, ["exponent"])["exponent"] : exponent;
    return this.#unary(pow(o));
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
   * Float64, from a narrower integer to one of those, from one of those to
   * Utf8 and from a decimal to Float64; a cast to the value's own type changes
   * nothing. Utf8 is read as one of the four numbers as polars reads it: a
   * sign and digits as an integer, a decimal number, `inf`, `infinity` or
   * `nan` as a float, and no other text (no space, no `2.5` as an integer).
   * Any other cast rejects `collect()` with an UnsupportedOperation.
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

/** The strategies nodejs-polars' fillNull has that no plan is built for. */
const REFUSED_STRATEGIES: readonly unknown[] = ["mean", "min", "max", "zero", "one"];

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

/** An Expr of `parts`. */
export function exprOf(parts: ExprParts): Expr {
  return makeExpr(parts);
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
  if (value instanceof Date) {
    const millis = value.getTime();
    if (Number.isNaN(millis)) {
      throw new RangeError("a literal Date must hold a time, and this one is an Invalid Date");
    }
    return { micros: BigInt(millis) * 1_000n };
  }
  throw new TypeError(
    `a literal must be null, a boolean, a number, a bigint, a string or a Date, not ${value === undefined ? "undefined" : typeof value}`,
  );
}

/** An operator's argument as an Expr: an Expr itself, a string a column, anything else a literal. */
export function operand(value: unknown): Expr {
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
  return makeExpr({ lower: (s) => s.column(name), name, hasAgg: false });
}

/**
 * The constant `value`, named `literal`: null, a boolean, a string, a bigint
 * (an integer), or a number, an integer when it is a safe integer (an Int32
 * when it is a column of its own, else the type of the column beside it) and
 * a Float64 otherwise, or a JavaScript Date, a Datetime of microseconds with no
 * time zone that reads as the Date's UTC time. An Expr is returned as it is.
 * `date(year, month, day)` makes a Date literal.
 */
export function lit(value: LiteralValue | Expr): Expr {
  if (value instanceof Expr) {
    return value;
  }
  const constant = litNode(literalOf(value));
  return makeExpr({ lower: () => constant, name: "literal", hasAgg: false });
}

/** The number of rows, an Int64 (polars: UInt32) named `len`: of each group in `agg`, else of the frame. */
export function len(): Expr {
  return makeExpr({ lower: (s) => s.aggregate({ func: "count", args: [] }, "len"), name: "len", hasAgg: true });
}

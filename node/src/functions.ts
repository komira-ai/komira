// The functions of one value an Expr has beside its operators: membership in
// a list of literals (`isIn`) and the math functions `abs`, `round`, `sqrt`
// and `pow`, as nodes of the plan that komira's Python frames write
// (python/komira/_ops/_expr.py: an `or` of comparisons, `Unary`,
// `RoundDigits`, `MathFn` and `MathFn2`).
//
// The engine takes the square root and the power of a Float64, so any other
// number is made one first; a Float32's result is cast back to Float32,
// polars' type. Its square root of a negative number raises, where polars
// gives NaN, so a negative number is NaN before it.

import { UnsupportedOperation } from "./errors.ts";
import { asFloat64, comparison } from "./operators.ts";
import { boolOp, cast, compare, litNode, pow as powNode, roundDigits, sqrt as sqrtNode, unary, when, type LitValue, type Node } from "./plan_tree.ts";
import { DYN_INT, NUMBERS, kind, type Scope } from "./scope.ts";

type Unary = (a: Node, scope: Scope) => Node;

/** The most literals `isIn` takes, the Python frames' own limit. */
const MAX_VALUES = 64;

/** Whether the value equals one of `list`: an `or` of comparisons. */
export function isIn(list: readonly LitValue[]): Unary {
  if (list.length > MAX_VALUES) {
    throw new UnsupportedOperation(`isIn takes at most ${MAX_VALUES} values, and was given ${list.length}; join with a frame of the values instead`);
  }
  // SQL's IN is null when a null is in the list and nothing equals; polars' is false.
  const values = list.filter((v) => v !== null).map(litNode);
  const equals = comparison("eq");
  return (a, scope) => {
    const [first, ...rest] = values.map((v) => equals(a, v, scope));
    return first === undefined ? litNode(false) : rest.reduce((all, one) => boolOp("or", all, one), first);
  };
}

/** The type of a number, or the refusal naming the type of any other value. */
function needNumber(verb: string, node: Node, scope: Scope): string {
  const found = kind(node, scope);
  if (!NUMBERS.has(found)) {
    throw new UnsupportedOperation(`${verb} needs a number (int32, int64, float32, float64), and this one is of type ${found}; cast it to one first`);
  }
  return found;
}

/** The absolute value. */
export const abs: Unary = (a, scope) => {
  needNumber("abs", a, scope);
  return unary("abs", a);
};

/** Where `round` sends a tie: to the even digit, or away from zero. */
export type RoundMode = "halftoeven" | "halfawayfromzero";
const ROUNDINGS = { halftoeven: "round_half_even", halfawayfromzero: "round" } as const;

const INT32_MAX = 2 ** 31 - 1;

/** The whole number `value` from `low` to `high`, an argument of `verb`. */
export function wholeArg(verb: string, what: string, value: unknown, low: number, high: number): number {
  if (typeof value !== "number") {
    throw new TypeError(`${verb}: ${what} must be a number, not ${value === null ? "null" : typeof value}`);
  }
  if (!Number.isInteger(value) || value < low || value > high) {
    throw new RangeError(`${verb}: ${what} must be a whole number from ${low} to ${high}, not ${value}`);
  }
  return value;
}

/** The number rounded to `decimals` places by `mode`; an integer is round already. */
export function round(decimals: unknown, mode: unknown): Unary {
  const digits = wholeArg("round", "decimals", decimals, 0, INT32_MAX);
  if (mode !== "halftoeven" && mode !== "halfawayfromzero") {
    throw new RangeError(`round: mode must be 'halftoeven' or 'halfawayfromzero', not ${JSON.stringify(mode)}`);
  }
  const op = ROUNDINGS[mode];
  return (a, scope) => {
    const found = needNumber("round", a, scope);
    return found === DYN_INT || found.startsWith("int") ? a : roundDigits(op, a, digits);
  };
}

/** `build` of the number as a Float64, a Float32's result cast back. */
function floating(verb: string, a: Node, scope: Scope, build: (x: Node) => Node): Node {
  const found = needNumber(verb, a, scope);
  const out = build(asFloat64(a, found));
  return found === "float32" ? cast(out, "float32") : out;
}

/** The square root, NaN of a negative number. */
export const sqrt: Unary = (a, scope) =>
  floating("sqrt", a, scope, (x) => sqrtNode(when([[compare("lt", x, litNode({ float: 0 })), litNode({ float: NaN })]], x)));

/** The number raised to the number `exponent`. */
export function pow(exponent: unknown): Unary {
  if (typeof exponent !== "number") {
    throw new TypeError(`pow: exponent must be a number, not ${exponent === null ? "null" : typeof exponent}`);
  }
  return (a, scope) => floating("pow", a, scope, (x) => powNode(x, litNode({ float: exponent })));
}

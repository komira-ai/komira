// The casts of an Expr, as komira's polars-shaped Python frame builds them
// (python/komira/pl/_expr.py, `_checked_cast`, and
// python/komira/_text_numbers.py, `polars_cast`).

import { UnsupportedOperation } from "./errors.ts";
import { cast, litNode, regexp, stringFnN, unary, when, type CastTarget, type Node } from "./plan_tree.ts";
import { NUM4, SMALL_INTEGERS, STRINGS, type Scope } from "./scope.ts";

/** The text polars reads as an integer: a sign and digits. */
const INT_TEXT = "[+-]?[0-9]+";
/** The text polars reads as a float: a decimal number with an exponent or not, or inf, infinity or nan. */
const FLOAT_TEXT = String.raw`[+-]?(?:(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?|(?i:inf|infinity|nan))`;

/** polars' names of the numbers, for the message a strict cast fails with. */
const NAMES: Readonly<Record<string, string>> = { int32: "Int32", int64: "Int64", float32: "Float32", float64: "Float64" };

/**
 * A string read as a number the way polars reads one, which is less than the
 * engine's own cast takes (DuckDB reads ' 5', '2.5' as an integer and
 * '0x1F'): a text polars does not read is made one the engine cannot read
 * either, so it is null, or, without `tryCast`, fails the query with an error
 * that names the text. The message spells the option as komira.pl does, so
 * the same program in either language is the same plan.
 */
function textCast(node: Node, target: CastTarget, tryCast: boolean): Node {
  const fails = unary("not", regexp("full_match", node, target.startsWith("int") ? INT_TEXT : FLOAT_TEXT));
  const unread = tryCast ? litNode("") : stringFnN("concat", [litNode(`cast(${NAMES[target] as string}, strict=True) cannot read the text: `), node]);
  return cast(when([[fails, unread]], node), target, tryCast);
}

/**
 * `node` cast to `target` where the engine runs that cast
 * (python/komira/pl/_expr.py, `_checked_cast`): a value of the type itself
 * as it is; between int32, int64, float32 and float64, a float to an integer
 * truncated toward zero first, as polars casts it; a narrower integer to one
 * of those; one of those to a string; a string to one of those as polars
 * reads it (`textCast`); and a decimal to a Float64. Every other cast is
 * refused.
 */
export function checkedCast(node: Node, scope: Scope, target: CastTarget, tryCast: boolean): Node {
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
  if (STRINGS.has(source) && NUM4.has(target)) {
    return textCast(node, target, tryCast);
  }
  if ((NUM4.has(source) && target === "string") || (source === "decimal128" && target === "float64")) {
    return cast(node, target, tryCast);
  }
  throw new UnsupportedOperation(`cast: a cast from ${source} to ${target} is not supported yet`);
}

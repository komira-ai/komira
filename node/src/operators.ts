// The operators of an Expr as nodes of the plan: arithmetic, comparisons and
// the boolean `and` and `or`, by the type rules of komira's polars-shaped
// Python frame (python/komira/pl/_expr.py): an Int32 or Float32 operand is
// computed as Int64 or Float64, and the result cast back where polars' type
// is Int32 or Float32.

import { temporalArith } from "./dates.ts";
import { UnsupportedOperation } from "./errors.ts";
import { arith, boolOp, cast, compare, litNode, when, type ArithOp, type CastTarget, type CompareOp, type Node } from "./plan_tree.ts";
import { NUMBERS, finish, kind, numericTypes, toWork, wide, type Scope } from "./scope.ts";

const DAY_MICROS = 86_400_000_000n;

/** A number of the type `k` as a Float64. */
export function asFloat64(node: Node, k: string): Node {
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

/** What an operator builds of its two operands. */
export type Build = (a: Node, b: Node, scope: Scope) => Node;

/** `+`, `-` and `*`: an Int32 or Float32 operand computed wide, cast back where polars' type is narrow. */
export function plain(op: "add" | "sub" | "mul", verb: string): Build {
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
export function divide(a: Node, b: Node, scope: Scope): Node {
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
export function modulo(a: Node, b: Node, scope: Scope): Node {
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

/**
 * `node`, an operand of a comparison with `other`, of type `otherKind`: a
 * Datetime literal beside a Date is the Date it is the midnight of. A literal
 * has no time zone, so one beside a column that has one is refused, as polars
 * refuses it.
 */
function dateBeside(node: Node, other: Node, otherKind: string, scope: Scope): Node {
  if (node.k !== "lit" || typeof node.value !== "object" || node.value === null || "float" in node.value) {
    return node;
  }
  const zone = scope.zone(other);
  if (zone !== "") {
    throw new UnsupportedOperation(`a comparison of a Datetime with the time zone ${zone} with a date literal is not supported: a literal has no time zone`);
  }
  if (otherKind !== "date32" || "days" in node.value) {
    return node;
  }
  const { micros } = node.value;
  if (micros % DAY_MICROS !== 0n) {
    throw new UnsupportedOperation(
      "a comparison of a Date with a Datetime literal that is not a midnight is not supported; give the day with date(year, month, day)",
    );
  }
  return litNode({ days: Number(micros / DAY_MICROS) });
}

/** A comparison, an Int32 or Float32 operand compared as an Int64 or Float64. */
export function comparison(op: CompareOp): Build {
  return (a, b, scope) => {
    const ka = kind(a, scope);
    const kb = kind(b, scope);
    return compare(op, dateBeside(wide(a, ka), b, kb, scope), dateBeside(wide(b, kb), a, ka, scope));
  };
}

/** AND or OR of two boolean values. */
export function logical(op: "and" | "or"): Build {
  return (a, b, scope) => boolOp(op, scope.predicate(a, op), scope.predicate(b, op));
}

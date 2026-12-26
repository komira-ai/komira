// The functions beside `col`, `lit` and `len` that make an Expr of others, in
// the shape of nodejs-polars: `when(...).then(...).otherwise(...)`,
// `coalesce`, `concatString` and `date`.
//
// The nodes are the ones komira's polars-shaped Python frame builds
// (python/komira/pl/_expr.py, `when` and `concat_str`; python/komira/_text.py,
// `concat` and `concat_ws`): a CASE, computed in the type polars gives its
// branches together (scope.ts, `caseOf`), and the engine's concat, which
// leaves a null out, so that a join that is null where an operand is null is
// a CASE over it.

import { UnsupportedOperation } from "./errors.ts";
import { Expr, exprOf, exprParts, lit, operand, type ExprParts, type LiteralValue } from "./expr.ts";
import { optionsOf } from "./options.ts";
import { cast, litNode, stringFnN, unary, when as whenNode, type Node } from "./plan_tree.ts";
import { DYN_FLOAT, DYN_INT, NULL, NUM4, STRINGS, caseOf, kind, type Scope } from "./scope.ts";
import { flag, needText } from "./text.ts";

// ---- when --------------------------------------------------------------------------

/** A branch of a `when`: an Expr, or a literal that is no string (a text is `lit("text")`, a column `col("name")`). */
export type BranchValue = Expr | Exclude<LiteralValue, string>;

type Case = readonly [condition: ExprParts, value: ExprParts];

function conditionOf(value: unknown): ExprParts {
  if (!(value instanceof Expr)) {
    throw new TypeError(`when: the condition must be an Expr, not ${value === null ? "null" : typeof value}`);
  }
  return exprParts(value);
}

function branchOf(verb: string, value: unknown): ExprParts {
  if (typeof value === "string") {
    throw new TypeError(`${verb}: write a text as lit(${JSON.stringify(value)}) and a column as col(${JSON.stringify(value)})`);
  }
  return exprParts(lit(value as BranchValue));
}

/** `when(condition)`, before its `then`. */
export interface When {
  /** The value of the rows the condition holds for: an Expr, or a literal that is no string. */
  then(value: BranchValue): Then;
}

/** `when(...).then(...)`: an Expr once `otherwise` gives the value of the other rows. */
export interface Then {
  /** Another branch, tried where no condition before it holds. */
  when(condition: Expr): When;
  /** The value of the rows no condition holds for, a null condition among them; the Expr is named after the first `then`. */
  otherwise(value: BranchValue): Expr;
}

const whenOf = (cases: readonly Case[], condition: ExprParts): When => ({
  then: (value) => thenOf([...cases, [condition, branchOf("then", value)]]),
});

const thenOf = (cases: readonly Case[]): Then => ({
  when: (condition) => whenOf(cases, conditionOf(condition)),
  otherwise: (value) => {
    const last = branchOf("otherwise", value);
    return exprOf({
      lower: (s) =>
        caseOf(
          cases.map(([c, v]) => [s.predicate(c.lower(s), "when"), v.lower(s)] as const),
          last.lower(s),
          s,
          "when",
        ),
      name: (cases[0] as Case)[1].name,
      hasAgg: last.hasAgg || cases.some(([c, v]) => c.hasAgg || v.hasAgg),
    });
  },
});

/**
 * Starts a conditional expression: `when(condition).then(value)`, more
 * `.when(...).then(...)` branches, and `.otherwise(value)`, which ends it. A
 * row takes the value of the first condition that is true. The values are
 * numbers, in the type polars gives them together, or strings, and a null
 * beside either; boolean, date and decimal values are refused at `collect()`.
 */
export function when(condition: Expr): When {
  return whenOf([], conditionOf(condition));
}

// ---- coalesce ----------------------------------------------------------------------

/**
 * The first of `exprs` (Exprs, column names and literals, or arrays of them)
 * that is not null, row by row, named after the first of them; null where
 * all are. They are all numbers or all strings, as the branches of a `when`.
 */
export function coalesce(...exprs: (Expr | LiteralValue | readonly (Expr | LiteralValue)[])[]): Expr {
  const parts = exprs.flat().map((e) => exprParts(operand(e)));
  const [first] = parts;
  if (first === undefined) {
    throw new TypeError("coalesce needs at least one expression");
  }
  return exprOf({
    lower: (s) => {
      const nodes = parts.map((p) => p.lower(s));
      const last = nodes.pop() as Node;
      return nodes.length === 0 ? last : caseOf(nodes.map((node) => [unary("is_not_null", node), node] as const), last, s, "coalesce");
    },
    name: first.name,
    hasAgg: parts.some((p) => p.hasAgg),
  });
}

// ---- concatString ------------------------------------------------------------------

/** The options of `concatString`, in the shape of nodejs-polars. */
export interface ConcatStringOptions {
  /** What to join: Exprs and column names. */
  readonly exprs: readonly (Expr | string)[];
  /** The text between two values; "," when undefined. */
  readonly sep?: string | undefined;
  /** Whether a null is left out (true, the default) or makes the row null. */
  readonly ignoreNulls?: boolean | undefined;
}

/** `node`, the operand named `name`, as text: a number cast to a string, as polars casts it. */
function textOf(node: Node, name: string, scope: Scope): Node {
  const found = kind(node, scope);
  if (STRINGS.has(found)) {
    return node;
  }
  if (NUM4.has(found) || found === DYN_INT || found === DYN_FLOAT || found === NULL) {
    return cast(node, "string");
  }
  throw new UnsupportedOperation(`concatString: '${name}' is of type ${found}, not a string or a number; cast it to one first`);
}

/** `nodes` joined with `sep` between them, null where one is null. */
function joinedOrNull(nodes: readonly Node[], sep: string): Node {
  const args = nodes.flatMap((node, i) => (i === 0 || sep === "" ? [node] : [litNode(sep), node]));
  const guards = args.filter((a) => a.k !== "lit").map((a) => [unary("is_null", a), a] as const);
  const text = stringFnN("concat", args);
  return guards.length === 0 ? text : whenNode(guards, text);
}

/**
 * The strings of `exprs` (column names and Exprs) joined row by row with
 * `sep` ("," when undefined) between them, named after the first; a number is
 * written as text. A null is left out, or with `ignoreNulls` false makes the
 * row null. Given as arguments or as one options object, as nodejs-polars'
 * `concatString`.
 */
export function concatString(exprs: readonly (Expr | string)[], sep?: string, ignoreNulls?: boolean): Expr;
export function concatString(options: ConcatStringOptions): Expr;
export function concatString(...args: unknown[]): Expr {
  const [first, second, third] = args;
  let o: Record<string, unknown> = { exprs: first, sep: second, ignoreNulls: third };
  if (typeof first === "object" && first !== null && !Array.isArray(first)) {
    o = optionsOf("the concatString options", first, ["exprs", "sep", "ignoreNulls"]);
  }
  const exprs = o["exprs"];
  if (!Array.isArray(exprs)) {
    throw new TypeError("concatString: exprs must be an array of column names and Exprs");
  }
  const sep = needText("concatString", "sep", o["sep"] ?? ",");
  const ignoreNulls = flag("concatString", "ignoreNulls", o["ignoreNulls"], true);
  const parts = exprs.map((e) => exprParts(operand(e)));
  const [named] = parts;
  if (named === undefined) {
    throw new TypeError("concatString needs at least one expression");
  }
  return exprOf({
    lower: (s) => {
      const nodes = parts.map((p) => textOf(p.lower(s), p.name, s));
      return ignoreNulls ? stringFnN("concat_ws", [litNode(sep), ...nodes]) : joinedOrNull(nodes, sep);
    },
    name: named.name,
    hasAgg: parts.some((p) => p.hasAgg),
  });
}

// ---- date --------------------------------------------------------------------------

const DAY_MILLIS = 86_400_000;

/**
 * The Date literal of a `year` (1 to 9999), a `month` (1 to 12) and a `day`,
 * named `date`. Numbers only: a date made of columns, which nodejs-polars'
 * `date` also takes, is refused.
 */
export function date(year: number, month: number, day: number): Expr {
  for (const part of [year, month, day]) {
    if (typeof part !== "number") {
      throw new UnsupportedOperation(`date takes a year, a month and a day as numbers, not ${typeof part}: a date made of columns is not supported`);
    }
  }
  // setUTCFullYear, as Date.UTC reads a year below 100 as one of the 1900s.
  const at = new Date(0);
  at.setUTCFullYear(year, month - 1, day);
  if (year < 1 || year > 9999 || at.getUTCFullYear() !== year || at.getUTCMonth() !== month - 1 || at.getUTCDate() !== day) {
    throw new RangeError(`date: ${year}-${month}-${day} is not a day of the calendar from year 1 to 9999`);
  }
  const constant = litNode({ days: at.getTime() / DAY_MILLIS });
  return exprOf({ lower: () => constant, name: "date", hasAgg: false });
}

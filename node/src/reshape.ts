// The plans of the verbs that change which rows or columns a lazy frame has
// without computing a value: `unique`, `dropNulls`, `unpivot` and `concat`
// (frame.ts), komira's polars-shaped Python frame's (python/komira/pl/_frame.py
// and python/komira/_unpivot.py), rule for rule.
//
// - `dropNulls` is a filter of `is not null` of each column;
// - `unique` over every column is a DISTINCT. Over some of them it keeps the
//   row numbered 1 by a window per value of the subset, and with keep "none"
//   the rows whose value a count over the same partition finds once;
// - `unpivot` is a union of one projection per value column: the id columns,
//   the column's name as a literal, and its value;
// - `concat` is a union of the frames' plans.
//
// The engine's union takes inputs of one schema: the same names, types and
// nullability. komira casts nothing to a supertype, so columns of two types
// are refused by name.

import { UnsupportedOperation } from "./errors.ts";
import { Expr, col as colExpr, exprParts, type ExprParts } from "./expr.ts";
import { describe, optionsOf } from "./options.ts";
import { filterOf, rowVerb, unsorted, type State } from "./order.ts";
import {
  boolOp,
  cast,
  col as colNode,
  columnsOf,
  compare,
  litNode,
  planFields,
  same,
  unary,
  unknownColumn,
  type CastTarget,
  type Field,
  type Node,
  type Plan,
} from "./plan_tree.ts";
import { DTYPE, arrowName } from "./plan_wire.ts";
import { Scope, Windows } from "./scope.ts";
import { windowed } from "./window.ts";

/** One or more columns: a name, an Expr naming a column, or an array of them. */
export type ColumnSelection = string | Expr | readonly (string | Expr)[];

/** Which of the rows of one value `unique` keeps. */
export type UniqueKeep = "any" | "first" | "last" | "none";

/** The options of `unique`, in the shape of nodejs-polars. */
export interface UniqueOptions {
  /** The columns whose values are compared; every column when undefined. */
  readonly subset?: ColumnSelection | undefined;
  /** `"any"` (the default) keeps one row of each value, `"none"` only the rows whose value no other row has; `"first"` and `"last"` are refused. */
  readonly keep?: UniqueKeep | undefined;
  /** False: true is refused, as a plan has no row order. */
  readonly maintainOrder?: boolean | undefined;
}

/** The options of `unpivot`, in the shape of nodejs-polars. */
export interface UnpivotOptions {
  /** The name of the column of the value columns' names; `variable` when undefined or null. */
  readonly variableName?: string | null | undefined;
  /** The name of the column of their values; `value` when undefined or null. */
  readonly valueName?: string | null | undefined;
}

/** The options of `concat`, in the shape of nodejs-polars. */
export interface ConcatOptions {
  /** `"vertical"` (the default): the rows of one frame after another's. Any other value is refused. */
  readonly how?: "vertical" | undefined;
  /** Taken as nodejs-polars takes it; the answer is the same either way. */
  readonly rechunk?: boolean | undefined;
  /** Taken as nodejs-polars takes it; the answer is the same either way. */
  readonly parallel?: boolean | undefined;
}

/** Throws for the first of `names` that `columns` lacks. */
function requireColumns(names: readonly string[], columns: readonly string[]): void {
  for (const name of names) {
    if (!columns.includes(name)) {
      throw unknownColumn(name, columns);
    }
  }
}

/** The first of `names` that is in it twice, or undefined. */
const twiceIn = (names: readonly string[]): string | undefined => names.find((n, i) => names.indexOf(n) !== i);

const itself = (names: readonly string[]): (readonly [string, Node])[] => names.map((n) => [n, colNode(n)] as const);

// ---- dropNulls -----------------------------------------------------------------------

/** The columns `dropNulls(...subset)` names, or null for every column. */
export function dropNullsNames(subset: readonly unknown[]): string[] | null {
  if (subset.length === 0 || (subset.length === 1 && subset[0] === undefined)) {
    return null;
  }
  return subset.flat().map((name) => {
    if (typeof name !== "string") {
      throw new TypeError(`dropNulls takes column names, not ${describe(name)}`);
    }
    return name;
  });
}

/** The rows of `state` with no null in the columns `names`, every column when null; as it is when `names` is empty. */
export function dropNullsState(state: State, names: readonly string[] | null): State {
  const columns = columnsOf(state.plan);
  const subset = names ?? columns;
  requireColumns(subset, columns);
  const [first, ...rest] = subset.map((name) => unary("is_not_null", colNode(name)));
  if (first === undefined) {
    return state;
  }
  return rowVerb(state, filterOf(state.plan, rest.reduce((all, next) => boolOp("and", all, next), first)));
}

// ---- unique --------------------------------------------------------------------------

/** The checked arguments of `unique`: the parts of the subset's columns, or null for every column. */
export interface UniqueSpec {
  readonly subset: readonly ExprParts[] | null;
  readonly keep: "any" | "none";
}

/** The arguments of `unique`, given as arguments or as one options object, checked at the call. */
export function uniqueSpec(args: readonly unknown[]): UniqueSpec {
  const [first] = args;
  let o: Record<string, unknown>;
  if (typeof first === "object" && first !== null && !Array.isArray(first) && !(first instanceof Expr)) {
    if (args.slice(1).some((a) => a !== undefined)) {
      throw new TypeError("unique takes its options as arguments or in one object, not both");
    }
    o = optionsOf("the unique options", first, ["keep", "maintainOrder", "subset"]);
  } else {
    o = { subset: first, keep: args[1], maintainOrder: args[2] };
  }
  const maintain = o["maintainOrder"];
  if (maintain !== undefined && typeof maintain !== "boolean") {
    throw new TypeError("unique: maintainOrder must be a boolean");
  }
  if (maintain === true) {
    throw new UnsupportedOperation(
      "unique: maintainOrder true keeps rows in input order, and a plan has no row order; sort the result instead",
    );
  }
  const keep = o["keep"] ?? "any";
  if (keep === "first" || keep === "last") {
    throw new UnsupportedOperation(`unique: keep '${keep}' picks a row by row order, which a plan does not have; use keep 'any'`);
  }
  if (keep !== "any" && keep !== "none") {
    throw new RangeError(`unique: keep must be 'any', 'first', 'last' or 'none', not ${typeof keep === "string" ? `'${keep}'` : describe(keep)}`);
  }
  const subset = o["subset"];
  if (subset === undefined) {
    return { subset: null, keep };
  }
  const list: readonly unknown[] = Array.isArray(subset) ? subset : [subset];
  if (list.length === 0) {
    throw new RangeError("unique needs at least one column");
  }
  const parts = list.map((item) => {
    if (typeof item === "string") {
      return exprParts(colExpr(item));
    }
    if (!(item instanceof Expr)) {
      throw new TypeError(`unique takes column names and col(...), not ${describe(item)}`);
    }
    return exprParts(item);
  });
  return { subset: parts, keep };
}

/** The names of the columns `parts` are; an expression, a renamed column and a column named twice are refused. */
function keyNames(parts: readonly ExprParts[], fields: readonly Field[]): string[] {
  const scope = new Scope(fields, "unique");
  const names = parts.map((key) => {
    const node = key.hasAgg ? null : key.lower(scope);
    if (node === null || node.k !== "col" || node.name !== key.name) {
      throw new UnsupportedOperation(
        `unique: the key '${key.name}' is not a column of the frame under its own name, which is not supported; name its columns`,
      );
    }
    return node.name;
  });
  const twice = twiceIn(names);
  if (twice !== undefined) {
    throw new RangeError(`unique: the column '${twice}' is named more than once`);
  }
  return names;
}

/** The plan of `unique` over `plan`, below its sort: unordered. */
export function uniquePlan(plan: Plan, spec: UniqueSpec): Plan {
  const base = unsorted(plan);
  const fields = planFields(base);
  const columns = columnsOf(base);
  const names = spec.subset === null ? columns : keyNames(spec.subset, fields);
  // Names of the frame, each once: as many as the columns are all of them.
  if (spec.keep === "any" && names.length === columns.length) {
    return { k: "distinct", child: base };
  }
  const windows = new Windows(fields, null, "unique");
  const over = { offset: 0, partitionBy: names, frame: null };
  const counted =
    spec.keep === "any"
      ? windows.window({
          k: "window",
          func: "row_number",
          arg: null,
          orderBy: [{ column: names[0] as string, descending: false, nullsFirst: false }],
          ...over,
        })
      : windows.window({ k: "window", func: "count", arg: windows.column(litNode(1n)), orderBy: [], ...over });
  const kept = filterOf(windowed(base, windows), compare("eq", counted, litNode(1n)));
  return { k: "project", child: kept, items: itself(columns) };
}

// ---- the inputs of a union ---------------------------------------------------------------

const bits = (v: unknown): bigint => BigInt((v as number | bigint | undefined) ?? 0);

/** What makes two columns of one type to the engine's union: the Arrow type, a decimal's precision and scale, a timestamp's zone and a nested type's children. */
const typeKey = (f: Field): unknown[] => [
  f.arrow_type_id,
  bits(f.decimal_precision),
  bits(f.decimal_scale),
  f.tz ?? "",
  f.child_names ?? [],
  f.child_type_ids ?? [],
  f.child_nullables ?? [],
];

/** The type of `f` for a message: its Arrow name, with a decimal's precision and scale and a timestamp's zone. */
function typeText(f: Field): string {
  const name = arrowName(f.arrow_type_id as number);
  if (name.startsWith("decimal")) {
    return `${name}(${bits(f.decimal_precision)}, ${bits(f.decimal_scale)})`;
  }
  return (f.tz ?? "") === "" ? name : `${name}(${f.tz as string})`;
}

const nullable = (f: Field): boolean => (f.nullable as boolean | undefined) ?? false;

/** A union of `plans`, or the plan itself when there is one. */
const unionOf = (plans: readonly Plan[]): Plan => (plans.length === 1 ? (plans[0] as Plan) : { k: "union", children: plans });

// ---- unpivot -------------------------------------------------------------------------------

/** The checked arguments of `unpivot`. */
export interface UnpivotSpec {
  readonly ids: readonly string[];
  /** The value columns, or null for every column not in `ids`. */
  readonly values: readonly string[] | null;
  readonly variable: string;
  readonly value: string;
}

/** The column names `value` holds, a name or an array of them; null when it is undefined or null. */
function namesOf(what: string, value: unknown): string[] | null {
  if (value === undefined || value === null) {
    return null;
  }
  const list: readonly unknown[] = Array.isArray(value) ? value : [value];
  const names = list.map((name) => {
    if (typeof name !== "string") {
      throw new TypeError(`unpivot takes column names, not ${describe(name)}`);
    }
    return name;
  });
  const twice = twiceIn(names);
  if (twice !== undefined) {
    throw new UnsupportedOperation(`unpivot: ${what} names the column '${twice}' twice; name each column once`);
  }
  return names;
}

function outName(what: string, value: unknown, otherwise: string): string {
  if (value === undefined || value === null) {
    return otherwise;
  }
  if (typeof value !== "string") {
    throw new TypeError(`unpivot: ${what} must be a string, not ${describe(value)}`);
  }
  return value;
}

/** The arguments of `unpivot(idVars, valueVars, options)`, checked at the call. */
export function unpivotSpec(idVars: unknown, valueVars: unknown, options: unknown): UnpivotSpec {
  const o = optionsOf("the unpivot options", options, ["valueName", "variableName"]);
  const ids = namesOf("idVars", idVars) ?? [];
  const values = namesOf("valueVars", valueVars);
  const both = values?.find((n) => ids.includes(n));
  if (both !== undefined) {
    throw new UnsupportedOperation(
      `unpivot: the column '${both}' is in both valueVars and idVars; a column is either unpivoted or kept beside the values`,
    );
  }
  const variable = outName("variableName", o["variableName"], "variable");
  const value = outName("valueName", o["valueName"], "value");
  const twice = twiceIn([...ids, variable, value]);
  if (twice !== undefined) {
    throw new RangeError(
      `unpivot: the output name '${twice}' is given to more than one column; pick another variableName or valueName`,
    );
  }
  return { ids, values, variable, value };
}

/** The types a column that never holds a null is cast to, as itself, to allow one. */
const CASTS: ReadonlySet<string> = new Set(Object.keys(DTYPE).filter((t) => t !== "invalid"));

/**
 * The plan of `unpivot` over `plan`: a union of one projection per value
 * column, in their order. The value columns are of one type; when some allow
 * nulls and some do not, a column that does not is read through a try_cast
 * to its own type, which the engine types as allowing them.
 */
export function unpivotPlan(plan: Plan, spec: UnpivotSpec): Plan {
  const columns = columnsOf(plan);
  requireColumns([...spec.ids, ...(spec.values ?? [])], columns);
  const values = spec.values ?? columns.filter((c) => !spec.ids.includes(c));
  if (values.length === 0) {
    throw new UnsupportedOperation(
      "unpivot: valueVars names no column, and polars would give no rows and a value column of type Null, which a frame " +
        "cannot hold; name at least one column",
    );
  }
  const byName = new Map(planFields(plan).map((f) => [f.name as string, f]));
  const fields = values.map((name) => byName.get(name) as Field);
  const first = fields[0] as Field;
  const other = fields.find((f) => !same(typeKey(f), typeKey(first)));
  if (other !== undefined) {
    throw new UnsupportedOperation(
      `unpivot: the value columns '${values[0]}' and '${other.name as string}' are of two types, ${typeText(first)} and ` +
        `${typeText(other)}, and the value column holds one type: cast them to one type first`,
    );
  }
  const holding = fields.find(nullable);
  const arrow = arrowName(first.arrow_type_id as number);
  return unionOf(
    fields.map((f) => {
      const name = f.name as string;
      let value = colNode(name);
      if (holding !== undefined && !nullable(f)) {
        if (!CASTS.has(arrow)) {
          throw new UnsupportedOperation(
            `unpivot: the value column '${name}' never holds a missing value and '${holding.name as string}' can, and the engine ` +
              `stacks only columns that allow missing values alike, which komira cannot make ${arrow} columns do yet`,
          );
        }
        value = cast(value, arrow as CastTarget, true);
      }
      return { k: "project", child: plan, items: [...itself(spec.ids), [spec.variable, litNode(name)], [spec.value, value]] };
    }),
  );
}

// ---- concat --------------------------------------------------------------------------------

/** Checks the options of `concat`. */
export function concatOptions(options: unknown): void {
  const o = optionsOf("the concat options", options, ["how", "parallel", "rechunk"]);
  for (const name of ["parallel", "rechunk"]) {
    if (o[name] !== undefined && typeof o[name] !== "boolean") {
      throw new TypeError(`concat: ${name} must be a boolean`);
    }
  }
  const how = o["how"] ?? "vertical";
  if (how !== "vertical") {
    throw new UnsupportedOperation(`concat: how ${JSON.stringify(how)} is not supported; only how "vertical" is`);
  }
}

/** The union of `plans`, which must have the same column names in the same order, types and nullability. */
export function concatPlan(plans: readonly Plan[]): Plan {
  const first = planFields(plans[0] as Plan);
  const names = first.map((f) => f.name as string);
  plans.slice(1).forEach((plan, at) => {
    const i = at + 1;
    const theirs = planFields(plan);
    const columns = theirs.map((f) => f.name as string);
    if (!same(columns, names)) {
      throw new UnsupportedOperation(
        `concat: frame ${i} has the columns (${columns.join(", ")}) and frame 0 has (${names.join(", ")}); ` +
          'how "vertical" needs the same names in the same order',
      );
    }
    first.forEach((f, c) => {
      const g = theirs[c] as Field;
      if (!same(typeKey(g), typeKey(f))) {
        throw new UnsupportedOperation(
          `concat: the column '${names[c]}' is of type ${typeText(g)} in frame ${i} and ${typeText(f)} in frame 0; cast it to one type first`,
        );
      }
      if (nullable(g) !== nullable(f)) {
        const [holds, never] = nullable(g) ? [i, 0] : [0, i];
        throw new UnsupportedOperation(
          `concat: the column '${names[c]}' can hold a null in frame ${holds} and never holds one in frame ${never}, and the ` +
            "engine's union takes columns that allow nulls alike",
        );
      }
    });
  });
  return unionOf(plans);
}

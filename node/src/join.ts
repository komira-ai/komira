// `LazyDataFrame.join`: the plan's join, under the projection that gives
// polars' output columns: komira's polars-shaped Python frame's
// (python/komira/pl/_join.py), rule for rule.
//
// The plan's join keeps the left names and suffixes a right name the left
// has with `_right`. polars names the output itself, so the right input is
// renamed first, every column to the name polars gives it (or, for a key
// polars drops, to a name of its own), and the plan's join never renames. A
// projection over the join then gives polars' columns in polars' order:
//
// - `inner` and `left`: the left columns, then the right ones but the keys,
//   which are the left keys' (`coalesce` true, the default). With
//   `coalesce` false the right keys stay;
// - `full`: the left columns, then every right one (`coalesce` false, the
//   default); with `coalesce` true each key is the left key, or the right
//   one where the left is null, under the left name, and the right keys go;
// - `right`: the left columns but the keys, then every right one, in
//   polars' layout. A column of one name on both sides but the keys is
//   refused, as is `coalesce` false;
// - `semi` and `anti`: the left columns;
// - `cross`: the left columns, then every right one; it takes no keys.
//
// A right column whose name the left output has is named with `suffix`; a
// name that is then still taken is refused, as polars refuses it. Keys are
// column names, or `col(name)`; their types must be equal on both sides. A
// null key matches nothing: `nullsEqual` true is refused, as are `validate`
// other than "m:m" and a `maintainOrder` other than "none", since a join
// promises no row order. The frame is unordered.

import { UnsupportedOperation } from "./errors.ts";
import { Expr, col as colExpr, exprParts } from "./expr.ts";
import { optionsOf } from "./options.ts";
import { col as colNode, columnsOf, planFields, same, unary, type Field, type Item, type JoinHow, type Node, type Plan } from "./plan_tree.ts";
import { arrowName } from "./plan_wire.ts";
import { caseOf, Scope } from "./scope.ts";
import type { Parts } from "./window.ts";

const describe = (value: unknown): string => (value === null ? "null" : Array.isArray(value) ? "a nested array" : typeof value);

/** The name of a field's Arrow type, for a message. */
const arrowOf = (f: Field): string => arrowName((f.arrow_type_id as number | undefined) ?? 0);

/** The join kinds, in polars' spelling. */
export const HOWS: readonly JoinHow[] = ["inner", "left", "right", "full", "semi", "anti", "cross"];

/** A join's checked arguments: its kind, its key columns on each side (none for a cross join), its suffix and whether its keys coalesce. */
export interface JoinSpec {
  readonly how: JoinHow;
  readonly leftOn: readonly Parts[];
  readonly rightOn: readonly Parts[];
  readonly suffix: string;
  readonly coalesce: boolean | undefined;
}

/** The options of `join`, in the shape of nodejs-polars: the keys as `on`, or as `leftOn` and `rightOn`. */
export interface JoinOptions {
  /** The key columns of both frames: names or `col(name)`, one or an array. */
  readonly on?: string | Expr | readonly (string | Expr)[] | undefined;
  /** The key columns of this frame, beside `rightOn`. */
  readonly leftOn?: string | Expr | readonly (string | Expr)[] | undefined;
  /** The key columns of the other frame, beside `leftOn`, the same count, each of its partner's type. */
  readonly rightOn?: string | Expr | readonly (string | Expr)[] | undefined;
  /** `"inner"` (the default), `"left"`, `"right"`, `"full"`, `"semi"`, `"anti"` or `"cross"`, which takes no keys. */
  readonly how?: JoinHow | undefined;
  /** What a right column whose name the output already has is suffixed with: `_right` when undefined. */
  readonly suffix?: string | undefined;
  /** Whether the keys are one column each: true for inner, left and right joins and false for full ones when undefined; false is refused for a right join. */
  readonly coalesce?: boolean | undefined;
  /** `"m:m"`: a check that keys are unique is refused. */
  readonly validate?: "m:m" | "1:m" | "m:1" | "1:1" | undefined;
  /** False: a null key matches nothing, and true is refused. */
  readonly nullsEqual?: boolean | undefined;
  /** `"none"`: a join promises no row order, and any other value is refused. */
  readonly maintainOrder?: string | undefined;
}

/** A join's key list as the parts of an Expr each: names and `col(name)`, one or an array. */
function joinKeys(what: string, value: unknown): Parts[] {
  const list: readonly unknown[] = Array.isArray(value) ? value : [value];
  if (list.length === 0) {
    throw new RangeError(`join: ${what} needs at least one column`);
  }
  return list.map((item) => {
    if (typeof item === "string") {
      return exprParts(colExpr(item));
    }
    if (!(item instanceof Expr)) {
      throw new TypeError(`join takes column names and col(...), not ${describe(item)}`);
    }
    return exprParts(item);
  });
}

/** The checked arguments of `join(other, options)`: a wrong type is a TypeError, a wrong value a RangeError, and an option komira does not take an UnsupportedOperation, at once. */
export function joinSpec(options: unknown): JoinSpec {
  const o = optionsOf("the join options", options, [
    "coalesce",
    "how",
    "leftOn",
    "maintainOrder",
    "nullsEqual",
    "on",
    "rightOn",
    "suffix",
    "validate",
  ]);
  const how = (o["how"] ?? "inner") as JoinHow;
  if (!HOWS.includes(how)) {
    throw new RangeError(`join: how must be one of ${HOWS.map((h) => `'${h}'`).join(", ")}, not ${JSON.stringify(how)}`);
  }
  if (o["nullsEqual"] !== undefined && o["nullsEqual"] !== false) {
    throw new UnsupportedOperation("join: nullsEqual true is not supported: in a plan a null key matches nothing");
  }
  const validate = o["validate"] ?? "m:m";
  if (validate !== "m:m") {
    throw new UnsupportedOperation(
      `join: validate ${JSON.stringify(validate)} checks that keys are unique, which is not supported; only validate 'm:m' is`,
    );
  }
  const maintain = o["maintainOrder"];
  if (maintain !== undefined && maintain !== "none") {
    throw new UnsupportedOperation(
      `join: maintainOrder ${JSON.stringify(maintain)} keeps an input's row order, and a join promises none; sort the result`,
    );
  }
  const suffix = o["suffix"] ?? "_right";
  if (typeof suffix !== "string" || suffix === "") {
    throw new TypeError("join: suffix must be a non-empty string");
  }
  const coalesce = o["coalesce"];
  if (coalesce !== undefined && typeof coalesce !== "boolean") {
    throw new TypeError("join: coalesce must be a boolean");
  }
  const [on, leftOn, rightOn] = [o["on"], o["leftOn"], o["rightOn"]];
  let lk: Parts[] = [];
  let rk: Parts[] = [];
  if (how === "cross") {
    if (on !== undefined || leftOn !== undefined || rightOn !== undefined) {
      throw new RangeError("join: a cross join takes no keys");
    }
  } else if (on !== undefined) {
    if (leftOn !== undefined || rightOn !== undefined) {
      throw new RangeError("join: give on, or leftOn and rightOn, not both");
    }
    lk = joinKeys("on", on);
    rk = lk;
  } else {
    if (leftOn === undefined || rightOn === undefined) {
      throw new RangeError("join: give the keys with on, or with leftOn and rightOn");
    }
    lk = joinKeys("leftOn", leftOn);
    rk = joinKeys("rightOn", rightOn);
    if (lk.length !== rk.length) {
      throw new RangeError(`join: leftOn has ${lk.length} columns and rightOn ${rk.length}`);
    }
  }
  if (how === "right" && coalesce === false) {
    throw new UnsupportedOperation("join: how 'right' with coalesce false is not supported");
  }
  return { how, leftOn: lk, rightOn: rk, suffix, coalesce };
}

/** The column names the key `items` name, against the fields of one side. */
function keyNames(fields: readonly Field[], items: readonly Parts[]): string[] {
  const scope = new Scope(fields, "join");
  const out: string[] = [];
  for (const item of items) {
    const node = item.hasAgg ? null : item.lower(scope.row());
    if (node === null || node.k !== "col") {
      throw new UnsupportedOperation(
        `join: the key '${item.name}' is an expression, which is not supported; add it with withColumns(...) and name its column`,
      );
    }
    if (item.name !== node.name) {
      throw new UnsupportedOperation(
        `join: the key '${node.name}' is renamed '${item.name}' with alias(), which is not supported; alias the column in a select(...) or withColumns(...) first`,
      );
    }
    if (out.includes(node.name)) {
      throw new RangeError(`join: the column '${node.name}' is named more than once`);
    }
    out.push(node.name);
  }
  return out;
}

/** A name of the form `__komira_<base>` no column has, prefixed with `_` until it is fresh, and taken. */
function fresh(base: string, taken: Set<string>): string {
  let name = `__komira_${base}`;
  while (taken.has(name)) {
    name = "_" + name;
  }
  taken.add(name);
  return name;
}

/** The type a key is compared by: its Arrow type, and its time zone, precision and scale. */
function typeName(f: Field): string {
  return JSON.stringify([f.arrow_type_id ?? 0, f.tz ?? "", String(f.decimal_precision ?? 0), String(f.decimal_scale ?? 0)]);
}

/** `plan` with its columns renamed by `mapping`: under a root sort whose keys keep their names; `plan` itself when no name changes. */
function rename(plan: Plan, mapping: ReadonlyMap<string, string>): Plan {
  if ([...mapping].every(([a, b]) => a === b)) {
    return plan;
  }
  if (plan.k === "sort" && plan.keys.every((key) => (mapping.get(key.column) ?? key.column) === key.column)) {
    return { k: "sort", child: rename(plan.child, mapping), keys: plan.keys };
  }
  return { k: "project", child: plan, items: columnsOf(plan).map((c) => [mapping.get(c) ?? c, colNode(c)] as const) };
}

/** The plan of `left` joined with `right` as `spec` says, under polars' columns. */
export function joinPlan(left: Plan, right: Plan, spec: JoinSpec): Plan {
  const { how, suffix } = spec;
  const lf = planFields(left);
  const rf = planFields(right);
  const lk = keyNames(lf, spec.leftOn);
  const rk = keyNames(rf, spec.rightOn);
  const lt = new Map(lf.map((f) => [f.name as string, f]));
  const rt = new Map(rf.map((f) => [f.name as string, f]));
  lk.forEach((a, i) => {
    const b = rk[i] as string;
    const fa = lt.get(a) as Field;
    const fb = rt.get(b) as Field;
    if (typeName(fa) !== typeName(fb)) {
      throw new UnsupportedOperation(
        `join: the key '${a}' is of type ${arrowOf(fa)} on the left and '${b}' of type ${arrowOf(fb)} on the right; cast one side to the other's type first`,
      );
    }
  });
  const merged = spec.coalesce ?? (how === "inner" || how === "left" || how === "right");
  const L = columnsOf(left);
  const R = columnsOf(right);
  const taken = new Set([...L, ...R]);
  // Each right column: the name the plan's join gives it (never one of the left's), and its output name, or null when polars drops it.
  const inner = new Map<string, string>();
  const output = new Map<string, string | null>();
  if (how === "right") {
    const keptLeft = L.filter((c) => !lk.includes(c));
    for (const c of R) {
      if (keptLeft.includes(c)) {
        throw new UnsupportedOperation(
          `join: how 'right' with the column '${c}' on both sides is not supported; rename one side's column first`,
        );
      }
      inner.set(c, L.includes(c) ? fresh(`right_${c}`, taken) : c);
      output.set(c, c);
    }
  } else if (how !== "semi" && how !== "anti") {
    const dropped = new Set(merged && how !== "cross" ? rk : []);
    const names: string[] = [];
    for (const c of R) {
      if (dropped.has(c)) {
        inner.set(c, fresh(`key_${c}`, taken));
        output.set(c, null);
        continue;
      }
      const name = L.includes(c) ? c + suffix : c;
      if (L.includes(name) || names.includes(name)) {
        throw new RangeError(`join: the right column '${c}' would be named '${name}', which the output already has; rename one side's column first`);
      }
      names.push(name);
      output.set(c, name);
    }
    // A right column is named in the join by its output name, unless another right column (a key coalesced away) has that name.
    for (const c of R) {
      const out = output.get(c) as string | null;
      if (out !== null) {
        inner.set(c, !R.includes(out) || out === c ? out : fresh(`right_${c}`, taken));
      }
    }
  }
  const rightPlan = inner.size > 0 ? rename(right, inner) : right;
  const plan: Plan = { k: "join", left, right: rightPlan, how, leftOn: lk, rightOn: rk.map((k) => inner.get(k) ?? k) };
  let items: [string, Item][];
  const ref = (c: string): Node => colNode(inner.get(c) as string);
  if (how === "right") {
    items = [...L.filter((c) => !lk.includes(c)).map((c): [string, Item] => [c, colNode(c)]), ...R.map((c): [string, Item] => [c, ref(c)])];
  } else if (how === "semi" || how === "anti") {
    items = L.map((c) => [c, colNode(c)]);
  } else {
    items = L.map((c) => [c, colNode(c)]);
    if (how === "full" && merged) {
      const scope = new Scope(planFields(plan), "join");
      const pairs = new Map(lk.map((k, i) => [k, rk[i] as string]));
      items = items.map(([c, node]) => {
        const other = pairs.get(c);
        return other === undefined ? [c, node] : [c, caseOf([[unary("is_null", colNode(c)), ref(other)]], colNode(c), scope, "fill_null")];
      });
    }
    items.push(...R.filter((c) => output.get(c) !== null).map((c): [string, Item] => [output.get(c) as string, ref(c)]));
  }
  return same(items, columnsOf(plan).map((c) => [c, colNode(c)])) ? plan : { k: "project", child: plan, items };
}

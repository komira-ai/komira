// The windows of a lazy frame: `over`, `rank`, the running (`cumSum`,
// `cumCount`, `cumMin`, `cumMax`) and rolling (`rollingSum`, `rollingMean`,
// `rollingMin`, `rollingMax`) functions, `shift`, `diff`, `forwardFill`,
// `backwardFill` and `interpolate`, and the plan a row-wise verb builds for
// the windows its expressions gather: komira's polars-shaped Python frame's
// (python/komira/pl/_window.py and _fill.py), rule for rule.
//
// A window is a window item of a projection (plan_tree.ts), which the
// encoder writes as a partition-by node (plan_window.ts). Its argument and
// its keys are columns, so an expression that is not a column of the frame
// is first computed into one. A verb whose expressions hold windows builds
//
//     PROJECT  the verb's outputs, over
//     PROJECT  the frame's columns, the argument columns and the windows of
//              a layer, one projection per layer, over
//     PROJECT  the frame's columns and the argument columns (when there are
//              any), over
//     the frame's plan below its sort
//
// and, on a sorted frame whose sort keys the outputs keep, the sort again on
// top, as a window's output comes out in its partitions' order.
//
// How each polars answer is built:
//
// - an aggregate is a window over the partition of `over(...)`, the whole
//   frame without one (a broadcast), with no order and no frame;
// - `rank` orders by its own value, nulls last, and a null ranks null:
//   "min" is RANK, "dense" DENSE_RANK; "max" is the count of the
//   partition's values that are not null, less the RANK in the other
//   direction, plus 1; "average" is the mean of the "min" and "max" ranks.
//   "ordinal" and "random" break ties by row order or at random and are
//   refused;
// - the running functions read the rows from the partition's first to the
//   current one, in the order of `over({ orderBy })` or the frame's sort,
//   and are null where the value is null; `cumCount` counts the values that
//   are not null and is never null. `reverse` reads the rows in the other
//   order;
// - a rolling function reads the `windowSize` rows up to the current one,
//   and is null where fewer than `minPeriods` of them (`windowSize` when not
//   given) are not null;
// - `shift(n)` is LAG by `n` rows, or LEAD by `-n` when `n` is negative, null
//   where there is no such row; `diff(n)` is the value less its `shift(n)`.
//   LAG and LEAD read int64, float64 and string columns, so a narrower
//   integer or a float32 is shifted through int64 or float64 and cast back;
// - `forwardFill` counts the values that are not null from the first row to
//   the current one, and reads the first value of each group of one count;
//   `backwardFill` counts from the current row to the last and reads the
//   last value; `interpolate` numbers the rows and reads, per group of each
//   count, the nearest value and its row number on each side: a null
//   between two values lies on the line through them, and a null before the
//   first value or after the last stays null.
//
// The types are polars': a rank is an Int64 (polars: UInt32), an "average"
// rank a Float64, a running or rolling sum is typed as `sum`, a rolling mean
// a Float64 (a Float32 over a Float32), and a minimum or maximum keeps the
// column's type, as do `shift` and `diff`.

import { UnsupportedOperation } from "./errors.ts";
import {
  arith,
  cast,
  col as colNode,
  columnsOf,
  compare,
  litNode,
  same,
  unary,
  when,
  type CastTarget,
  type Item,
  type Node,
  type Plan,
  type SortKey,
  type Window,
  type WindowFrame,
  type WindowFunc,
} from "./plan_tree.ts";
import { SUMS, WINDOW_ARGS, caseOf, isTrue, wide, type Scope, type Windows } from "./scope.ts";

/** What an expression is to the lowerings: how to lower it, its output name, and whether it holds an aggregate. */
export interface Parts {
  readonly lower: (scope: Scope) => Node;
  readonly name: string;
  readonly hasAgg: boolean;
}

const frameOf = (start: WindowFrame["start"], end: WindowFrame["end"], startOffset = 0): WindowFrame => ({
  units: "rows",
  start,
  end,
  startOffset,
  endOffset: 0,
});

const RUNNING = frameOf("unbounded_preceding", "current_row");
const FOLLOWING = frameOf("current_row", "unbounded_following");
const WHOLE = frameOf("unbounded_preceding", "unbounded_following");

/** The refusal of an aggregate of an aggregate. */
export function noAgg(inner: Parts, verb: string): void {
  if (inner.hasAgg) {
    throw new UnsupportedOperation(`${verb}: '${inner.name}' is already an aggregate; an aggregate of an aggregate is not supported`);
  }
}

/** `value`, null where `arg` is null. */
function nullWhereNull(value: Node, arg: Node, scope: Scope, what: string): Node {
  return caseOf([[unary("is_null", arg), litNode(null)]], value, scope, what);
}

/** `node`, cast to `found` unless it is of that type. */
function narrowed(scope: Scope, node: Node, found: string): Node {
  return scope.arrowType(node) === found ? node : cast(node, found as CastTarget);
}

const flip = (order: readonly SortKey[]): SortKey[] =>
  order.map((k) => ({ column: k.column, descending: !k.descending, nullsFirst: !k.nullsFirst }));

/** The name of the column `key` (a name's or a col()'s parts) names; an expression that is not a column is refused. */
function columnName(key: Parts, scope: Scope, verb: string, what: string): string {
  const node = key.hasAgg ? null : key.lower(scope.row());
  if (node === null || node.k !== "col") {
    throw new UnsupportedOperation(
      `${verb}: ${what} '${key.name}' is an expression, which is not supported; add it with withColumns(...) and name its column`,
    );
  }
  return node.name;
}

/** The order an `over` reads its running and rolling windows in: its keys, each `descending` and its nulls last as given. */
export interface OverOrder {
  readonly keys: readonly Parts[];
  readonly descending: boolean;
  readonly nullsLast: boolean;
}

/** `inner.over(...keys)`: computed per partition of the columns `keys`, read in `order` when it is given. */
export function over(inner: Parts, keys: readonly Parts[], order: OverOrder | null): Parts {
  if (keys.length === 0 && order === null) {
    throw new RangeError("over needs a partition key or an orderBy");
  }
  return {
    lower: (scope) => {
      const names = keys.map((k) => columnName(k, scope, "over", "the partition key"));
      if (new Set(names).size !== names.length) {
        throw new RangeError("over: a partition key is named more than once");
      }
      const sortKeys =
        order === null
          ? null
          : order.keys.map((k) => ({ column: columnName(k, scope, "over", "the order key"), descending: order.descending, nullsFirst: !order.nullsLast }));
      return inner.lower(scope.partitioned(names, sortKeys));
    },
    name: inner.name,
    hasAgg: false,
  };
}

/** The rank methods polars has. */
export const RANK_METHODS = ["average", "min", "max", "dense", "ordinal", "random"] as const;

/** `inner.rank(method, descending)`. */
export function rank(inner: Parts, method: (typeof RANK_METHODS)[number], descending: boolean): Parts {
  if (method === "ordinal" || method === "random") {
    const how = method === "ordinal" ? "by row order" : "at random";
    throw new UnsupportedOperation(
      `rank: the method '${method}' breaks ties ${how}, and a plan has no row order; use the method 'min', 'max', 'dense' or 'average'`,
    );
  }
  noAgg(inner, "rank");
  const what = `rank('${method}')`;
  return {
    lower: (scope) => {
      const arg = inner.lower(scope);
      const key = scope.sortKey(arg, what, descending).column;
      const ranked = (func: WindowFunc, d: boolean): Node => scope.window(func, null, what, { order: [{ column: key, descending: d, nullsFirst: false }] });
      let value: Node;
      if (method === "min") {
        value = ranked("rank", descending);
      } else if (method === "dense") {
        value = ranked("dense_rank", descending);
      } else {
        const count = scope.window("count", colNode(key), what);
        // The rank of the last of the tied values: the values not after them, the count less those after them.
        const top = arith("add", arith("sub", count, ranked("rank", !descending)), litNode(1n));
        value = method === "max" ? top : arith("div", cast(arith("add", ranked("rank", descending), top), "float64"), litNode({ float: 2 }));
      }
      return nullWhereNull(value, arg, scope, "rank");
    },
    name: inner.name,
    hasAgg: false,
  };
}

/** The running functions. */
export type Running = "sum" | "count" | "min" | "max";

const RUNNING_VERB: Readonly<Record<Running, string>> = { sum: "cumSum", count: "cumCount", min: "cumMin", max: "cumMax" };

/** `inner.cum<Func>(reverse)`. */
export function cumulative(inner: Parts, func: Running, reverse: boolean): Parts {
  const verb = RUNNING_VERB[func];
  noAgg(inner, verb);
  const what = `${verb}()`;
  return {
    lower: (scope) => {
      const arg = inner.lower(scope);
      const ordered = scope.order(what);
      const order = reverse ? flip(ordered) : ordered;
      const found = scope.arrowType(arg);
      const running = (f: WindowFunc, value: Node): Node => scope.window(f, value, what, { order, frame: RUNNING });
      if (func === "count") {
        return running("count", arg);
      }
      let value: Node;
      let final: string;
      if (func === "sum") {
        const plan = SUMS[found];
        if (plan === undefined) {
          throw new UnsupportedOperation(`${verb} of a column of type ${found} is not supported yet`);
        }
        const [widen, polars] = plan;
        const summed = found === "bool" ? when([[isTrue(arg), litNode(1n)]], litNode(0n)) : widen === null ? arg : cast(arg, widen);
        value = running("sum", summed);
        final = polars;
      } else {
        const widened = wide(arg, found);
        if (!WINDOW_ARGS.has(scope.arrowType(widened))) {
          throw new UnsupportedOperation(`${verb} of a column of type ${found} is not supported; the window reads int8 to int64 and float64`);
        }
        value = running(func, widened);
        final = found;
      }
      return narrowed(scope, nullWhereNull(value, arg, scope, verb), final);
    },
    name: inner.name,
    hasAgg: false,
  };
}

/** polars' type of a rolling sum, minimum or maximum by the column's type: [the type the window reads, polars' type]. */
const ROLLING: Readonly<Record<string, readonly [CastTarget, string]>> = {
  int32: ["int64", "int32"],
  int64: ["int64", "int64"],
  float32: ["float64", "float32"],
  float64: ["float64", "float64"],
};

/** The rolling functions. */
export type Rolling = "sum" | "mean" | "min" | "max";

const ROLLING_VERB: Readonly<Record<Rolling, string>> = { sum: "rollingSum", mean: "rollingMean", min: "rollingMin", max: "rollingMax" };

/** `inner.rolling<Func>(windowSize, minPeriods)`: `size` and `least` are counts of at least 1, `least` at most `size`. */
export function rolling(inner: Parts, func: Rolling, size: number, least: number): Parts {
  const verb = ROLLING_VERB[func];
  noAgg(inner, verb);
  const what = `${verb}(${size})`;
  const frame = size === 1 ? frameOf("current_row", "current_row") : frameOf("preceding", "current_row", size - 1);
  return {
    lower: (scope) => {
      const arg = inner.lower(scope);
      const order = scope.order(what);
      const found = scope.arrowType(arg);
      const plan = ROLLING[found];
      if (plan === undefined) {
        throw new UnsupportedOperation(`${verb} of a column of type ${found} is not supported yet; cast it to int64 or float64`);
      }
      const [read, polars] = plan;
      const widened = read === found ? arg : cast(arg, read);
      const value = scope.window(func === "mean" ? "avg" : func, widened, what, { order, frame });
      const final = func === "mean" ? (found === "float32" ? "float32" : "float64") : polars;
      const values = scope.window("count", arg, what, { order, frame });
      return narrowed(scope, caseOf([[compare("lt", values, litNode(BigInt(least))), litNode(null)]], value, scope, verb), final);
    },
    name: inner.name,
    hasAgg: false,
  };
}

/** The type LAG and LEAD read a column of each type through, null for the column's own: shift keeps the type, and so does diff. */
const SHIFTS: Readonly<Record<string, CastTarget | null>> = {
  int8: "int64",
  int16: "int64",
  int32: "int64",
  int64: null,
  float32: "float64",
  float64: null,
  string: null,
};
const DIFFS: ReadonlySet<string> = new Set(["int8", "int16", "int32", "int64", "float32", "float64"]);

/**
 * `arg` `n` rows before each row in the scope's order (after it when `n` is
 * negative), null where there is no such row, read through the wider type
 * of SHIFTS; and that read of `arg` itself.
 */
function previous(scope: Scope, arg: Node, n: number, verb: string, what: string, types: ReadonlySet<string>): [Node, Node] {
  const order = scope.order(what);
  const found = scope.arrowType(arg);
  if (!types.has(found)) {
    const to = types.has("string") ? "int64, float64 or string" : "int64 or float64";
    throw new UnsupportedOperation(`${verb} of a column of type ${found} is not supported yet; cast it to ${to}`);
  }
  const read = SHIFTS[found] as CastTarget | null;
  const widened = read === null ? arg : cast(arg, read);
  if (n === 0) {
    return [widened, widened];
  }
  return [scope.window(n > 0 ? "lag" : "lead", widened, what, { order, offset: Math.abs(n) }), widened];
}

const SHIFTABLE: ReadonlySet<string> = new Set(Object.keys(SHIFTS));

/** `inner.shift(n)`. */
export function shift(inner: Parts, n: number): Parts {
  noAgg(inner, "shift");
  const what = `shift(${n})`;
  return {
    lower: (scope) => {
      const arg = inner.lower(scope);
      const [before] = previous(scope, arg, n, "shift", what, SHIFTABLE);
      return narrowed(scope, before, scope.arrowType(arg));
    },
    name: inner.name,
    hasAgg: false,
  };
}

/** `inner.diff(n)`. */
export function diff(inner: Parts, n: number): Parts {
  noAgg(inner, "diff");
  const what = `diff(${n})`;
  return {
    lower: (scope) => {
      const arg = inner.lower(scope);
      const [before, widened] = previous(scope, arg, n, "diff", what, DIFFS);
      return narrowed(scope, arith("sub", widened, before), scope.arrowType(arg));
    },
    name: inner.name,
    hasAgg: false,
  };
}

/** `inner.forwardFill()` (`forward`) or `inner.backwardFill()`. */
export function fill(inner: Parts, forward: boolean): Parts {
  const verb = forward ? "forwardFill" : "backwardFill";
  noAgg(inner, verb);
  const what = `${verb}()`;
  return {
    lower: (scope) => {
      const arg = inner.lower(scope);
      const order = scope.order(what);
      const found = scope.arrowType(arg);
      if (!SHIFTABLE.has(found)) {
        throw new UnsupportedOperation(`${scope.verb}: ${verb} of a column of type ${found} is not supported yet; cast it to int64, float64 or string`);
      }
      const read = SHIFTS[found] as CastTarget | null;
      const column = scope.named(read === null ? arg : cast(arg, read), what);
      const group = scope.windowBy("count", column, what, [], { order, frame: forward ? RUNNING : FOLLOWING });
      const value = scope.windowBy(forward ? "first_value" : "last_value", column, what, [(group as Extract<Node, { k: "col" }>).name], {
        order,
        frame: WHOLE,
      });
      return read === null ? value : cast(value, found as CastTarget);
    },
    name: inner.name,
    hasAgg: false,
  };
}

const INTERPOLATED: ReadonlySet<string> = new Set(["int8", "int16", "int32", "int64", "float32", "float64"]);

/** `inner.interpolate()`, linearly by row position. */
export function interpolate(inner: Parts): Parts {
  noAgg(inner, "interpolate");
  const what = "interpolate()";
  return {
    lower: (scope) => {
      const arg = inner.lower(scope);
      const order = scope.order(what);
      const found = scope.arrowType(arg);
      if (!INTERPOLATED.has(found)) {
        throw new UnsupportedOperation(`${scope.verb}: interpolate of a column of type ${found} is not supported yet; cast it to int64 or float64`);
      }
      const column = scope.named(found === "float64" ? arg : cast(arg, "float64"), what);
      const here = colNode(column);
      const rows = scope.window("row_number", null, what, { order });
      const before = scope.windowBy("count", column, what, [], { order, frame: RUNNING });
      const after = scope.windowBy("count", column, what, [], { order, frame: FOLLOWING });
      const nameOf = (n: Node): string => (n as Extract<Node, { k: "col" }>).name;
      const last = scope.windowBy("max", column, what, [nameOf(before)]);
      const lastRow = scope.windowBy("min", nameOf(rows), what, [nameOf(before)]);
      const next = scope.windowBy("max", column, what, [nameOf(after)]);
      const nextRow = scope.windowBy("max", nameOf(rows), what, [nameOf(after)]);
      const span = (top: Node, bottom: Node): Node => cast(arith("sub", top, bottom), "float64");
      const line = arith("add", last, arith("div", arith("mul", arith("sub", next, last), span(rows, lastRow)), span(nextRow, lastRow)));
      const out = when(
        [
          [unary("is_not_null", here), here],
          [compare("eq", before, litNode(0n)), litNode(null)],
          [compare("eq", after, litNode(0n)), litNode(null)],
        ],
        line,
      );
      return found === "float32" ? cast(out, "float32") : out;
    },
    name: inner.name,
    hasAgg: false,
  };
}

// ---- the plan ------------------------------------------------------------------------

/** The sort keys `order` as the names of `items` that keep their columns unchanged; null when one does not. */
export function carriedBy(order: readonly SortKey[] | null, items: readonly (readonly [string, Node])[]): SortKey[] | null {
  if (order === null) {
    return null;
  }
  const out: SortKey[] = [];
  for (const key of order) {
    const item = items.find(([, node]) => same(node, colNode(key.column)));
    if (item === undefined) {
      return null;
    }
    out.push({ ...key, column: item[0] });
  }
  return out;
}

/**
 * The windows of `wins` grouped by layer: a window is one layer above the
 * greatest layer of the windows whose columns it names, and layer one when
 * it names none.
 */
function layers(wins: readonly (readonly [string, Window])[]): [string, Window][][] {
  const layerOf = new Map<string, number>();
  const out: [string, Window][][] = [];
  for (const [name, win] of wins) {
    const named = [win.arg, ...win.partitionBy, ...win.orderBy.map((k) => k.column)];
    const level = 1 + Math.max(0, ...named.map((n) => layerOf.get(n as string) ?? 0));
    layerOf.set(name, level);
    while (out.length < level) {
      out.push([]);
    }
    (out[level - 1] as [string, Window][]).push([name, win]);
  }
  return out;
}

/**
 * `base` with the argument columns, then the windows, of `windows`
 * appended: one projection for the argument columns, and one for each layer
 * of windows.
 */
export function windowed(base: Plan, windows: Windows): Plan {
  let plan = base;
  const keep = (): [string, Item][] => columnsOf(plan).map((c) => [c, colNode(c)]);
  if (windows.pre.length > 0) {
    plan = { k: "project", child: plan, items: [...keep(), ...windows.pre] };
  }
  for (const layer of layers(windows.wins)) {
    plan = { k: "project", child: plan, items: [...keep(), ...layer] };
  }
  return plan;
}

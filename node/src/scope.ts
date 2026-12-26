// What an expression of a lazy frame is lowered against, and the type rules
// the lowering reads: komira's polars-shaped Python frame's
// (python/komira/pl/_scope.py and _types.py), rule for rule.
//
// An Expr names its columns but no frame. A verb lowers it against the frame
// it is given: a Scope holds that frame's output fields, as the plan encoder
// derives them (plan_tree.ts), so the lowerings that depend on a type read
// it here. A scope is of one of four kinds:
//
// - a row scope, the scope of an aggregate's argument and of a sort or group
//   key: a column is read as it is, and an aggregate or a window is refused;
// - an aggregate scope (a `select` of aggregates): each aggregate is gathered
//   under a name of its own, and the expression above it reads that name. A
//   column outside an aggregate, or a window, makes the select a broadcast:
//   Broadcast is thrown, and the select lowers its items again in a window
//   scope;
// - a grouped scope (`groupBy().agg()`): as an aggregate scope, but a column
//   outside an aggregate, or a window, is refused, as polars would give a
//   list;
// - a window scope (`filter`, `withColumns`, a `select` of row values): an
//   aggregate is a window over the partition of the enclosing `over()`, the
//   whole frame when there is none (a broadcast), and `rank`, the `cum` and
//   `rolling` functions, `shift`, `diff` and the fills are windows too. Each
//   window is gathered into a Windows, which the verb builds into the plan
//   (window.ts, `windowed`).
//
// The types are polars' where the engine can give them. The engine evaluates
// a CASE only into INT64, FLOAT64 or STRING, with every branch of that type,
// and casts among INT32, INT64, FLOAT32 and FLOAT64, so an expression of
// several branches is computed in its work type and cast once to polars'
// type when that is INT32 or FLOAT32 (`caseOf`). A number that is an integer
// literal is "dynamic", as in polars: it takes the type of the column beside
// it, and alone it is an Int32 (a float literal a Float64).

import { UnsupportedOperation } from "./errors.ts";
import {
  aggField,
  cast,
  col as colNode,
  columnRefs,
  compare,
  exprField,
  isPredicate,
  litNode,
  same,
  unknownColumn,
  when,
  type Agg,
  type CastTarget,
  type Field,
  type Node,
  type SortKey,
  type Window,
  type WindowFrame,
  type WindowFunc,
} from "./plan_tree.ts";
import { windowField } from "./plan_window.ts";
import { arrowName } from "./plan_wire.ts";

// ---- the types the lowering reads (python/komira/pl/_types.py) ---------------------

/** The kind of an integer literal that fits an Int32, and of a float literal: dynamic, as polars types them. */
export const DYN_INT = "dyn_int";
export const DYN_FLOAT = "dyn_float";
/** The kind of a NULL literal. */
export const NULL = "null";
/** The four numeric types the engine computes in or casts among. */
export const NUM4: ReadonlySet<string> = new Set(["int32", "int64", "float32", "float64"]);
/** Those, and the dynamic literals. */
export const NUMBERS: ReadonlySet<string> = new Set([...NUM4, DYN_INT, DYN_FLOAT]);
/** The integers narrower than Int32, and UInt32, which a cast widens. */
export const SMALL_INTEGERS: ReadonlySet<string> = new Set(["int8", "int16", "uint8", "uint16", "uint32"]);
/** The string types. */
export const STRINGS: ReadonlySet<string> = new Set(["string", "large_string", "utf8_view"]);

const INT32_MIN = -(2n ** 31n);
const INT32_END = 2n ** 31n;

/** The type of `node` as the lowering reads it: a dynamic literal, a null, or the Arrow type the engine derives. */
export function kind(node: Node, scope: Scope): string {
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
    if (typeof v === "object" && "float" in v) {
      return DYN_FLOAT;
    }
  }
  return scope.arrowType(node);
}

/** (work type, polars' result type) of numbers of the types `kinds`. */
export function numericTypes(kinds: readonly string[]): [string, string] {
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

/**
 * (work type, polars' result type) of a CASE whose branches have the types
 * `kinds`; UnsupportedOperation when the engine cannot compute it.
 */
export function caseTypes(kinds: readonly string[], verb: string): [string, string] {
  const present = kinds.filter((k) => k !== NULL);
  if (present.length === 0) {
    throw new UnsupportedOperation(`${verb}: every branch is null; give one branch a value`);
  }
  if (present.every((k) => STRINGS.has(k))) {
    return ["string", "string"];
  }
  if (present.some((k) => STRINGS.has(k)) && present.every((k) => STRINGS.has(k) || NUMBERS.has(k))) {
    throw new UnsupportedOperation(`${verb}: the branches mix strings and numbers; cast them to one type first`);
  }
  for (const k of present) {
    if (!NUMBERS.has(k)) {
      throw new UnsupportedOperation(
        `${verb}: a branch of type ${k} is not supported yet; the branches must be numbers (int32, int64, float32, float64) or strings`,
      );
    }
  }
  return numericTypes(present);
}

/** `node`, of type `k`, as a value of the work type `work` (int64, float64 or string); a null is one of every number, and is cast to a string. */
export function toWork(node: Node, k: string, work: string): Node {
  if (k === work) {
    return node;
  }
  if (k === NULL) {
    return work === "string" ? cast(node, "string") : node;
  }
  if (k === DYN_INT && work === "float64") {
    return litNode({ float: Number((node as Extract<Node, { k: "lit" }>).value as bigint) });
  }
  // A literal is already of the work type its own kind gives, and so is any value of a string CASE.
  if (k === DYN_INT || k === DYN_FLOAT || work === "string") {
    return node;
  }
  return cast(node, work as CastTarget);
}

/** `node`, computed in `work`, as polars' type `final`. */
export function finish(node: Node, work: string, final: string): Node {
  return work === final ? node : cast(node, final as CastTarget);
}

/** An Int32 or Float32 value as Int64 or Float64; any other node itself. */
export function wide(node: Node, k: string): Node {
  if (k === "int32") {
    return cast(node, "int64");
  }
  if (k === "float32") {
    return cast(node, "float64");
  }
  return node;
}

/** A boolean value as a predicate: itself when it is one, else compared with true. */
export function isTrue(node: Node): Node {
  return isPredicate(node) ? node : compare("eq", node, litNode(true));
}

/**
 * A CASE of `cases` ((predicate, value) pairs) and `otherwise`, every value
 * computed in the work type and the whole cast to polars' type
 * (python/komira/pl/_expr.py, `_case`).
 */
export function caseOf(cases: readonly (readonly [Node, Node])[], otherwise: Node, scope: Scope, verb: string): Node {
  const values = [...cases.map(([, v]) => v), otherwise];
  const kinds = values.map((v) => kind(v, scope));
  const [work, final] = caseTypes(kinds, verb);
  const worked = values.map((v, i) => toWork(v, kinds[i] as string, work));
  const built = when(
    cases.map(([c], i) => [c, worked[i] as Node] as const),
    worked[worked.length - 1] as Node,
  );
  return finish(built, work, final);
}

/** The sum of each input type: [the type it is summed as, or null for itself; polars' type]. */
export const SUMS: Readonly<Record<string, readonly [CastTarget | null, string]>> = {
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

// ---- the windows a row-wise verb gathers (python/komira/pl/_scope.py) -----------------------

/** The window function of each aggregate a window computes. */
const WINDOW_OF: Readonly<Record<string, WindowFunc>> = { sum: "sum", mean: "avg", min: "min", max: "max", count: "count" };

/** The argument types the engine's SUM, AVG, MIN and MAX windows read. */
export const WINDOW_ARGS: ReadonlySet<string> = new Set(["int8", "int16", "int32", "int64", "float64"]);

/** polars' name of each aggregate no window computes. */
const POLARS_NAME: Readonly<Record<string, string>> = {
  count_distinct: "nUnique",
  median: "median",
  stddev_samp: "std",
  var_samp: "var",
};

/** Thrown in an aggregate scope when an expression reads a column outside an aggregate, or a window: the select is a broadcast. */
export class Broadcast extends Error {}

/**
 * The columns the expressions of one row-wise verb need beside the frame's:
 * an argument computed into a column of its own (`pre`), computed over the
 * frame, and a window (`wins`), computed over the frame and `pre`. A window
 * may name, as its argument, partition key or order key, the column of an
 * earlier window, which `windowed` then computes one layer above it.
 * `fields` are the frame's, then theirs, so that an expression over any of
 * them is typed; `order` is the frame's sort keys, or null.
 */
export class Windows {
  readonly fields: Field[];
  readonly order: readonly SortKey[] | null;
  readonly pre: [string, Node][] = [];
  readonly wins: [string, Window][] = [];
  readonly #taken: Set<string>;
  readonly #frame: number;
  readonly #verb: string;

  constructor(fields: readonly Field[], order: readonly SortKey[] | null, verb: string) {
    this.fields = [...fields];
    this.#frame = fields.length;
    this.order = order;
    this.#verb = verb;
    this.#taken = new Set(fields.map((f) => f.name as string));
  }

  #slot(base: string): string {
    let name = `${base}_${this.pre.length + this.wins.length}`;
    while (this.#taken.has(name)) {
      name = "_" + name;
    }
    this.#taken.add(name);
    return name;
  }

  /** Keeps the names of gathered columns apart from `names` too. */
  reserve(names: Iterable<string>): void {
    for (const n of names) {
      this.#taken.add(n);
    }
  }

  /**
   * The name of a column that holds `node`: a column of the frame's own, or
   * an argument column computed for it. A node that reads a window's column
   * is refused: a window of a window's value is not supported.
   */
  column(node: Node): string {
    const windowed = new Set(this.wins.map(([name]) => name));
    if (columnRefs(node).some((ref) => windowed.has(ref))) {
      throw new UnsupportedOperation(
        `${this.#verb}: a window over the result of another window is not supported; compute the inner one with withColumns(...) first`,
      );
    }
    if (node.k === "col") {
      return node.name;
    }
    const done = this.pre.find(([, n]) => same(n, node));
    if (done !== undefined) {
      return done[0];
    }
    const name = this.#slot("__komira_arg");
    const at = this.#frame + this.pre.length;
    const f = exprField(node, this.fields.slice(0, at));
    f.name = name;
    this.fields.splice(at, 0, f);
    this.pre.push([name, node]);
    return name;
  }

  /** A reference to the column of the window `win`; one column for windows that are the same. */
  window(win: Window): Node {
    const done = this.wins.find(([, w]) => same(w, win));
    if (done !== undefined) {
      return colNode(done[0]);
    }
    const name = this.#slot("__komira_win");
    this.fields.push(windowField(name, win, this.fields));
    this.wins.push([name, win]);
    return colNode(name);
  }
}

/** What a scope's window reads beyond its function: its order, frame and row offset. */
export interface WindowShape {
  readonly order?: readonly SortKey[];
  readonly frame?: WindowFrame | null;
  readonly offset?: number;
}

/** The kind of a scope. */
export type ScopeMode = "row" | "aggregates" | "grouped";

/** The scope an expression is lowered in: the columns of one frame, and what the verb gathers. */
export class Scope {
  readonly #fields: readonly Field[];
  readonly #columns: readonly string[];
  readonly #verb: string;
  readonly #aggregates: [string, Agg][] | null;
  readonly #grouped: boolean;
  readonly #taken: Set<string>;
  readonly #windows: Windows | null;
  /** The partition keys and the order keys (or null) of the enclosing over(), or null. */
  readonly #over: readonly [readonly string[], readonly SortKey[] | null] | null;

  constructor(
    fields: readonly Field[],
    verb: string,
    mode: ScopeMode = "row",
    windows: Windows | null = null,
    over: readonly [readonly string[], readonly SortKey[] | null] | null = null,
  ) {
    this.#fields = fields;
    this.#columns = fields.map((f) => f.name as string);
    this.#verb = verb;
    this.#aggregates = mode === "row" ? null : [];
    this.#grouped = mode === "grouped";
    this.#taken = new Set(this.#columns);
    this.#windows = windows;
    this.#over = over;
  }

  /** The verb that lowers the expression, for a message. */
  get verb(): string {
    return this.#verb;
  }

  /** The aggregates gathered so far, each under its own name. */
  get aggregates(): readonly (readonly [string, Agg])[] {
    return this.#aggregates ?? [];
  }

  /** Keeps the names of gathered aggregates and windows apart from `names` too. */
  reserve(names: Iterable<string>): void {
    for (const n of names) {
      this.#taken.add(n);
    }
    this.#windows?.reserve(names);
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

  #field(node: Node): Field {
    if (this.#aggregates !== null) {
      return exprField(
        node,
        this.#aggregates.map(([slot, agg]) => aggField(slot, agg, this.#fields)),
      );
    }
    return exprField(node, this.#windows?.fields ?? this.#fields);
  }

  /**
   * The name of the Arrow type the engine derives for `node`: over the
   * frame's columns and the columns gathered for windows, or, in a scope
   * that gathers aggregates, over the aggregates gathered so far.
   */
  arrowType(node: Node): string {
    return arrowName((this.#field(node).arrow_type_id as number | undefined) ?? 0);
  }

  /** The time zone of a timestamp `node`; '' for none. */
  zone(node: Node): string {
    return (this.#field(node).tz as string | undefined) ?? "";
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

  /**
   * A reference to the aggregate `agg` of an expression named `name`:
   * gathered under a slot of its own in a scope that gathers aggregates; a
   * window over the partition of the enclosing `over()` (the whole frame
   * when there is none) in a window scope; refused in a row scope.
   */
  aggregate(agg: Agg, name: string): Node {
    if (this.#aggregates !== null) {
      let slot = `__komira_agg_${this.#aggregates.length}`;
      while (this.#taken.has(slot)) {
        slot = "_" + slot;
      }
      this.#taken.add(slot);
      this.#aggregates.push([slot, agg]);
      return colNode(slot);
    }
    const windows = this.#needWindows(`the aggregate of '${name}'`);
    const func = WINDOW_OF[agg.func];
    if (func === undefined) {
      throw new UnsupportedOperation(
        `${this.#verb}: ${POLARS_NAME[agg.func] as string}() of '${name}' over rows (a window) is not supported: ` +
          "the plan has no window function for it; aggregate it in groupBy().agg(...) and join the result",
      );
    }
    const [first] = agg.args;
    if (first !== undefined && func !== "count") {
      const found = this.arrowType(first);
      if (!WINDOW_ARGS.has(found)) {
        throw new UnsupportedOperation(
          `${this.#verb}: ${agg.func}() of '${name}' over rows (a window) of type ${found} is not supported; ` +
            "the window reads int8 to int64 and float64",
        );
      }
    }
    const arg = windows.column(first ?? litNode(1n));
    return windows.window(windowOf(func, arg, this.#partition(), {}));
  }

  #partition(): readonly string[] {
    return this.#over?.[0] ?? [];
  }

  #needWindows(what: string): Windows {
    if (this.#windows !== null) {
      return this.#windows;
    }
    if (this.#grouped) {
      throw new UnsupportedOperation(
        `${this.#verb}: ${what} is a window, which is not supported inside groupBy().agg(); compute it with withColumns(...) first`,
      );
    }
    if (this.#aggregates !== null) {
      throw new Broadcast();
    }
    throw new UnsupportedOperation(`${this.#verb}: ${what} is a window inside an aggregate or a sort key, which is not supported`);
  }

  /** The scope of the expression `over(keys, orderBy)` wraps: its aggregates and windows are computed per partition of `keys`. */
  partitioned(keys: readonly string[], order: readonly SortKey[] | null): Scope {
    const windows = this.#needWindows("over()");
    if (this.#over !== null) {
      throw new UnsupportedOperation(`${this.#verb}: over() inside over() is not supported`);
    }
    for (const key of keys) {
      this.column(key);
    }
    for (const key of order ?? []) {
      this.column(key.column);
    }
    return new Scope(this.#fields, this.#verb, "row", windows, [keys, order]);
  }

  /**
   * A reference to the window `func` of `arg` (a node, or null for a
   * ranking) over the partition of the enclosing `over()`, ordered, framed
   * and offset as `shape` says.
   */
  window(func: WindowFunc, arg: Node | null, what: string, shape: WindowShape = {}): Node {
    const windows = this.#needWindows(what);
    const column = arg === null ? null : windows.column(arg);
    return windows.window(windowOf(func, column, this.#partition(), shape));
  }

  /** The name of a column that holds `node`, computed into one when it is not a column of the frame. */
  named(node: Node, what: string): string {
    return this.#needWindows(what).column(node);
  }

  /**
   * A reference to the window `func` of the column `column` (of the frame,
   * or of an earlier window) over the partition of the enclosing `over()`
   * and of the columns `extra`, the columns of earlier windows.
   */
  windowBy(func: WindowFunc, column: string, what: string, extra: readonly string[] = [], shape: WindowShape = {}): Node {
    const windows = this.#needWindows(what);
    return windows.window(windowOf(func, column, [...this.#partition(), ...extra], shape));
  }

  /** `node` as a window's order key, its nulls last: a column of its own, computed into one when it is not a column. */
  sortKey(node: Node, what: string, descending: boolean): SortKey {
    return { column: this.#needWindows(what).column(node), descending, nullsFirst: false };
  }

  /**
   * The order a running or rolling window reads its rows in: the `orderBy`
   * of the enclosing `over()`, else the frame's sort.
   */
  order(what: string): readonly SortKey[] {
    const windows = this.#needWindows(what);
    const given = this.#over?.[1] ?? null;
    if (given !== null) {
      return given;
    }
    if (windows.order === null) {
      throw new UnsupportedOperation(
        `${this.#verb}: ${what} reads the rows in order, and a plan promises no row order unless it is sorted; ` +
          "sort(...) the frame first, or give the order with .over({ orderBy })",
      );
    }
    return windows.order;
  }
}

function windowOf(func: WindowFunc, arg: string | null, partitionBy: readonly string[], shape: WindowShape): Window {
  return {
    k: "window",
    func,
    arg,
    offset: shape.offset ?? 0,
    partitionBy: [...partitionBy],
    orderBy: [...(shape.order ?? [])],
    frame: shape.frame ?? null,
  };
}

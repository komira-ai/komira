// LazyDataFrame, the lazy frame in the shape of nodejs-polars, its readers
// scanParquet, scanCsv and scanNdjson, and LazyGroupBy
// (docs/design/sql_frontend.md, slice 11).
//
// What the readers read, local files and objects of a store, is scan.ts's;
// the plans of `unique`, `dropNulls`, `unpivot` and `concat` are reshape.ts's
// and the row order below is order.ts's.
//
// A frame joined with another (join.ts), or a concat of frames, reads the
// sources of all: `collect()` reads each source once, a path read two ways
// being refused, and lowers the other frame's verbs as its own. A sink (sink.ts) runs the plan at once and
// writes its rows to a file through the same door, with a write target in the
// envelope.
//
// A frame is a reader and the verbs called on it since, and runs nothing: a
// verb checks its arguments, a wrong type being a TypeError and a wrong value
// a RangeError at once, and returns a new frame. `collect()` reads the
// source's schema through libkomira (the schema of one Parquet file, the
// source of the files a glob or a directory names, or the binding of a CSV or
// NDJSON file), lowers each verb against the columns of the frame before it,
// as komira's polars-shaped Python frame does at each verb
// (python/komira/pl/_frame.py), encodes the plan as a
// `komira.plan.v1.WirePlanEnvelope` (plan_tree.ts, plan_wire.ts) and runs it
// through the plan door, `komira_plan_stream_run` under a run handle, which
// answers a Result. No SQL text is made anywhere on this path. So a column
// the frame lacks, or an expression of a type its verb does not take, rejects
// `collect()`.
//
// Row order, as the Python frame keeps it: `sort` makes a frame ordered;
// `filter`, `withColumns` and `select` keep it ordered when every sort key
// reaches their output unchanged, and so do `head` and `limit`. The plan's
// root stays the sort: a filter goes below it, and a projection too when it
// keeps every key under its own name; over a limit, the sort is written
// again on top. An aggregate and a join make the frame unordered. A verb whose
// expressions hold windows (window.ts) builds them over the plan below the
// sort, and sorts again on top when its outputs keep every key.

import { definitionOf } from "./credentials.ts";
import { KomiraError, UnsupportedOperation } from "./errors.ts";
import { Expr, col as colExpr, exprParts, lenExpr } from "./expr.ts";
import { sourceOf, type FileSource } from "./files.ts";
import { joinPlan, joinSpec, type JoinOptions } from "./join.ts";
import { callAsync } from "./native.ts";
import { describe, optionsOf } from "./options.ts";
import { filterOf, projectOf, rowVerb, sortNode, unsorted, withColumnsOf, type State } from "./order.ts";
import {
  cast,
  col as colNode,
  columnRefs,
  columnsOf,
  envelope,
  planFields,
  same,
  type Item,
  type Node,
  type Plan,
  type SortKey,
  type WriteTarget,
} from "./plan_tree.ts";
import { encode, type Message } from "./plan_wire.ts";
import {
  concatOptions,
  concatPlan,
  dropNullsNames,
  dropNullsState,
  uniquePlan,
  uniqueSpec,
  unpivotPlan,
  unpivotSpec,
  type ColumnSelection,
  type ConcatOptions,
  type UniqueKeep,
  type UniqueOptions,
  type UnpivotOptions,
} from "./reshape.ts";
import { resultOf, type Result } from "./result.ts";
import {
  csvScan,
  ndjsonScan,
  parquetScan,
  readSource,
  type Scan,
  type ScanCsvOptions,
  type ScanNdjsonOptions,
  type ScanParquetOptions,
  type ScanPath,
  type ScanSpec,
  type SourceReader,
} from "./scan.ts";
import { Broadcast, Scope, Windows } from "./scope.ts";
import { defaultSessionOf, sessionCalls, type Session } from "./session.ts";
import { csvTarget, ndjsonTarget, parquetTarget, type SinkCsvOptions, type SinkNdJsonOptions, type SinkParquetOptions } from "./sink.ts";
import { carriedBy, windowed } from "./window.ts";

// ---- the arguments of the verbs ----------------------------------------------------------

/** `items` flattened one level, each a string (a column) or an Expr. */
function exprsOf(verb: string, items: readonly unknown[]): Expr[] {
  return items.flat().map((item) => {
    if (item instanceof Expr) {
      return item;
    }
    if (typeof item === "string") {
      return colExpr(item);
    }
    throw new TypeError(`${verb} takes column names and expressions, not ${describe(item)}`);
  });
}

/** The output names of `items`, each once besides `taken`: a RangeError names the first given twice. */
function uniqueNames(verb: string, items: readonly Expr[], taken: readonly string[] = []): string[] {
  const names = items.map((e) => exprParts(e).name);
  names.forEach((name, i) => {
    if (taken.includes(name) || names.indexOf(name) !== i) {
      throw new RangeError(
        `${verb}: the output name '${name}' is produced more than once; give each expression a name of its own with .alias(...)`,
      );
    }
  });
  return names;
}

/** An int literal that is a column of its own is an Int32, as polars types `lit(1)`. */
function columnLiteral(node: Node): Node {
  const v = node.k === "lit" ? node.value : null;
  return typeof v === "bigint" && v >= -(2n ** 31n) && v < 2n ** 31n ? cast(node, "int32") : node;
}

/** The plan of `names` and their lowered `nodes` over the aggregates `scope` gathered, grouped by `keys`: the aggregate alone when the nodes are its slots, else a projection over it. */
function aggregatePlan(child: Plan, keys: readonly string[], names: readonly string[], nodes: readonly Node[], scope: Scope): Plan {
  const aggs = scope.aggregates;
  if (same(nodes, aggs.map(([slot]) => colNode(slot)))) {
    return { k: "aggregate", child, keys, aggs: aggs.map(([, agg], i) => [names[i] as string, agg] as const) };
  }
  return {
    k: "project",
    child: { k: "aggregate", child, keys, aggs },
    items: [...keys.map((k) => [k, colNode(k)] as const), ...names.map((n, i) => [n, nodes[i] as Node] as const)],
  };
}

/** A count of rows a verb takes: a whole number, TypeError otherwise; a negative one is refused. */
function countOf(verb: string, what: string, value: unknown): number {
  if (typeof value !== "number" || !Number.isSafeInteger(value)) {
    throw new TypeError(`${verb}: ${what} must be a whole number, not ${typeof value === "number" ? String(value) : describe(value)}`);
  }
  if (value < 0) {
    throw new UnsupportedOperation(`${verb}: a negative ${what} counts from the end of the frame, which is not supported`);
  }
  return value;
}

/** One value of a sort option for each of `count` keys: a boolean for all, or an array of one each. */
function perKey(what: string, value: unknown, count: number): boolean[] {
  if (value === undefined || typeof value === "boolean") {
    return Array<boolean>(count).fill(value ?? false);
  }
  if (!Array.isArray(value) || !value.every((v) => typeof v === "boolean")) {
    throw new TypeError(`sort: ${what} must be a boolean or an array of booleans`);
  }
  if (value.length !== count) {
    throw new RangeError(`sort: ${what} has ${value.length} values for ${count} sort columns`);
  }
  return [...(value as boolean[])];
}

/** Whether `value` is an options object rather than a column, an Expr or an array of them. */
function isOptions(value: unknown): boolean {
  return typeof value === "object" && value !== null && !Array.isArray(value) && !(value instanceof Expr);
}

/** The arguments of `sort`, given as arguments, as `by` and an options object, or as one options object. */
function sortArgs(args: readonly unknown[]): Record<string, unknown> {
  const [first, second] = args;
  const both = new TypeError("sort takes its options as arguments or in one object, not both");
  if (isOptions(first)) {
    if (args.slice(1).some((a) => a !== undefined)) {
      throw both;
    }
    return optionsOf("the sort options", first, ["by", "descending", "nullsLast", "maintainOrder"]);
  }
  if (isOptions(second)) {
    if (args.slice(2).some((a) => a !== undefined)) {
      throw both;
    }
    return { ...optionsOf("the sort options", second, ["descending", "nullsLast", "maintainOrder"]), by: first };
  }
  return { by: first, descending: second, nullsLast: args[2], maintainOrder: args[3] };
}

/** A scope of the frame's columns that gathers windows, and its windows: the scope of a filter's, a select's and a withColumns' expressions. */
function rowsScope(state: State, verb: string, names: readonly string[]): [Scope, Windows] {
  const fields = planFields(state.plan);
  const windows = new Windows(fields, state.order, verb);
  const scope = new Scope(fields, verb, "row", windows);
  scope.reserve(names);
  return [scope, windows];
}

/**
 * The state of `build(plan)` over the frame's plan below its sort with the
 * columns `windows` gathered: ordered when the outputs `items` keep every
 * sort key, sorted again on top.
 */
function windowedState(state: State, windows: Windows, build: (plan: Plan) => Plan, items: readonly (readonly [string, Node])[]): State {
  const plan = build(windowed(unsorted(state.plan), windows));
  const keys = carriedBy(state.order, items);
  return keys === null ? { plan, order: null } : { plan: sortNode(plan, keys), order: keys };
}

const gathered = (windows: Windows): boolean => windows.pre.length > 0 || windows.wins.length > 0;

// ---- LazyDataFrame -----------------------------------------------------------------

/** The options of `collect`. */
export interface CollectOptions {
  /** Cancels the run when it aborts: `collect()` then rejects with a KomiraError whose status is the cancelled one (-6). */
  readonly signal?: AbortSignal | undefined;
  /** Called as `progress(done, total)` with the plan's segments done while it runs; one that throws cancels the run. */
  readonly progress?: ((done: number, total: number) => void) | undefined;
}

/** The columns a frame is sorted by: a name, an Expr naming a column, or an array of them. */
export type SortBy = string | Expr | readonly (string | Expr)[];

/** The options of `sort`, in the shape of nodejs-polars. */
export interface SortOptions {
  /** Whether the keys sort from the largest value: one boolean for every key, or one per key; false when undefined. */
  readonly descending?: boolean | readonly boolean[] | undefined;
  /** Whether the nulls of the keys come last: one boolean for every key, or one per key; false (nulls first) when undefined. */
  readonly nullsLast?: boolean | readonly boolean[] | undefined;
  /** Whether tied rows keep their input order: true is refused, as no sort of a plan is stable. */
  readonly maintainOrder?: boolean | undefined;
}

/** What a step reads beside the state of the frame it is called on: the state of a frame joined into it. */
interface Context {
  stateOf(frame: LazyDataFrame): State;
}

type Step = (state: State, context: Context) => State;

/** What a frame is: its reader, its session, its verbs and the frames joined into it. */
interface Internals {
  readonly scan: ScanSpec;
  readonly session: Session | null;
  readonly steps: readonly Step[];
  /** Each frame joined into it, with the verb that took it. */
  readonly joined: readonly (readonly [verb: string, frame: LazyDataFrame])[];
}

let construct: (inside: Internals) => LazyDataFrame;
let internals: (frame: LazyDataFrame) => Internals;

/**
 * A lazy frame in the shape of nodejs-polars: a reader and the verbs called on
 * it, run by `collect()`. Made by `scanParquet`, `scanCsv` and `scanNdjson`
 * and by the verbs of a frame; every verb returns a new frame and runs
 * nothing.
 */
export class LazyDataFrame {
  readonly #inside: Internals;

  static {
    construct = (inside) => new LazyDataFrame(inside);
    internals = (frame) => frame.#inside;
  }

  private constructor(inside: Internals) {
    this.#inside = inside;
  }

  #then(step: Step, joined: Internals["joined"] = []): LazyDataFrame {
    const inside = this.#inside;
    return new LazyDataFrame({ ...inside, steps: [...inside.steps, step], joined: [...inside.joined, ...joined] });
  }

  /**
   * The rows for which `predicate` is true (a null is not true): an Expr, or a
   * string naming a boolean column. A predicate of another type rejects
   * `collect()` with a TypeError. An aggregate in the predicate is over the
   * whole frame (or the partitions of its `over(...)`), as polars broadcasts
   * it. A sorted frame stays sorted.
   */
  filter(predicate: Expr | string): LazyDataFrame {
    if (!(predicate instanceof Expr) && typeof predicate !== "string") {
      throw new TypeError(`filter takes an expression or a column name, not ${describe(predicate)}`);
    }
    const { lower } = exprParts(predicate instanceof Expr ? predicate : colExpr(predicate));
    return this.#then((state) => {
      const [scope, windows] = rowsScope(state, "filter", []);
      const node = scope.predicate(lower(scope), "filter");
      if (gathered(windows)) {
        const out = columnsOf(state.plan).map((c) => [c, colNode(c)] as const);
        return windowedState(state, windows, (p) => ({ k: "project", child: filterOf(p, node), items: out }), out);
      }
      return rowVerb(state, filterOf(state.plan, node));
    });
  }

  /**
   * A frame of the given columns and expressions, in order, each under
   * polars' output name: column names, Exprs, or arrays of them. A select of
   * aggregates only is one row; an aggregate beside a value of each row is
   * broadcast over the rows (a window over the whole frame, or over the
   * partitions of its `over(...)`). A sorted frame stays sorted when every
   * sort key is selected as it is.
   */
  select(...columns: (string | Expr | (string | Expr)[])[]): LazyDataFrame {
    const items = exprsOf("select", columns);
    if (items.length === 0) {
      throw new RangeError("select needs at least one column or expression");
    }
    const names = uniqueNames("select", items);
    const parts = items.map(exprParts);
    return this.#then((state) => {
      if (parts.some((p) => p.hasAgg)) {
        const scope = new Scope(planFields(state.plan), "select", "aggregates");
        scope.reserve(names);
        try {
          return { plan: aggregatePlan(unsorted(state.plan), [], names, parts.map((p) => p.lower(scope)), scope), order: null };
        } catch (e) {
          if (!(e instanceof Broadcast)) {
            throw e;
          }
        }
      }
      const [scope, windows] = rowsScope(state, "select", names);
      const nodes = parts.map((p) => columnLiteral(p.lower(scope)));
      if (!nodes.some((n) => columnRefs(n).length > 0)) {
        throw new UnsupportedOperation("select: an expression of literals only has no rows of the frame to give it");
      }
      const items = names.map((n, i) => [n, nodes[i] as Node] as const);
      if (gathered(windows)) {
        return windowedState(state, windows, (p) => ({ k: "project", child: p, items }), items);
      }
      return rowVerb(state, projectOf(state.plan, items));
    });
  }

  /**
   * The frame with each expression (column names, Exprs, or arrays of them)
   * as a column under polars' output name: in place of the column of that
   * name, else after the frame's columns, in order. No expression is the
   * frame itself. An aggregate is broadcast over the rows (a window over the
   * whole frame, or over the partitions of its `over(...)`). A sorted frame
   * stays sorted when no sort key is replaced.
   */
  withColumns(...columns: (string | Expr | (string | Expr)[])[]): LazyDataFrame {
    const items = exprsOf("withColumns", columns);
    if (items.length === 0) {
      return this;
    }
    const names = uniqueNames("withColumns", items);
    const parts = items.map(exprParts);
    return this.#then((state) => {
      const [scope, windows] = rowsScope(state, "withColumns", names);
      const derived = parts.map((p, i) => [names[i] as string, columnLiteral(p.lower(scope))] as const);
      if (gathered(windows)) {
        const byName = new Map(derived);
        const columns = columnsOf(state.plan);
        const out = [
          ...columns.map((c) => [c, byName.get(c) ?? colNode(c)] as const),
          ...derived.filter(([n]) => !columns.includes(n)),
        ];
        return windowedState(state, windows, (p) => ({ k: "project", child: p, items: out }), out);
      }
      return rowVerb(state, withColumnsOf(state.plan, derived));
    });
  }

  /**
   * The frame sorted by the columns `by`, names or `col(name)`, the first
   * key first, in the shape of nodejs-polars: `sort(by, descending,
   * nullsLast, maintainOrder)`, `sort(by, { descending, nullsLast })` or
   * `sort({ by, descending, nullsLast })`. Each key is ascending unless
   * `descending`, and its nulls come first unless `nullsLast` (polars'
   * default), each one boolean for every key or an array of one per key.
   * Ties come out in no order: `maintainOrder` true is refused, as no sort
   * of a plan is stable. Sorting a sorted frame replaces its order. A key
   * that is an expression and not a column rejects `collect()`; sort by it
   * after adding it with `withColumns`.
   */
  sort(by: SortBy, descending?: boolean | readonly boolean[] | SortOptions, nullsLast?: boolean | readonly boolean[], maintainOrder?: boolean): LazyDataFrame;
  sort(options: SortOptions & { readonly by: SortBy }): LazyDataFrame;
  sort(...args: unknown[]): LazyDataFrame {
    const o = sortArgs(args);
    const list: readonly unknown[] = Array.isArray(o["by"]) ? o["by"] : [o["by"]];
    if (list.length === 0) {
      throw new RangeError("sort needs at least one column");
    }
    const keys = list.map((item) => {
      if (typeof item === "string") {
        return exprParts(colExpr(item));
      }
      if (!(item instanceof Expr)) {
        throw new TypeError(`sort takes column names and col(...), not ${describe(item)}`);
      }
      return exprParts(item);
    });
    const down = perKey("descending", o["descending"], keys.length);
    const last = perKey("nullsLast", o["nullsLast"], keys.length);
    const maintain = o["maintainOrder"];
    if (maintain !== undefined && typeof maintain !== "boolean") {
      throw new TypeError("sort: maintainOrder must be a boolean");
    }
    if (maintain === true) {
      throw new UnsupportedOperation(
        "sort: maintainOrder true keeps tied rows in input order, and no sort of a plan is stable; sort by more columns to break the ties",
      );
    }
    return this.#then((state) => {
      const scope = new Scope(planFields(state.plan), "sort");
      const order = keys.map((key, i): SortKey => {
        const node = key.hasAgg ? null : key.lower(scope);
        if (node === null || node.k !== "col") {
          throw new UnsupportedOperation(
            `sort: sorting by the expression '${key.name}' is not supported; add it with withColumns(...) and sort by its name`,
          );
        }
        return { column: node.name, descending: down[i] as boolean, nullsFirst: !(last[i] as boolean) };
      });
      return { plan: sortNode(unsorted(state.plan), order), order };
    });
  }

  /**
   * The first `n` rows (5 when undefined) of a sorted frame, in its order;
   * of a frame that is not sorted, some `n` rows. `n` is a whole number: 0
   * gives no rows, and one past the frame's length all of them; a negative
   * one is refused.
   */
  head(n: number = 5): LazyDataFrame {
    const count = countOf("head", "n", n);
    return this.#then((state) => ({ plan: { k: "limit", child: state.plan, n: count, offset: 0 }, order: state.order }));
  }

  /** The same as `head`. */
  limit(n: number = 5): LazyDataFrame {
    const count = countOf("limit", "n", n);
    return this.#then((state) => ({ plan: { k: "limit", child: state.plan, n: count, offset: 0 }, order: state.order }));
  }

  /**
   * The rows with no null in the columns `subset` (names, or arrays of
   * them), every column when none is given; an empty array drops nothing. A
   * NaN is not a null. A sorted frame stays sorted.
   */
  dropNulls(...subset: (string | readonly string[] | undefined)[]): LazyDataFrame {
    const names = dropNullsNames(subset);
    return this.#then((state) => dropNullsState(state, names));
  }

  /**
   * The frame with one row for each distinct value of the columns `subset`,
   * every column when undefined, in the shape of nodejs-polars:
   * `unique(subset, keep)` or `unique({ subset, keep })`; two nulls are one
   * value. `keep` "any", the default, keeps any one of the rows of a value;
   * "none" keeps the rows whose value no other row has. "first", "last" and
   * `maintainOrder` true read the rows' order, which a plan does not have,
   * and are refused. The frame is unordered.
   */
  unique(subset?: ColumnSelection, keep?: UniqueKeep, maintainOrder?: boolean): LazyDataFrame;
  unique(options: UniqueOptions): LazyDataFrame;
  unique(...args: unknown[]): LazyDataFrame {
    const spec = uniqueSpec(args);
    return this.#then((state) => ({ plan: uniquePlan(state.plan, spec), order: null }));
  }

  /**
   * The frame from wide to long: the columns `idVars`, then `variable` (or
   * `variableName`) holding the name of a column of `valueVars`, then
   * `value` (or `valueName`) holding its value, a row per row of the frame
   * and column of `valueVars` (every column not in `idVars` when undefined),
   * nulls kept. The value columns must be of one type, or `collect()`
   * rejects: cast them first, as komira casts none to a supertype. The frame
   * is unordered.
   */
  unpivot(
    idVars?: string | readonly string[] | null,
    valueVars?: string | readonly string[] | null,
    options?: UnpivotOptions,
  ): LazyDataFrame {
    const spec = unpivotSpec(idVars, valueVars, options);
    return this.#then((state) => ({ plan: unpivotPlan(state.plan, spec), order: null }));
  }

  /**
   * The groups of the frame by the columns `by` (names or `col(name)`), to
   * aggregate with `agg(...)` or count with `len()`. The groups come out in
   * no order: `maintainOrder` true is refused.
   */
  groupBy(by: string | Expr | (string | Expr)[], maintainOrder?: boolean | { maintainOrder?: boolean | undefined }): LazyGroupBy {
    const keys = Array.isArray(by) ? by : [by];
    if (keys.length === 0) {
      throw new RangeError("groupBy needs at least one column");
    }
    const exprs = keys.map((item: unknown) => {
      if (typeof item === "string") {
        return colExpr(item);
      }
      if (!(item instanceof Expr)) {
        throw new TypeError(`groupBy takes column names and col(...), not ${describe(item)}`);
      }
      return item;
    });
    const maintain =
      typeof maintainOrder === "object" && maintainOrder !== null
        ? optionsOf("the groupBy options", maintainOrder, ["maintainOrder"])["maintainOrder"]
        : maintainOrder;
    if (maintain !== undefined && typeof maintain !== "boolean") {
      throw new TypeError("groupBy: maintainOrder must be a boolean");
    }
    if (maintain === true) {
      throw new UnsupportedOperation(
        "groupBy: maintainOrder true keeps the groups in input order, and a plan has no row order; sort the result instead",
      );
    }
    return makeGroupBy(this, exprs);
  }

  /**
   * This frame joined with `other`, a frame of the same session, on the key
   * columns `on` (or `leftOn` and `rightOn`), with polars' output columns:
   * see JoinOptions. The frame is unordered. A key the frame lacks, or keys
   * of two types, reject `collect()`.
   */
  join(other: LazyDataFrame, options?: JoinOptions): LazyDataFrame {
    if (!(other instanceof LazyDataFrame)) {
      throw new TypeError(`join takes a LazyDataFrame, not ${describe(other)}`);
    }
    if (other.#inside.session !== this.#inside.session) {
      throw new UnsupportedOperation("join: the other frame runs on another session than this one; frames of two sessions never meet");
    }
    const spec = joinSpec(options);
    return this.#then((state, context) => ({ plan: joinPlan(state.plan, context.stateOf(other).plan, spec), order: null }), [["join", other]]);
  }

  /**
   * Runs the plan and writes its rows to the CSV file `path` (a string or a
   * `file:` URL, made absolute now): a header line of the column names, then
   * a line per row, cells between commas, a null an empty cell, a string
   * quoted only when it needs it, in the frame's order when it is sorted. The
   * file is written all or nothing: an existing file is replaced, or left as
   * it was when the write is refused. An option at another value than the
   * one komira writes is refused by name. Resolves with the
   * number of rows written when the file is complete. Needs libkomira ABI
   * 1.12.
   */
  async sinkCSV(path: ScanPath, options?: SinkCsvOptions): Promise<number> {
    return this.#write(csvTarget(path, options));
  }

  /**
   * Runs the plan and writes its rows to the Parquet file `path` with the
   * frame's column names and types, compressed with `compression` ("zstd"
   * when undefined), as `sinkCSV` writes.
   */
  async sinkParquet(path: ScanPath, options?: SinkParquetOptions): Promise<number> {
    return this.#write(parquetTarget(path, options));
  }

  /** Runs the plan and writes its rows to the newline-delimited JSON file `path`, one object per row, as `sinkCSV` writes. */
  async sinkNdJson(path: ScanPath, options?: SinkNdJsonOptions): Promise<number> {
    return this.#write(ndjsonTarget(path, options));
  }

  async #write(target: WriteTarget): Promise<number> {
    const { native, handle } = sessionCalls(this.#inside.session ?? defaultSessionOf());
    const addon = native.addon;
    const plan = await planBytes(this, readerOf(addon, handle), target);
    const drained = await callAsync(() => addon.planStreamRun(handle, plan, null, null));
    const table = await resultOf({ addon, handle: drained }).toArrow();
    const names = table.schema.fields.map((f) => f.name);
    if (names.length !== 1 || names[0] !== "Count" || table.numRows !== 1) {
      throw new KomiraError(
        `the plan door answered a write with ${table.numRows} rows of the columns (${names.join(", ")}), not one row of Count`,
      );
    }
    return Number(table.getChild("Count")?.get(0));
  }

  /**
   * Runs the plan on the frame's session (the default session when its
   * reader was given none) through the plan door and resolves with its
   * answer, a Result read once. Each call runs the plan again. Rejects with
   * the engine's KomiraError (an UnsupportedOperation for what it refuses by
   * name) when the source cannot be read or the plan cannot run; with a
   * RangeError for a column the frame lacks; with a TypeError or an
   * UnsupportedOperation for an expression its verb does not take; and, when
   * `signal` aborts, with a KomiraError whose status is the cancelled one
   * (-6). The session takes its next call after any of them. Needs
   * libkomira ABI 1.12.
   */
  async collect(options?: CollectOptions): Promise<Result> {
    const o = optionsOf("the collect options", options, ["signal", "progress"]);
    const signal = o["signal"];
    if (signal !== undefined && !(signal instanceof AbortSignal)) {
      throw new TypeError("signal must be an AbortSignal");
    }
    const progress = o["progress"];
    if (progress !== undefined && typeof progress !== "function") {
      throw new TypeError("progress must be a function");
    }
    const { native, handle } = sessionCalls(this.#inside.session ?? defaultSessionOf());
    const addon = native.addon;
    const plan = await planBytes(this, readerOf(addon, handle));
    const onProgress = (progress as CollectOptions["progress"]) ?? null;
    const drained = await callAsync(() => addon.planStreamRun(handle, plan, signal ?? null, onProgress));
    return resultOf({ addon, handle: drained });
  }
}

type Calls = ReturnType<typeof sessionCalls>;

/** The reader of a session's sources through the addon. */
function readerOf(addon: Calls["native"]["addon"], handle: Calls["handle"]): SourceReader {
  return {
    parquetSchema: (p) => callAsync(() => addon.parquetSchema(handle, p)),
    parquetSource: (p, hive) => callAsync(() => addon.parquetSource(handle, p, hive)),
    boundSource: (name, source) => {
      const { credential, wire } = sourceOf(source) as NonNullable<ReturnType<typeof sourceOf>>;
      return callAsync(() => addon.bindSource(handle, name, wire, definitionOf(credential)));
    },
    csvBinding: (p, delimiter, hasHeader) => callAsync(() => addon.csvBinding(handle, p, delimiter, hasHeader, false)),
    jsonBinding: (p) => callAsync(() => addon.jsonBinding(handle, p)),
  };
}

// ---- LazyGroupBy ---------------------------------------------------------------------

let makeGroupBy: (frame: LazyDataFrame, keys: readonly Expr[]) => LazyGroupBy;

/** The groups of a LazyDataFrame by its key columns, before they are aggregated with `agg(...)` or counted with `len()`. */
export class LazyGroupBy {
  readonly #frame: LazyDataFrame;
  readonly #keys: readonly Expr[];

  static {
    makeGroupBy = (frame, keys) => new LazyGroupBy(frame, keys);
  }

  private constructor(frame: LazyDataFrame, keys: readonly Expr[]) {
    this.#frame = frame;
    this.#keys = keys;
  }

  /**
   * A frame of one row per group: the key columns, then each expression
   * (column names, Exprs, or arrays of them) under polars' name. A column
   * outside an aggregate rejects `collect()`, as polars would give a list. A
   * null key is a group of its own; the groups come out in no order, a
   * sorted frame's too.
   */
  agg(...aggs: (string | Expr | (string | Expr)[])[]): LazyDataFrame {
    const items = exprsOf("agg", aggs);
    if (items.length === 0) {
      throw new RangeError("agg needs at least one expression");
    }
    const keys = this.#keys.map(exprParts);
    const names = uniqueNames("agg", items, keys.map((k) => k.name));
    const parts = items.map(exprParts);
    const inside = internals(this.#frame);
    return construct({
      ...inside,
      steps: [
        ...inside.steps,
        ({ plan }) => {
        const fields = planFields(plan);
        const keyScope = new Scope(fields, "groupBy");
        const keyCols: string[] = [];
        for (const key of keys) {
          const node = key.hasAgg ? null : key.lower(keyScope);
          if (node === null || node.k !== "col" || node.name !== key.name) {
            throw new UnsupportedOperation(
              `groupBy: the key '${key.name}' is not a column of the frame under its own name, which is not supported; ` +
                "group by column names",
            );
          }
          if (keyCols.includes(node.name)) {
            throw new RangeError(`groupBy: the column '${node.name}' is a key more than once`);
          }
          keyCols.push(node.name);
        }
        const scope = new Scope(fields, "agg", "grouped");
        scope.reserve([...keyCols, ...names]);
        const nodes = parts.map((p) => columnLiteral(p.lower(scope)));
        return { plan: aggregatePlan(unsorted(plan), keyCols, names, nodes, scope), order: null };
        },
      ],
    });
  }

  /** The number of rows of each group, an Int64 (polars: UInt32), named `len` or `name`. */
  len(name?: string): LazyDataFrame {
    if (name !== undefined && typeof name !== "string") {
      throw new TypeError("len: the name must be a string");
    }
    return this.agg(lenExpr().alias(name ?? "len"));
  }
}

// ---- the readers ----------------------------------------------------------------------

const scanned = ({ scan, session }: Scan): LazyDataFrame => construct({ scan, session, steps: [], joined: [] });

/**
 * A lazy frame of the Parquet files `source`: a local file, a glob (`*`,
 * `?`, `[...]`, `{a,b}`, `**`) whose matches are read as one frame, or a
 * directory whose `.parquet` files below it are; the URL of an object store,
 * `s3://`, `gs://` or `az://`, whose key may be a glob, read as
 * `cloudOptions` says; or a `files` source. A relative path is resolved
 * against the working directory now; the schema is read by `collect()`,
 * which rejects for a missing file, a glob that matches nothing, files whose
 * schemas differ, a store's refusal, and a URL the library does not read
 * (code `STORAGE_URL_REFUSED`). A `files` source and a URL need libkomira
 * ABI 1.15.
 */
export function scanParquet(source: ScanPath | FileSource, options?: ScanParquetOptions): LazyDataFrame {
  return scanned(parquetScan(source, options));
}

/**
 * A lazy frame of the local CSV file `source`, its columns named by its
 * header line (`hasHeader`, true when undefined) and its fields separated by
 * `sep` (`,` when undefined). The engine infers each column's type, an
 * Int64, a Float64, a Date32, a Bool or a Utf8, when `collect()` reads the
 * file; an empty field is a null. A relative path is resolved against the
 * working directory now; `collect()` rejects for a missing file. The engine
 * reads no CSV object of an object store yet: `collect()` of a URL rejects,
 * and a `files` source of one is refused here.
 */
export function scanCsv(source: ScanPath | FileSource, options?: ScanCsvOptions): LazyDataFrame {
  return scanned(csvScan(source, options));
}

/**
 * A lazy frame of the local newline-delimited JSON file `source`, one object
 * per line, its columns the objects' keys in the order first met. The engine
 * infers each column's type, an Int64, a Float64, a Bool or a Utf8, when
 * `collect()` reads the file. A relative path is resolved against the
 * working directory now; `collect()` rejects for a missing file. A URL and a
 * `files` source are as `scanCsv` takes them.
 */
export function scanNdjson(source: ScanPath | FileSource, options?: ScanNdjsonOptions): LazyDataFrame {
  return scanned(ndjsonScan(source, options));
}

/**
 * The rows of every frame of `items`, those of one after another's (a UNION
 * ALL), in the shape of nodejs-polars' `concat` with `how` "vertical", the
 * one supported. The frames run on one session and have the same column
 * names in the same order and the same types, or `collect()` rejects: komira
 * casts none to a supertype. The concat of several frames is unordered; of
 * one frame, it is that frame.
 */
export function concat(items: readonly LazyDataFrame[], options?: ConcatOptions): LazyDataFrame {
  if (!Array.isArray(items)) {
    throw new TypeError(`concat takes an array of LazyDataFrames, not ${describe(items)}`);
  }
  concatOptions(options);
  const [first, ...rest] = items as readonly LazyDataFrame[];
  if (first === undefined && items.length === 0) {
    throw new RangeError("concat needs at least one frame");
  }
  for (const item of items as readonly unknown[]) {
    if (!(item instanceof LazyDataFrame)) {
      throw new TypeError(`concat takes LazyDataFrames, not ${describe(item)}`);
    }
  }
  const inside = internals(first as LazyDataFrame);
  if (rest.length === 0) {
    return first as LazyDataFrame;
  }
  rest.forEach((other, i) => {
    if (internals(other).session !== inside.session) {
      throw new UnsupportedOperation(
        `concat: frame ${i + 1} runs on another session than frame 0; frames of two sessions never meet`,
      );
    }
  });
  const step: Step = (state, context) => ({
    plan: concatPlan([state.plan, ...rest.map((other) => context.stateOf(other).plan)]),
    order: null,
  });
  return construct({
    ...inside,
    steps: [...inside.steps, step],
    joined: [...inside.joined, ...rest.map((other) => ["concat", other] as const)],
  });
}

/** Each reader `frame` reads, its own and those of the frames joined into it, by path: a path read two ways is refused. */
function specsOf(frame: LazyDataFrame, out: Map<string, ScanSpec>, verb = ""): Map<string, ScanSpec> {
  const { scan, joined } = internals(frame);
  const known = out.get(scan.path);
  if (known === undefined) {
    out.set(scan.path, scan);
  } else if (!same(known, scan)) {
    throw new UnsupportedOperation(
      `${verb}: the two frames read ${JSON.stringify(scan.path)} in two ways (other reader options): read it once, and take both frames from that one`,
    );
  }
  for (const [by, other] of joined) {
    specsOf(other, out, by);
  }
  return out;
}

/** The plan `frame` runs, each source read once through `reader` and each verb lowered over the frame before it. */
export async function planOf(frame: LazyDataFrame, reader: SourceReader): Promise<Plan> {
  const specs = [...specsOf(frame, new Map()).values()];
  const sources = new Map<string, Message>();
  for (const spec of specs) {
    sources.set(spec.path, await readSource(spec, reader));
  }
  const context: Context = {
    stateOf(f) {
      const { scan, steps } = internals(f);
      const start: State = { plan: { k: "scan", path: scan.path, source: sources.get(scan.path) as Message }, order: null };
      return steps.reduce<State>((state, step) => step(state, context), start);
    },
  };
  return context.stateOf(frame).plan;
}

/**
 * The bytes of the `WirePlanEnvelope` `frame` runs, its sources read through
 * `reader`: what `collect()` hands the plan door; with `target`, what a sink
 * hands it, the plan writing its rows there.
 */
export async function planBytes(frame: LazyDataFrame, reader: SourceReader, target?: WriteTarget): Promise<Uint8Array> {
  return encode("WirePlanEnvelope", envelope(await planOf(frame, reader), target));
}

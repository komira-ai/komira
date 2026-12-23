// LazyDataFrame, the lazy frame in the shape of nodejs-polars, its reader
// scanParquet, and LazyGroupBy (docs/design/sql_frontend.md, slice 11).
//
// A frame is a reader and the verbs called on it since, and runs nothing: a
// verb checks its arguments, a wrong type being a TypeError and a wrong value
// a RangeError at once, and returns a new frame. `collect()` reads the
// source's schema through libkomira (the schema of one Parquet file, or the
// source of the files a glob or a directory names), lowers each verb against
// the columns of the frame before it, as komira's polars-shaped Python frame
// does at each verb (python/komira/pl/_frame.py), encodes the plan as a
// `komira.plan.v1.WirePlanEnvelope` (plan_tree.ts, plan_wire.ts) and runs it
// through the plan door, `komira_plan_stream_run` under a run handle, which
// answers a Result. No SQL text is made anywhere on this path. So a column
// the frame lacks, or an expression of a type its verb does not take, rejects
// `collect()`.

import { statSync } from "node:fs";

import { UnsupportedOperation } from "./errors.ts";
import { Broadcast, Expr, Scope, col as colExpr, exprParts, lenExpr } from "./expr.ts";
import { callAsync } from "./native.ts";
import { optionsOf } from "./options.ts";
import { cast, col as colNode, columnRefs, columnsOf, envelope, planFields, same, type Node, type Plan } from "./plan_tree.ts";
import { decode, encode, type Message } from "./plan_wire.ts";
import { resultOf, type Result } from "./result.ts";
import { defaultSessionOf, filePath, Session, sessionCalls } from "./session.ts";

// ---- the source a frame reads ------------------------------------------------------

/** The `KOMIRA_HIVE_*` modes of komira_parquet_source. */
const HIVE_AUTO = 0;
const HIVE_ON = 1;
const HIVE_OFF = 2;

/** A path a reader takes: an absolute or relative path, or a `file:` URL. */
export type ScanPath = string | URL;

/** What a reader reads, and how. */
interface ScanSpec {
  readonly path: string;
  /** polars' `hivePartitioning`; undefined for none given. */
  readonly hive: boolean | undefined;
}

/**
 * Where a frame's terminal gets a source's bytes: libkomira through the addon
 * on a session, or a stand-in in the tests.
 */
export interface SourceReader {
  /** The `WireSchema` bytes of one Parquet file. */
  parquetSchema(path: string): Promise<Uint8Array>;
  /** The `WireParquetSource` bytes of the files a glob or a directory names, in a `KOMIRA_HIVE_*` mode. */
  parquetSource(path: string, hive: number): Promise<Uint8Array>;
}

/** The characters that make a path a glob. */
const GLOB = /[*?[{]/;

/** The `WireScanSource` of `spec`, read through `reader`: one file's schema, or the source of many files or of Hive partitions. */
async function readSource(spec: ScanSpec, reader: SourceReader): Promise<Message> {
  const found = statSync(spec.path, { throwIfNoEntry: false });
  const directory = found?.isDirectory() === true;
  const mode = spec.hive === undefined ? (directory ? HIVE_AUTO : HIVE_OFF) : spec.hive ? HIVE_ON : HIVE_OFF;
  // A file that exists is one file, whatever its name holds.
  const many = found?.isFile() !== true && (directory || GLOB.test(spec.path));
  if (mode === HIVE_OFF && !many) {
    const schema = decode("WireSchema", await reader.parquetSchema(spec.path));
    return { parquet: { paths: [spec.path], schema, fs_is_local: true } };
  }
  return { parquet: decode("WireParquetSource", await reader.parquetSource(spec.path, mode)) };
}

// ---- the arguments of the verbs ----------------------------------------------------------

function describe(value: unknown): string {
  return value === null ? "null" : Array.isArray(value) ? "a nested array" : typeof value;
}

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

// ---- LazyDataFrame -----------------------------------------------------------------

/** The options of `collect`. */
export interface CollectOptions {
  /** Cancels the run when it aborts: `collect()` then rejects with a KomiraError whose status is the cancelled one (-6). */
  readonly signal?: AbortSignal | undefined;
  /** Called as `progress(done, total)` with the plan's segments done while it runs; one that throws cancels the run. */
  readonly progress?: ((done: number, total: number) => void) | undefined;
}

type Step = (plan: Plan) => Plan;

let construct: (scan: ScanSpec, session: Session | null, steps: readonly Step[]) => LazyDataFrame;
let internals: (frame: LazyDataFrame) => { scan: ScanSpec; session: Session | null; steps: readonly Step[] };

/**
 * A lazy frame in the shape of nodejs-polars: a reader and the verbs called on
 * it, run by `collect()`. Made by `scanParquet` and by the verbs of a frame;
 * every verb returns a new frame and runs nothing.
 */
export class LazyDataFrame {
  readonly #scan: ScanSpec;
  readonly #session: Session | null;
  readonly #steps: readonly Step[];

  static {
    construct = (scan, session, steps) => new LazyDataFrame(scan, session, steps);
    internals = (frame) => ({ scan: frame.#scan, session: frame.#session, steps: frame.#steps });
  }

  private constructor(scan: ScanSpec, session: Session | null, steps: readonly Step[]) {
    this.#scan = scan;
    this.#session = session;
    this.#steps = steps;
  }

  #then(step: Step): LazyDataFrame {
    return new LazyDataFrame(this.#scan, this.#session, [...this.#steps, step]);
  }

  /**
   * The rows for which `predicate` is true (a null is not true): an Expr, or a
   * string naming a boolean column. A predicate of another type rejects
   * `collect()` with a TypeError.
   */
  filter(predicate: Expr | string): LazyDataFrame {
    if (!(predicate instanceof Expr) && typeof predicate !== "string") {
      throw new TypeError(`filter takes an expression or a column name, not ${describe(predicate)}`);
    }
    const { lower } = exprParts(predicate instanceof Expr ? predicate : colExpr(predicate));
    return this.#then((plan) => {
      const scope = new Scope(planFields(plan), "filter");
      return { k: "filter", child: plan, predicate: scope.predicate(lower(scope), "filter") };
    });
  }

  /**
   * A frame of the given columns and expressions, in order, each under
   * polars' output name: column names, Exprs, or arrays of them. A select of
   * aggregates only is one row; an aggregate beside a value of each row (a
   * window) is not supported yet.
   */
  select(...columns: (string | Expr | (string | Expr)[])[]): LazyDataFrame {
    const items = exprsOf("select", columns);
    if (items.length === 0) {
      throw new RangeError("select needs at least one column or expression");
    }
    const names = uniqueNames("select", items);
    const parts = items.map(exprParts);
    return this.#then((plan) => {
      const fields = planFields(plan);
      if (parts.some((p) => p.hasAgg)) {
        const scope = new Scope(fields, "select", "aggregates");
        scope.reserve(names);
        try {
          return aggregatePlan(plan, [], names, parts.map((p) => p.lower(scope)), scope);
        } catch (e) {
          if (!(e instanceof Broadcast)) {
            throw e;
          }
          throw new UnsupportedOperation(
            "select: an aggregate beside a value of each row (a window over the whole frame) is not supported yet; " +
              "select aggregates only, or aggregate in groupBy().agg(...)",
          );
        }
      }
      const scope = new Scope(fields, "select");
      const nodes = parts.map((p) => columnLiteral(p.lower(scope)));
      if (!nodes.some((n) => columnRefs(n).length > 0)) {
        throw new UnsupportedOperation("select: an expression of literals only has no rows of the frame to give it");
      }
      const items: (readonly [string, Node])[] = names.map((n, i) => [n, nodes[i] as Node] as const);
      const identity = columnsOf(plan).map((c) => [c, colNode(c)] as const);
      return same(items, identity) ? plan : { k: "project", child: plan, items };
    });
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
    const { native, handle } = sessionCalls(this.#session ?? defaultSessionOf());
    const addon = native.addon;
    const plan = await planBytes(this, {
      parquetSchema: (p) => callAsync(() => addon.parquetSchema(handle, p)),
      parquetSource: (p, hive) => callAsync(() => addon.parquetSource(handle, p, hive)),
    });
    const onProgress = (progress as CollectOptions["progress"]) ?? null;
    const drained = await callAsync(() => addon.planStreamRun(handle, plan, signal ?? null, onProgress));
    return resultOf({ addon, handle: drained });
  }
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
   * null key is a group of its own; the groups come out in no order.
   */
  agg(...aggs: (string | Expr | (string | Expr)[])[]): LazyDataFrame {
    const items = exprsOf("agg", aggs);
    if (items.length === 0) {
      throw new RangeError("agg needs at least one expression");
    }
    const keys = this.#keys.map(exprParts);
    const names = uniqueNames("agg", items, keys.map((k) => k.name));
    const parts = items.map(exprParts);
    const { scan, session, steps } = internals(this.#frame);
    return construct(scan, session, [
      ...steps,
      (plan) => {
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
        return aggregatePlan(plan, keyCols, names, nodes, scope);
      },
    ]);
  }

  /** The number of rows of each group, an Int64 (polars: UInt32), named `len` or `name`. */
  len(name?: string): LazyDataFrame {
    if (name !== undefined && typeof name !== "string") {
      throw new TypeError("len: the name must be a string");
    }
    return this.agg(lenExpr().alias(name ?? "len"));
  }
}

// ---- the reader -----------------------------------------------------------------------

/** The options of `scanParquet`. */
export interface ScanParquetOptions {
  /**
   * Whether the `key=value` folders of the files' paths are columns after the
   * files' own: undefined reads them for a directory and not for a file or a
   * glob; true reads them; false does not.
   */
  readonly hivePartitioning?: boolean | undefined;
  /** The session the frame runs on; the default session when undefined. */
  readonly session?: Session | undefined;
}

/**
 * A lazy frame of the local Parquet files `source`: one file, a glob (`*`,
 * `?`, `[...]`, `{a,b}`, `**`) whose matches are read as one frame, or a
 * directory whose `.parquet` files below it are. A relative path is resolved
 * against the working directory now; the schema is read by `collect()`, which
 * rejects for a missing file, a glob that matches nothing and files whose
 * schemas differ.
 */
export function scanParquet(source: ScanPath, options?: ScanParquetOptions): LazyDataFrame {
  const o = optionsOf("the scanParquet options", options, ["hivePartitioning", "session"]);
  const hive = o["hivePartitioning"];
  if (hive !== undefined && typeof hive !== "boolean") {
    throw new TypeError("hivePartitioning must be a boolean");
  }
  const session = o["session"];
  if (session !== undefined && !(session instanceof Session)) {
    throw new TypeError("session must be a Session");
  }
  return construct({ path: filePath(source), hive }, session ?? null, []);
}

/** The plan `frame` runs, its source read through `reader` and each verb lowered over the frame before it. */
export async function planOf(frame: LazyDataFrame, reader: SourceReader): Promise<Plan> {
  const { scan, steps } = internals(frame);
  const source = await readSource(scan, reader);
  return steps.reduce<Plan>((p, step) => step(p), { k: "scan", path: scan.path, source });
}

/**
 * The bytes of the `WirePlanEnvelope` `frame` runs, its source read through
 * `reader`: what `collect()` hands the plan door.
 */
export async function planBytes(frame: LazyDataFrame, reader: SourceReader): Promise<Uint8Array> {
  return encode("WirePlanEnvelope", envelope(await planOf(frame, reader)));
}

// The plan a frame builds, as a tree of nodes, and that tree as the
// `komira.plan.v1` messages the plan door reads (plan_wire.ts).
//
// The nodes of an expression, their fields and their messages are
// plan_expr.ts's; those of a plan are here.
//
// The nodes are the ones komira's Python plan builder has (python/komira/_ops)
// for what a frame of the polars shape writes, and they encode as
// python/komira/_plan encodes them, so the same plan is the same bytes from
// either language. Each plan node carries the schema of its output, which
// the engine derives again from the node's inputs and compares, refusing the
// plan when they differ, so every field here is derived by the engine's own
// rules (`walk_expr_field`, src/plan_expr/expr_walk.mojo, and the node
// factories of src/plan_ir/logical_plan.mojo):
//
//   Scan       the source libkomira described, its whole schema, read with no
//              projection, filter or row count: the schema of Parquet files,
//              or the binding of a CSV or NDJSON file
//   Filter     the child's fields
//   Sort       the child's fields
//   Limit      the child's fields
//   Distinct   the child's fields: distinct over every column
//   Union      the first input's fields, which every input has: the same
//              names, types and nullability
//   Project    one field per item; an item that is not a column of its own
//              name is aliased to it. A window item is computed by a
//              partition-by node under it, which appends the window's column
//              (`window_stack`, python/komira/_plan/_window.py)
//   Aggregate  the keys' fields, then one per aggregate
//   Join       the left fields, then the right ones unless the join is a semi
//              or anti join, as they are (join.ts names the right side apart
//              from the left first); the side an outer join pads with nulls
//              is nullable
//
// A plan that writes its rows carries the write target in its envelope,
// whose format version is then the one that has a write target.
//
// Nothing is optimized or reordered: the engine's optimizer gets the plan as
// the tree says it.

import { UnsupportedOperation } from "./errors.ts";
import {
  DECIMAL128,
  DECIMAL256,
  FLOAT64,
  INT64,
  TIMESTAMPS,
  alias,
  col,
  encodeExpr,
  exprField,
  field,
  num,
  typeOf,
  type Field,
  type Node,
} from "./plan_expr.ts";
import { windowStack } from "./plan_window.ts";
import {
  AGG_FN,
  FRAME_BOUND,
  FRAME_UNITS,
  JOIN_ALGO,
  JOIN_TYPE,
  SOURCE_KIND,
  WINDOW_FN,
  WRITE_CODEC,
  WRITE_FORMAT,
  arrowId,
  type ArrowName,
  type Message,
} from "./plan_wire.ts";

export * from "./plan_expr.ts";

// ---- plans ---------------------------------------------------------------------

/** One key of a sort: a column, its direction and where its nulls go. */
export interface SortKey {
  readonly column: string;
  readonly descending: boolean;
  readonly nullsFirst: boolean;
}

/** The window functions a frame writes. */
export type WindowFunc = keyof typeof WINDOW_FN;

/** A bound of a window frame: unbounded, the current row, or an offset of rows before or after it. */
export type FrameBound = keyof typeof FRAME_BOUND;

/** The rows a window reads around each row: by row count or by value, from `start` to `end`. */
export interface WindowFrame {
  readonly units: keyof typeof FRAME_UNITS;
  readonly start: FrameBound;
  readonly end: FrameBound;
  readonly startOffset: number;
  readonly endOffset: number;
}

/**
 * A window: the function `func` of the column `arg` (none for a ranking),
 * over each partition of the columns `partitionBy`, its rows ordered by
 * `orderBy`, reading `frame` (the engine's default when null); `offset` is
 * the row distance of a lag or a lead. Only an item of a projection is one.
 */
export interface Window {
  readonly k: "window";
  readonly func: WindowFunc;
  readonly arg: string | null;
  readonly offset: number;
  readonly partitionBy: readonly string[];
  readonly orderBy: readonly SortKey[];
  readonly frame: WindowFrame | null;
}

/** An item of a projection: an expression, or a window. */
export type Item = Node | Window;

/** The join kinds a plan's join takes. */
export type JoinHow = keyof typeof JOIN_TYPE;

/** A plan node. */
export type Plan =
  | { readonly k: "scan"; readonly path: string; readonly source: Message }
  | { readonly k: "filter"; readonly child: Plan; readonly predicate: Node }
  | { readonly k: "project"; readonly child: Plan; readonly items: readonly (readonly [string, Item])[] }
  | { readonly k: "aggregate"; readonly child: Plan; readonly keys: readonly string[]; readonly aggs: readonly (readonly [string, Agg])[] }
  | { readonly k: "sort"; readonly child: Plan; readonly keys: readonly SortKey[] }
  | { readonly k: "limit"; readonly child: Plan; readonly n: number; readonly offset: number }
  | { readonly k: "distinct"; readonly child: Plan }
  | { readonly k: "union"; readonly children: readonly Plan[] }
  | {
      readonly k: "join";
      readonly left: Plan;
      readonly right: Plan;
      readonly how: JoinHow;
      readonly leftOn: readonly string[];
      readonly rightOn: readonly string[];
    };

/** The joins whose output holds the left columns only. */
const LEFT_ONLY: ReadonlySet<JoinHow> = new Set(["semi", "anti"]);

/** The column names of `plan`'s output, in order. */
export function columnsOf(plan: Plan): string[] {
  switch (plan.k) {
    case "scan":
      return scanSchema(plan).map((f) => f.name as string);
    case "project":
      return plan.items.map(([name]) => name);
    case "aggregate":
      return [...plan.keys, ...plan.aggs.map(([name]) => name)];
    case "join": {
      const left = columnsOf(plan.left);
      if (LEFT_ONLY.has(plan.how)) {
        return left;
      }
      // joinPlan names each right column apart from the left's.
      return [...left, ...columnsOf(plan.right)];
    }
    case "union":
      return columnsOf(plan.children[0] as Plan);
    case "filter":
    case "sort":
    case "limit":
    case "distinct":
      return columnsOf(plan.child);
  }
}

// ---- aggregates ------------------------------------------------------------------

/** The aggregate functions a frame writes. */
export type AggFunc = keyof typeof AGG_FN;

/** An aggregate: its function and its arguments (none for a count of rows). */
export interface Agg {
  readonly func: AggFunc;
  readonly args: readonly Node[];
}

const SUM_TO_INT64 = new Set(["bool", "int8", "int16", "int32"].map((t) => arrowId(t as ArrowName)));
const TIMESTAMP_IDS = new Set([...TIMESTAMPS].map((t) => arrowId(t as ArrowName)));
const DECIMAL_MAX = new Map([
  [DECIMAL128, 38n],
  [DECIMAL256, 76n],
]);

function validDecimal(f: Field): boolean {
  const top = DECIMAL_MAX.get(typeOf(f));
  const p = num(f.decimal_precision);
  const s = num(f.decimal_scale);
  return top !== undefined && 1n <= p && p <= top && 0n <= s && s <= p;
}

/**
 * The output field the engine derives for the aggregate `agg` named `name`
 * over the input columns `fields` (`_infer_agg_field`,
 * src/plan_ir/logical_plan.mojo): a count is an int64 that is never null, a
 * mean, median and the statistics float64, a sum an int64 over a narrower
 * signed int (the sums a frame writes are of int8, int16, int64 or float64:
 * the frame widens every other type first, expr.ts), and min and max the
 * input's type.
 */
export function aggField(name: string, agg: Agg, fields: readonly Field[]): Field {
  const { func } = agg;
  if (func === "count" || func === "count_distinct") {
    return field(name, INT64, false);
  }
  if (func === "mean" || func === "median" || func === "stddev_samp" || func === "var_samp") {
    return field(name, FLOAT64, true);
  }
  const arg = exprField(agg.args[0] as Node, fields);
  const t = typeOf(arg);
  if (func === "sum") {
    return field(name, SUM_TO_INT64.has(t) ? INT64 : t, true);
  }
  const out = field(name, t, true);
  if (TIMESTAMP_IDS.has(t)) {
    out.tz = arg.tz;
  }
  if (validDecimal(arg)) {
    out.decimal_precision = arg.decimal_precision;
    out.decimal_scale = arg.decimal_scale;
  }
  return out;
}

function aggExpr(name: string, agg: Agg, fields: readonly Field[]): Message {
  const out: Message = { func: AGG_FN[agg.func] };
  agg.args.forEach((arg, slot) => {
    out[`has_child${slot}`] = true;
    out[`child${slot}`] = encodeExpr(arg, fields);
  });
  out.has_alias_name = true;
  out.alias_name = name;
  return out;
}

// ---- plans on the wire -----------------------------------------------------------

/** The format version of a plan that carries no write target (`PLAN_WIRE_FORMAT_VERSION`). */
export const FORMAT_VERSION = 4;

/** The format version of a plan that carries a write target (`PLAN_WIRE_WRITE_TARGET_MIN_VERSION`). */
export const WRITE_FORMAT_VERSION = 5;

/** The columns a scan reads: a binding's schema; Parquet files' columns, then their Hive partition columns. */
export function scanSchema(scan: Extract<Plan, { k: "scan" }>): Field[] {
  const binding = scan.source.binding as Message | undefined;
  if (binding !== undefined) {
    return ((binding.schema as Message | undefined)?.fields as Field[] | undefined) ?? [];
  }
  const parquet = scan.source.parquet as Message;
  const schema = (parquet.schema as Message | undefined) ?? {};
  return [...((schema.fields as Field[] | undefined) ?? []), ...((parquet.partition_cols as Field[] | undefined) ?? [])];
}

/** The layouts a scan of a binding takes: the binding's own, columnar or by row. */
const LAYOUTS: readonly number[] = [SOURCE_KIND.columnar, SOURCE_KIND.row];

/**
 * A scan: the whole schema, read with no projection, filter or row count;
 * Parquet files laid out by column, a binding as it declares.
 */
function encodeScan(scan: Extract<Plan, { k: "scan" }>): Message {
  const fields = scanSchema(scan);
  const binding = scan.source.binding as Message | undefined;
  if (binding !== undefined) {
    const layout = (binding.orientation as number | undefined) ?? 0;
    if (!LAYOUTS.includes(layout)) {
      throw new UnsupportedOperation(
        `the binding of '${scan.path}' declares no columnar or row layout (orientation ${layout}), so its scan cannot be encoded`,
      );
    }
    return {
      output_schema: { fields },
      scan: { source: scan.source, has_schema: true, schema: binding.schema ?? {}, source_kind: layout },
    };
  }
  const parquet = scan.source.parquet as Message;
  const own = (parquet.schema as Message | undefined) ?? {};
  const schema = parquet.partition_cols === undefined ? own : { ...own, fields };
  return {
    output_schema: { fields },
    scan: { source: scan.source, has_schema: true, schema, source_kind: SOURCE_KIND.columnar },
  };
}

/** The output fields a `WirePlan` declares. */
export function outputFields(plan: Message): Field[] {
  return ((plan.output_schema as Message).fields as Field[] | undefined) ?? [];
}

/** A project item as the expression the engine names `name`: a column of that name, else aliased. */
function itemExpr(name: string, node: Node): Node {
  return node.k === "col" && node.name === name ? node : alias(node, name);
}

// ---- joins -------------------------------------------------------------------------

const LEFT_PADDED: ReadonlySet<JoinHow> = new Set(["right", "full"]);
const RIGHT_PADDED: ReadonlySet<JoinHow> = new Set(["left", "full"]);

/** A join: its output the left fields, then the right ones unless it is a semi or anti join, each nullable on a padded side. */
function encodeJoin(plan: Extract<Plan, { k: "join" }>): Message {
  const left = encodePlan(plan.left);
  const right = encodePlan(plan.right);
  const fields = outputFields(left).map((f) => (LEFT_PADDED.has(plan.how) ? { ...f, nullable: true } : { ...f }));
  if (!LEFT_ONLY.has(plan.how)) {
    // joinPlan names each right column apart from the left's.
    fields.push(...outputFields(right).map((f) => (RIGHT_PADDED.has(plan.how) ? { ...f, nullable: true } : { ...f })));
  }
  return {
    output_schema: { fields },
    join: { left, right, left_on: plan.leftOn, right_on: plan.rightOn, join_type: JOIN_TYPE[plan.how], algo_hint: JOIN_ALGO.auto },
  };
}

/** `plan` as a `WirePlan`, each node with the output schema the engine derives for it. */
export function encodePlan(plan: Plan): Message {
  if (plan.k === "scan") {
    return encodeScan(plan);
  }
  if (plan.k === "join") {
    return encodeJoin(plan);
  }
  if (plan.k === "union") {
    // Its inputs are of one schema, which concatPlan and unpivotPlan (reshape.ts) see to.
    const children = plan.children.map(encodePlan);
    return { output_schema: { fields: outputFields(children[0] as Message) }, union_all: { children } };
  }
  const child = encodePlan(plan.child);
  const fields = outputFields(child);
  switch (plan.k) {
    case "filter":
      return { output_schema: { fields }, filter: { predicate: encodeExpr(plan.predicate, fields), child } };
    case "sort":
      return {
        output_schema: { fields },
        sort: {
          keys: plan.keys.map((key) => key.column),
          descending: plan.keys.map((key) => key.descending),
          nulls_first: plan.keys.map((key) => key.nullsFirst),
          child,
        },
      };
    case "distinct":
      return { output_schema: { fields }, distinct: { child } };
    case "limit":
      return { output_schema: { fields }, limit: { n: plan.n, offset: plan.offset, child } };
    case "project": {
      const [below, nodes] = windowStack(plan.items, child);
      const inputs = outputFields(below);
      const items = nodes.map(([name, node]) => itemExpr(name, node));
      return {
        output_schema: { fields: items.map((item) => exprField(item, inputs)) },
        project: { exprs: items.map((item) => encodeExpr(item, inputs)), child: below },
      };
    }
    case "aggregate":
      return {
        output_schema: {
          fields: [...plan.keys.map((k) => exprField(col(k), fields)), ...plan.aggs.map(([name, agg]) => aggField(name, agg, fields))],
        },
        aggregate: {
          group_by: plan.keys.map((k) => encodeExpr(col(k), fields)),
          agg_exprs: plan.aggs.map(([name, agg]) => aggExpr(name, agg, fields)),
          child,
        },
      };
  }
}

/** The output fields of `plan`, as the engine derives them. */
export function planFields(plan: Plan): Field[] {
  return outputFields(encodePlan(plan));
}

/** The write formats of a plan that writes its rows. */
export type WriteFormat = keyof typeof WRITE_FORMAT;
/** The compressions a write target names. */
export type WriteCodec = keyof typeof WRITE_CODEC;

/** Where a plan's rows are written: a local path, a format and a compression. */
export interface WriteTarget {
  readonly path: string;
  readonly format: WriteFormat;
  readonly codec: WriteCodec;
}

/** `plan` as the `WirePlanEnvelope` the plan door takes; with `target`, the envelope of a plan that writes its rows there. */
export function envelope(plan: Plan, target?: WriteTarget): Message {
  if (target === undefined) {
    return { format_version: FORMAT_VERSION, plan: encodePlan(plan) };
  }
  return {
    format_version: WRITE_FORMAT_VERSION,
    plan: encodePlan(plan),
    write_target: { path: target.path, format: WRITE_FORMAT[target.format], codec: WRITE_CODEC[target.codec] },
  };
}

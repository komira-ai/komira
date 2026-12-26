// The windows of a projection as the partition-by nodes under it
// (python/komira/_plan/_window.py, `window_stack`).
//
// The engine computes window functions in a node of their own: a
// partition-by node appends one column per window to its input. A projection
// that holds window items is therefore encoded as the SQL binder binds a
// SELECT list with windows: one partition-by node per window item, in item
// order, the first over the projection's input, then the projection over the
// last of them, where a window item is a reference to its column. Each
// window carries the function, its argument column, its offset (a lag's or a
// lead's row distance), a NULL default and a frame: without one, the
// binder's, the whole partition when unordered and the rows up to the
// current row's peers when ordered. The nulls of each order key are placed
// as the key says, and the list of placements is written only when a key
// asks for its nulls first.

import { col, columnsByName, field, outputFields, type Field, type Item, type Node, type Window, type WindowFrame } from "./plan_tree.ts";
import { FRAME_BOUND, FRAME_UNITS, SCALAR_KIND, SCALAR_TIME_UNIT, WINDOW_FN, arrowId, type ArrowName, type Message } from "./plan_wire.ts";

const INT64 = arrowId("int64");
const FLOAT64 = arrowId("float64");

const typeOf = (f: Field): number => (f.arrow_type_id as number | undefined) ?? 0;

const SIGNED_INTS = new Set(["int8", "int16", "int32", "int64"].map((t) => arrowId(t as ArrowName)));

/** The frames the SQL binder gives a window with none: the whole partition unordered, up to the row's peers ordered. */
const UNORDERED: WindowFrame = { units: "rows", start: "unbounded_preceding", end: "unbounded_following", startOffset: 0, endOffset: 0 };
const ORDERED: WindowFrame = { units: "range", start: "unbounded_preceding", end: "current_row", startOffset: 0, endOffset: 0 };

/**
 * The field the engine appends for the window `win` named `name` over the
 * input columns `fields` (`partition_expr_output_field`): a ranking and a
 * count an int64 and a mean a float64, never null; a sum an int64 over a
 * signed integer and a float64 otherwise, never null; a minimum and a
 * maximum of the input's type and nullability; any other the input's field,
 * nullable for a lag or a lead.
 */
export function windowField(name: string, win: Window, fields: readonly Field[]): Field {
  const { func } = win;
  if (func === "row_number" || func === "rank" || func === "dense_rank" || func === "count") {
    return field(name, INT64, false);
  }
  if (func === "avg") {
    return field(name, FLOAT64, false);
  }
  const arg = columnsByName(fields).get(win.arg as string) as Field;
  if (func === "sum") {
    return field(name, SIGNED_INTS.has(typeOf(arg)) ? INT64 : FLOAT64, false);
  }
  if (func === "min" || func === "max") {
    return field(name, typeOf(arg), (arg.nullable as boolean | undefined) ?? false);
  }
  const out: Field = { ...arg, name };
  if (func === "lag" || func === "lead") {
    out.nullable = true;
  }
  return out;
}

/** A partition-by node over `child` that appends the window `win` as the column `column`. */
function partitionBy(win: Window, column: string, child: Message): Message {
  const fields = outputFields(child);
  const frame = win.frame ?? (win.orderBy.length > 0 ? ORDERED : UNORDERED);
  return {
    output_schema: { fields: [...fields, windowField(column, win, fields)] },
    partition_by: {
      partition_keys: win.partitionBy,
      order_keys: win.orderBy.map((key) => key.column),
      descending: win.orderBy.map((key) => key.descending),
      // Written only when a key asks for its nulls first, so that a window asking for nothing encodes as before the field.
      nulls_first: win.orderBy.some((key) => key.nullsFirst) ? win.orderBy.map((key) => key.nullsFirst) : [],
      partition_exprs: [
        {
          func: WINDOW_FN[win.func],
          column: win.arg ?? "",
          offset: win.offset,
          default_value: { kind: SCALAR_KIND.dtype, time_unit: SCALAR_TIME_UNIT.micro },
          has_default: false,
          frame: {
            units: FRAME_UNITS[frame.units],
            start_tag: FRAME_BOUND[frame.start],
            start_offset: frame.startOffset,
            end_tag: FRAME_BOUND[frame.end],
            end_offset: frame.endOffset,
          },
          alias_name: column,
        },
      ],
      child,
    },
  };
}

/**
 * The partition-by nodes of the window items of `items` over `child`, in
 * item order, and the items with each window a reference to its column,
 * named after the item. A window item's name is a slot of the frame's
 * windows (scope.ts, Windows), which no column of its input has.
 */
export function windowStack(items: readonly (readonly [string, Item])[], child: Message): [Message, [string, Node][]] {
  let plan = child;
  const out: [string, Node][] = [];
  for (const [name, item] of items) {
    if (item.k !== "window") {
      out.push([name, item]);
      continue;
    }
    plan = partitionBy(item, name, plan);
    out.push([name, col(name)]);
  }
  return [plan, out];
}

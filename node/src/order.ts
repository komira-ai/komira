// The row order of a lazy frame's plan (frame.ts), as komira's Python frame
// keeps it (python/komira/_ops/_build.py and pl/_frame.py): a frame's plan
// so far with its sort keys, and the filter and the projections that keep the
// plan's root the sort.

import { col as colNode, columnsOf, same, type Node, type Plan, type SortKey } from "./plan_tree.ts";

/** A frame's plan so far and, when it is ordered, its sort keys. */
export interface State {
  readonly plan: Plan;
  readonly order: readonly SortKey[] | null;
}

/** `child` sorted by `keys`. */
export const sortNode = (child: Plan, keys: readonly SortKey[]): Plan => ({ k: "sort", child, keys });

/** The plan below a root sort, which an aggregate reads: its order is lost. */
export const unsorted = (plan: Plan): Plan => (plan.k === "sort" ? plan.child : plan);

/** A filter of `plan`; over a sort, under it. */
export function filterOf(plan: Plan, predicate: Node): Plan {
  return plan.k === "sort" ? sortNode(filterOf(plan.child, predicate), plan.keys) : { k: "filter", child: plan, predicate };
}

/** A projection of `items` over `plan`: under a root sort whose keys it keeps by name; no node when the items are the plan's columns. */
export function projectOf(plan: Plan, items: readonly (readonly [string, Node])[]): Plan {
  if (plan.k === "sort" && plan.keys.every((key) => items.some((item) => same(item, [key.column, colNode(key.column)])))) {
    return sortNode(projectOf(plan.child, items), plan.keys);
  }
  const identity = columnsOf(plan).map((c) => [c, colNode(c)] as const);
  return same(items, identity) ? plan : { k: "project", child: plan, items };
}

/** A projection of every column of `plan`, `derived` in place of the column of its name or after them: under a root sort none of whose keys it replaces. */
export function withColumnsOf(plan: Plan, derived: readonly (readonly [string, Node])[]): Plan {
  const byName = new Map(derived);
  if (plan.k === "sort" && plan.keys.every((key) => same(byName.get(key.column) ?? colNode(key.column), colNode(key.column)))) {
    return sortNode(withColumnsOf(plan.child, derived), plan.keys);
  }
  const columns = columnsOf(plan);
  const items: (readonly [string, Node])[] = columns.map((c) => [c, byName.get(c) ?? colNode(c)] as const);
  items.push(...derived.filter(([name]) => !columns.includes(name)));
  return { k: "project", child: plan, items };
}

/**
 * The sort keys of `order` as the columns of `plan`, a filter or a
 * projection over the plan they order (what filterOf, projectOf and
 * withColumnsOf make, the root sort aside); null when a key does not reach
 * the output unchanged.
 */
function carried(order: readonly SortKey[], plan: Plan): readonly SortKey[] | null {
  if (plan.k !== "project") {
    return order;
  }
  const keys: SortKey[] = [];
  for (const key of order) {
    const item = plan.items.find(([, node]) => same(node, colNode(key.column)));
    if (item === undefined) {
      return null;
    }
    keys.push({ ...key, column: item[0] });
  }
  return keys;
}

/** The state of `plan`, which a filter or a projection made from `before`'s plan: ordered when the order survives it. */
export function rowVerb(before: State, plan: Plan): State {
  if (plan.k === "sort") {
    return { plan, order: plan.keys };
  }
  if (before.order === null || same(plan, before.plan)) {
    return { plan, order: before.order };
  }
  const keys = carried(before.order, plan);
  return keys === null ? { plan, order: null } : { plan: sortNode(plan, keys), order: keys };
}

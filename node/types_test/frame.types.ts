// The lazy frame's declarations as a user's TypeScript reads them: the .d.ts
// files :dist compiles from src/frame.ts and src/expr.ts, imported by the
// package's name (node/BUCK, :types_test, checks this file with the pinned tsc
// under strict). The calls a user writes type-check, and each line under a
// `@ts-expect-error` must fail to.

import {
  LazyDataFrame,
  LazyGroupBy,
  Result,
  Session,
  col,
  lit,
  scanParquet,
  type CollectOptions,
  type LiteralValue,
  type ScanParquetOptions,
} from "@komira-ai/komira";

const options: ScanParquetOptions = { hivePartitioning: true, session: new Session() };
const trips: LazyDataFrame = scanParquet("trips.parquet", options);
export const byUrl: LazyDataFrame = scanParquet(new URL("file:///data/trips.parquet"));
const literals: LiteralValue[] = [null, true, 1, 2n, "s"];
export const lits = literals.map((v) => lit(v));
const grouped: LazyGroupBy = trips.filter(col("fare").gt(10).and("paid")).groupBy(["zone"], { maintainOrder: false });
export const frame: LazyDataFrame = grouped.agg(col("fare").sum().alias("total"), col("tip").mean());
export const counted: LazyDataFrame = trips.groupBy("zone", false).len("n");
export const selected: LazyDataFrame = trips.select("zone", [col("fare").add(1).as("fare1")]);
const collect: CollectOptions = { signal: new AbortController().signal, progress: (done: number, total: number) => void [done, total] };
export const result: Promise<Result> = frame.collect(collect);

// @ts-expect-error: a path is a string or a URL
scanParquet(1);
// @ts-expect-error: hivePartitioning is a boolean
scanParquet("t.parquet", { hivePartitioning: "yes" });
// @ts-expect-error: a column is named by a string
col(1);
// @ts-expect-error: a literal is no object
lit({});
// @ts-expect-error: maintainOrder is a boolean
trips.groupBy("zone", { maintainOrder: 1 });
// @ts-expect-error: progress is a function
void trips.collect({ progress: 1 });
// @ts-expect-error: a frame has no constructor a user calls
new LazyDataFrame();

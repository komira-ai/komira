// The lazy frame's declarations as a user's TypeScript reads them: the .d.ts
// files :dist compiles from src/frame.ts and src/expr.ts, imported by the
// package's name (node/BUCK, :types_test, checks this file with the pinned tsc
// under strict). The calls a user writes type-check, and each line under a
// `@ts-expect-error` must fail to.

import {
  DataType,
  LazyDataFrame,
  LazyGroupBy,
  Result,
  Session,
  col,
  lit,
  scanCsv,
  scanNdjson,
  scanParquet,
  type CollectOptions,
  type LiteralValue,
  type ScanCsvOptions,
  type ScanNdjsonOptions,
  type ScanParquetOptions,
  type SortBy,
  type SortOptions,
} from "@komira-ai/komira";

const options: ScanParquetOptions = { hivePartitioning: true, session: new Session() };
const trips: LazyDataFrame = scanParquet("trips.parquet", options);
export const byUrl: LazyDataFrame = scanParquet(new URL("file:///trips.parquet"));
const literals: LiteralValue[] = [null, true, 1, 2n, "s"];
export const lits = literals.map((v) => lit(v));
const grouped: LazyGroupBy = trips.filter(col("fare").gt(10).and("paid")).groupBy(["zone"], { maintainOrder: false });
export const frame: LazyDataFrame = grouped.agg(col("fare").sum().alias("total"), col("tip").mean());
export const counted: LazyDataFrame = trips.groupBy("zone", false).len("n");
export const selected: LazyDataFrame = trips.select("zone", [col("fare").add(1).as("fare1")]);
const collect: CollectOptions = { signal: new AbortController().signal, progress: (done: number, total: number) => void [done, total] };
export const result: Promise<Result> = frame.collect(collect);
const csvOptions: ScanCsvOptions = { hasHeader: true, sep: ";", session: new Session() };
export const csv: LazyDataFrame = scanCsv("trips.csv", csvOptions);
const ndjsonOptions: ScanNdjsonOptions = { session: new Session() };
export const ndjson: LazyDataFrame = scanNdjson(new URL("file:///trips.ndjson"), ndjsonOptions);
const by: SortBy = ["zone", col("fare")];
const sortOptions: SortOptions = { descending: [false, true], nullsLast: true, maintainOrder: false };
export const sorted: LazyDataFrame = trips
  .sort(by, sortOptions)
  .sort("fare", true, false)
  .sort({ by: "fare", descending: true })
  .head(3)
  .limit();
export const widened: LazyDataFrame = trips.withColumns(col("fare").cast(DataType.Int64, true).alias("whole"), [col("tip").cast(DataType.Utf8)]);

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
// @ts-expect-error: sep is a string
scanCsv("t.csv", { sep: 59 });
// @ts-expect-error: scanNdjson takes no CSV option
scanNdjson("t.ndjson", { hasHeader: true });
// @ts-expect-error: a cast takes a DataType
col("fare").cast("int64");
// @ts-expect-error: head takes a number
trips.head("3");
// @ts-expect-error: descending is a boolean or an array of booleans
trips.sort("fare", { descending: "yes" });
// @ts-expect-error: a DataType has no constructor a user calls
new DataType();

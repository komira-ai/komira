// The lazy frame's declarations as a user's TypeScript reads them: the .d.ts
// files :dist compiles from src/frame.ts, src/expr.ts and the modules they
// export types of (the join and sink options, the str and dt namespaces), imported by the
// package's name (node/BUCK, :types_test, checks this file with the pinned tsc
// under strict). The calls a user writes type-check, and each line under a
// `@ts-expect-error` must fail to.

import {
  DataType,
  LazyDataFrame,
  LazyGroupBy,
  Result,
  Session,
  coalesce,
  col,
  concat,
  concatString,
  date,
  files,
  len,
  lit,
  scanCsv,
  scanNdjson,
  scanParquet,
  when,
  type BranchValue,
  type CloudOptions,
  type CollectOptions,
  type ColumnSelection,
  type ConcatOptions,
  type ConcatStringOptions,
  type ExprDateTimeNameSpace,
  type ExprStringNameSpace,
  type JoinOptions,
  type LiteralValue,
  type OverOptions,
  type ParseOptions,
  type RankMethod,
  type RollingOptions,
  type RoundMode,
  type ScanCsvOptions,
  type ScanNdjsonOptions,
  type ScanParquetOptions,
  type SinkCsvOptions,
  type SinkNdJsonOptions,
  type SinkParquetOptions,
  type SortBy,
  type SortOptions,
  type Then,
  type ToDatetimeOptions,
  type UniqueKeep,
  type UniqueOptions,
  type UnpivotOptions,
  type When,
} from "@komira-ai/komira";

const options: ScanParquetOptions = { hivePartitioning: true, session: new Session() };
const trips: LazyDataFrame = scanParquet("trips.parquet", options);
export const byUrl: LazyDataFrame = scanParquet(new URL("file:///trips.parquet"));
const literals: LiteralValue[] = [null, true, 1, 2n, "s", new Date(0)];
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
const joinOptions: JoinOptions = { leftOn: ["id", col("zone")], rightOn: "id", how: "full", suffix: "_r", coalesce: true, validate: "m:m" };
export const joined: LazyDataFrame = trips.join(trips, joinOptions).join(trips, { how: "cross" });
const overOptions: OverOptions = { partitionBy: ["zone"], orderBy: col("id"), descending: true, nullsLast: false };
const method: RankMethod = "dense";
const rollingOptions: RollingOptions = { windowSize: 3, minPeriods: 1 };
export const windows: LazyDataFrame = trips.withColumns(
  col("fare").sum().over("zone", col("paid")),
  col("fare").cumSum(true).over(overOptions),
  col("fare").rank(method, true),
  col("fare").rank({ method: "min" }),
  col("fare").rollingMean(rollingOptions),
  col("fare").rollingSum(2, null, 1),
  col("fare").shift(-1),
  col("fare").diff({ n: 1, nullBehavior: "ignore" }),
  col("fare").forwardFill(),
  col("fare").interpolate("linear"),
);
const branch: BranchValue = null;
const open: When = when(col("fare").gt(10));
const chain: Then = open.then(1).when(col("tip").isNull()).then(branch);
const joinedText: ConcatStringOptions = { exprs: ["zone", col("id")], sep: "-", ignoreNulls: false };
const mode: RoundMode = "halfawayfromzero";
export const computed: LazyDataFrame = trips.select(
  chain.otherwise(col("fare")).alias("w"),
  coalesce("fare", col("tip"), 0),
  coalesce(["fare", "tip"], 0),
  concatString(["zone", "id"], " ", true),
  concatString(joinedText),
  col("day").gtEq(date(2026, 9, 1)).and(col("at").lt(new Date(0))),
  col("fare").fillNull(0).abs().round(2).sqrt().pow(2),
  col("fare").fillNull("forward").round({ decimals: 1, mode }).pow({ exponent: 0.5 }),
  col("zone").isIn(["a", null]),
);
export const lengths: LazyDataFrame = trips.groupBy("zone").agg(len().alias("n"));
const text: ExprStringNameSpace = col("zone").str;
const parse: ParseOptions = { strict: false };
const datetime: ToDatetimeOptions = { timeUnit: "ms", strict: true };
const dates: ExprDateTimeNameSpace = col("at").dt;
export const strings: LazyDataFrame = trips.select(
  text.toLowerCase(),
  text.stripChars(" "),
  text.split("-"),
  text.contains("a", true),
  text.contains(/a/i),
  text.extract(/(a)/, 1),
  text.replace("a", "$0", false, 1),
  text.replaceAll(/a/, "b"),
  text.slice(1, 2),
  text.toDate("%Y-%m-%d", parse),
  text.toDatetime(undefined, datetime),
  text.strptime(DataType.Datetime("ns"), "%Y", parse),
  dates.truncate("1w"),
  dates.epoch("s"),
  dates.year().add(dates.month()).add(dates.day()),
  col("at").date.epoch(),
  col("ends").minus(col("at")).dt.totalSeconds({ fractional: true }),
);
const csvSink: SinkCsvOptions = { includeHeader: true, compression: "gzip" };
const parquetSink: SinkParquetOptions = { compression: "snappy" };
const ndjsonSink: SinkNdJsonOptions = { maintainOrder: true };
export const written: Promise<number>[] = [
  trips.sinkCSV("out.csv", csvSink),
  trips.sinkParquet(new URL("file:///out.parquet"), parquetSink),
  trips.sinkNdJson("out.ndjson", ndjsonSink),
];

const cloudOptions: CloudOptions = { aws_access_key_id: "AKID", aws_secret_access_key: "s", aws_allow_http: undefined, aws_skip_signature: false };
export const remote: LazyDataFrame[] = [
  scanParquet("s3://lake/t.parquet", { cloudOptions }),
  scanParquet(files("s3://lake/t.parquet")),
  scanCsv(files("t.csv")),
  scanNdjson(files("t.ndjson"), { session: new Session() }),
];
const zone: ColumnSelection = ["zone", col("id")];
const keep: UniqueKeep = "none";
const uniqueOptions: UniqueOptions = { subset: zone, keep, maintainOrder: false };
const unpivotOptions: UnpivotOptions = { variableName: "what", valueName: null };
const concatOptions: ConcatOptions = { how: "vertical", rechunk: true };
export const reshaped: LazyDataFrame = concat(
  [
    trips.dropNulls(),
    trips.dropNulls("zone", "fare").dropNulls(["tip"]),
    trips.unique(),
    trips.unique("zone", "any").unique(uniqueOptions),
    trips.unpivot("id", ["fare", "tip"], unpivotOptions),
  ],
  concatOptions,
);

// @ts-expect-error: a path is a string, a URL or a files source
scanParquet(1);
// @ts-expect-error: a cloud option is a string, a number or a boolean
scanParquet("s3://lake/t.parquet", { cloudOptions: { aws_region: ["eu-west-1"] } });
// @ts-expect-error: keep is one of polars' strategies
trips.unique("zone", "all");
// @ts-expect-error: unpivot names its columns by strings
trips.unpivot(col("id"));
// @ts-expect-error: concat takes an array of frames
concat(trips, trips);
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
// @ts-expect-error: a join takes a frame
trips.join("trips", { on: "id" });
// @ts-expect-error: how is one of polars' join kinds
trips.join(trips, { on: "id", how: "outer" });
// @ts-expect-error: a rank method is one of polars'
col("fare").rank("first");
// @ts-expect-error: a rolling window's size is a number
col("fare").rollingSum("2");
// @ts-expect-error: truncate takes '1d', '1w' or '1mo'
col("at").dt.truncate("1h");
// @ts-expect-error: a Parquet sink takes a Parquet codec
void trips.sinkParquet("out.parquet", { compression: "brotli" });
// @ts-expect-error: a when is no expression before its otherwise
trips.select(when(col("paid")).then(1));
// @ts-expect-error: a branch is no bare string
when(col("paid")).then("yes");
// @ts-expect-error: a condition is an Expr
when(true);
// @ts-expect-error: isIn takes an array
col("fare").isIn(1);
// @ts-expect-error: a rounding mode is one of two
col("fare").round(1, "up");
// @ts-expect-error: a pattern is a string or a RegExp
col("zone").str.replaceAll(1, "a");
// @ts-expect-error: a date is made of numbers
date("2026", 1, 1);

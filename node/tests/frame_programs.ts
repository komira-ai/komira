// The frame programs the tests hold to two answers: each program's plan bytes
// equal its golden (tests/fixtures/frame_plans/<program>.hex), which the same
// program written with komira's polars-shaped Python frame encodes too
// (python/tests/test_frame_plan_goldens.py), and each program's collected
// result equals the pinned DuckDB's answer to the program written in SQL
// (src/tests/e2e/ts_polars_e2e/sql/answers.sql).
//
// A program is a function of the package's names and a scan of the trips
// table, so the golden test passes a scan of a stand-in source and the
// results test a scan of the trips Parquet file DuckDB wrote. The trips table
// is TRIPS_COLUMNS (src/tests/e2e/ts_polars_e2e/sql/trips.sql). A program
// whose `source` is `csv` or `ndjson` reads instead the trips table's copy in
// that format (src/tests/e2e/ts_polars_e2e/fixtures/trips.csv, whose fields
// are separated by `;`, and trips.ndjson), whose columns are TEXT_COLUMNS,
// the types the engine infers from text; the CSV copy names the two zones
// the Parquet table leaves NULL `centre`. A program whose `source` is
// `events` reads the events table instead, EVENTS_COLUMNS, of text, dates and
// times, and one whose `source` is `amounts` the amounts table,
// AMOUNTS_COLUMNS, of a decimal and of numbers written as text
// (src/tests/e2e/ts_polars_e2e/sql/trips.sql writes the three tables). A
// join program joins two frames of the one table it reads.
//
// `order` "query" marks a program whose rows come in an order it sets (a
// sort): the results test holds its rows to DuckDB's in that order, and every
// other program's as a multiset.
//
// `capability` is the cell of the surface capability matrix the program
// proves (tests/surface_capability_matrix.bzl, the ts_polars rows), and
// `golden` false marks a program with no Python twin: the integer division
// of nodejs-polars, which the Python frame spells otherwise. `refusal` marks
// a program the engine refuses by name (the median and the sample statistics,
// which no aggregation sink of the engine serves yet): its plan has a golden,
// and its run is held to the refusal.
//
// The programs of the expressions beside the verbs are frame_expr_programs.ts's.

import type * as Komira from "../src/index.ts";
import { EXPR_PROGRAMS } from "./frame_expr_programs.ts";

/** The package's names, as a program reads them. */
export type K = typeof Komira;

/** A program: its matrix cell, whether it has a golden, and its frame over `trips`. */
export interface Program {
  readonly capability:
    | "aggregate"
    | "case_when"
    | "cast"
    | "computed_column"
    | "filter"
    | "group_by"
    | "in_list"
    | "join_anti"
    | "join_cross"
    | "join_full"
    | "join_inner"
    | "join_left"
    | "join_right"
    | "join_semi"
    | "limit"
    | "math_functions"
    | "project"
    | "regexp"
    | "scan_csv"
    | "scan_jsonl"
    | "scan_parquet"
    | "sort"
    | "string_functions"
    | "temporal_extract"
    | "window"
    | "write_csv"
    | "write_jsonl"
    | "write_parquet";
  readonly golden: boolean;
  /** The trips table's copy the program reads, or the amounts or the events table, when it is not the trips Parquet file. */
  readonly source?: "amounts" | "csv" | "events" | "ndjson";
  /**
   * For a program that writes its frame's rows to a file: the sink, its
   * format and its compression when it is not the sink's default. Its golden
   * is the plan that writes the rows, and the results test writes them,
   * reads the file back and holds what it read to DuckDB's answer and to the
   * frame's own.
   */
  readonly sink?: { readonly format: "csv" | "ndjson" | "parquet"; readonly compression?: "snappy" };
  /** "query" when the program's rows come in the order it sets. */
  readonly order?: "query";
  /**
   * For a program the engine cannot run yet, the text of its refusal: the
   * results test holds collect to that refusal, not to an answer.
   */
  readonly refusal?: string;
  readonly build: (k: K, trips: Komira.LazyDataFrame) => Komira.LazyDataFrame;
}

/** The columns of the trips table and their Arrow types, in order. */
export const TRIPS_COLUMNS: readonly (readonly [string, string])[] = [
  ["id", "int64"],
  ["zone", "string"],
  ["fare", "float64"],
  ["passengers", "int32"],
  ["tip", "float32"],
  ["paid", "bool"],
];

/** The columns of the amounts table and their Arrow types, in order; a decimal128 is a DECIMAL(10, 2). */
export const AMOUNTS_COLUMNS: readonly (readonly [string, string])[] = [
  ["id", "int64"],
  ["price", "decimal128"],
  ["count_text", "string"],
  ["value_text", "string"],
];

/** The columns of the events table and their Arrow types, in order. */
export const EVENTS_COLUMNS: readonly (readonly [string, string])[] = [
  ["id", "int64"],
  ["label", "string"],
  ["day", "date32"],
  ["due", "date32"],
  ["at", "timestamp_us"],
  ["ends", "timestamp_us"],
  ["day_text", "string"],
  ["at_text", "string"],
  ["maybe_text", "string"],
];

/** The columns of the trips table's CSV and NDJSON copies and the Arrow types the engine infers for them, in order. */
export const TEXT_COLUMNS: readonly (readonly [string, string])[] = [
  ["id", "int64"],
  ["zone", "string"],
  ["fare", "float64"],
  ["passengers", "int64"],
  ["tip", "float64"],
  ["paid", "bool"],
];

/** The field separator of the trips table's CSV copy. */
export const CSV_SEPARATOR = ";";

/** The programs by name: those of the expressions, then these, each in name order. */
export const PROGRAMS: Readonly<Record<string, Program>> = {
  ...EXPR_PROGRAMS,
  aggregate_select: {
    capability: "aggregate",
    golden: true,
    build: (k, trips) =>
      trips.select(
        k.col("fare").sum(),
        k.col("id").count().alias("rows"),
        k.col("tip").mean().alias("mean_tip"),
        k.col("passengers").max().alias("most"),
        k.col("zone").nUnique().alias("zones"),
      ),
  },
  arithmetic: {
    capability: "computed_column",
    golden: true,
    build: (k, trips) =>
      trips.select(
        "id",
        k.col("fare").mul(2).alias("double"),
        k.col("passengers").add(1).alias("more"),
        k.col("fare").sub(k.col("tip")).alias("net"),
        k.col("fare").div(4).alias("quarter"),
        k.col("passengers").mul(k.col("passengers")).alias("squared"),
        k.col("tip").add(1).alias("tip_more"),
      ),
  },
  cast: {
    capability: "cast",
    golden: true,
    build: (k, trips) =>
      trips.select(
        "id",
        k.col("fare").cast(k.DataType.Int64).alias("fare_int"),
        k.col("passengers").cast(k.DataType.Float64).alias("p_float"),
        k.col("tip").cast(k.DataType.Float64).alias("tip_wide"),
        k.col("id").cast(k.DataType.Int32, true).alias("id_int32"),
        k.col("passengers").cast(k.DataType.Utf8).alias("p_text"),
        k.col("fare").cast(k.DataType.Float64).alias("same"),
      ),
  },
  compare: {
    capability: "computed_column",
    golden: true,
    build: (k, trips) =>
      trips.select(
        "id",
        k.col("fare").eq(10).alias("eq"),
        k.col("fare").neq(10).alias("neq"),
        k.col("passengers").gt(2).alias("gt"),
        k.col("passengers").gtEq(k.col("id")).alias("gt_eq"),
        k.col("tip").lt(1).alias("lt"),
        k.col("zone").ltEq(k.lit("north")).alias("lt_eq"),
      ),
  },
  design_example: {
    capability: "group_by",
    golden: true,
    build: (k, trips) => trips.filter(k.col("fare").gt(10)).groupBy("zone").agg(k.col("fare").sum()),
  },
  dt_epoch: {
    capability: "temporal_extract",
    golden: true,
    source: "events",
    build: (k, events) =>
      events.select(
        "id",
        k.col("day").dt.epoch("d").alias("days"),
        k.col("day").dt.epoch().alias("day_us"),
        k.col("at").dt.epoch("s").alias("seconds"),
        k.col("at").date.epoch("ms").alias("millis"),
      ),
  },
  dt_total: {
    capability: "temporal_extract",
    golden: true,
    source: "events",
    build: (k, events) =>
      events.select(
        "id",
        k.col("ends").minus(k.col("at")).dt.totalSeconds().alias("seconds"),
        k.col("ends").minus(k.col("at")).dt.totalDays().alias("days"),
        k.col("ends").minus(k.col("at")).dt.totalDays(true).alias("fraction"),
        k.col("due").minus(k.col("day")).dt.totalDays({ fractional: false }).alias("due_in"),
      ),
  },
  dt_truncate: {
    capability: "temporal_extract",
    golden: true,
    source: "events",
    build: (k, events) =>
      events.select(
        "id",
        k.col("day").dt.truncate("1mo").alias("month"),
        k.col("day").dt.truncate("1w").alias("week"),
        k.col("at").dt.truncate("1d").alias("at_day"),
      ),
  },
  filter: {
    capability: "filter",
    golden: true,
    build: (k, trips) => trips.filter(k.col("fare").gt(10).and(k.col("zone").isNotNull()).or(k.col("paid").not())),
  },
  filter_column: {
    capability: "filter",
    golden: true,
    build: (_k, trips) => trips.filter("paid"),
  },
  group_by_agg: {
    capability: "group_by",
    golden: true,
    build: (k, trips) =>
      trips
        .groupBy("zone")
        .agg(
          k.col("fare").min().alias("least"),
          k.col("fare").max().alias("most"),
          k.col("fare").mean().alias("mean"),
          k.col("passengers").sum(),
          k.col("tip").count().alias("tips"),
          k.col("passengers").nUnique().alias("sizes"),
          k.col("paid").sum().alias("paid"),
        ),
  },
  group_by_len: {
    capability: "group_by",
    golden: true,
    build: (_k, trips) => trips.groupBy(["zone", "paid"]).len(),
  },
  group_by_statistics: {
    capability: "group_by",
    golden: true,
    refusal: "does not serve aggregate tag",
    build: (k, trips) =>
      trips.groupBy("zone").agg(k.col("fare").median().alias("median"), k.col("fare").std().alias("std"), k.col("tip").var().alias("var")),
  },
  head: {
    capability: "limit",
    golden: true,
    order: "query",
    build: (_k, trips) => trips.sort("id").head(3),
  },
  head_default: {
    capability: "limit",
    golden: true,
    order: "query",
    build: (_k, trips) => trips.sort("id").head(),
  },
  head_past_end: {
    capability: "limit",
    golden: true,
    order: "query",
    build: (_k, trips) => trips.sort("id").head(100),
  },
  head_then_filter: {
    capability: "limit",
    golden: true,
    order: "query",
    build: (k, trips) => trips.sort("id", { descending: true }).head(6).filter(k.col("paid")),
  },
  head_zero: {
    capability: "limit",
    golden: true,
    order: "query",
    build: (_k, trips) => trips.sort("id").head(0),
  },
  integer_division: {
    capability: "computed_column",
    golden: false,
    build: (k, trips) => trips.select("id", k.col("id").div(k.col("passengers")).alias("per"), k.col("passengers").div(2).alias("half")),
  },
  join_anti: {
    capability: "join_anti",
    golden: true,
    build: (k, trips) => trips.join(trips.filter(k.col("paid")).select("id"), { on: "id", how: "anti" }),
  },
  join_cross: {
    capability: "join_cross",
    golden: true,
    build: (k, trips) =>
      trips
        .filter(k.col("id").lt(4))
        .select("id")
        .join(trips.filter(k.col("id").gt(10)).select("id", "zone"), { how: "cross", suffix: "_other" }),
  },
  join_full: {
    capability: "join_full",
    golden: true,
    build: (k, trips) =>
      trips
        .filter(k.col("id").lt(8))
        .select("id", "zone")
        .join(trips.filter(k.col("id").gt(4)).select("id", "fare"), { on: "id", how: "full" }),
  },
  join_full_coalesce: {
    capability: "join_full",
    golden: true,
    build: (k, trips) =>
      trips
        .filter(k.col("id").lt(8))
        .select("id", "zone")
        .join(trips.filter(k.col("id").gt(4)).select("id", "fare"), { on: "id", how: "full", coalesce: true }),
  },
  join_inner: {
    capability: "join_inner",
    golden: true,
    build: (k, trips) =>
      trips.select("id", "zone", "fare").join(trips.filter(k.col("passengers").gt(2)).select("id", "passengers", "zone"), { on: "id" }),
  },
  join_inner_keys: {
    capability: "join_inner",
    golden: true,
    build: (k, trips) =>
      trips.select("id", "fare").join(trips.select(k.col("id").alias("trip"), "tip"), { leftOn: "id", rightOn: k.col("trip"), how: "inner" }),
  },
  join_left: {
    capability: "join_left",
    golden: true,
    build: (k, trips) => trips.select("id", "fare").join(trips.filter(k.col("paid")).select("id", "tip"), { on: ["id"], how: "left" }),
  },
  join_right: {
    capability: "join_right",
    golden: true,
    build: (k, trips) => trips.filter(k.col("id").lt(6)).select("id", "zone").join(trips.select("id", "fare"), { on: "id", how: "right" }),
  },
  join_semi: {
    capability: "join_semi",
    golden: true,
    build: (k, trips) => trips.join(trips.filter(k.col("paid")).select("id"), { on: "id", how: "semi" }),
  },
  limit: {
    capability: "limit",
    golden: true,
    order: "query",
    build: (_k, trips) => trips.sort("fare", { descending: true, nullsLast: true }).limit(4),
  },
  modulo: {
    capability: "computed_column",
    golden: true,
    build: (k, trips) =>
      trips.select(
        "id",
        k.col("id").rem(3).alias("by_three"),
        k.col("passengers").modulo(-2).alias("by_minus_two"),
        k.col("id").rem(k.col("passengers")).alias("by_passengers"),
      ),
  },
  nulls: {
    capability: "computed_column",
    golden: true,
    build: (k, trips) =>
      trips.select("id", k.col("zone").isNull().alias("no_zone"), k.col("fare").isNotNull().alias("has_fare")),
  },
  scan_csv: {
    capability: "scan_csv",
    golden: true,
    source: "csv",
    build: (_k, trips) => trips,
  },
  scan_csv_sorted: {
    capability: "scan_csv",
    golden: true,
    source: "csv",
    order: "query",
    build: (k, trips) => trips.filter(k.col("fare").gt(10)).sort("id").select("id", "zone", "fare"),
  },
  scan_ndjson: {
    capability: "scan_jsonl",
    golden: true,
    source: "ndjson",
    build: (_k, trips) => trips,
  },
  scan_parquet: {
    capability: "scan_parquet",
    golden: true,
    build: (_k, trips) => trips,
  },
  select: {
    capability: "project",
    golden: true,
    build: (k, trips) => trips.select("zone", k.col("fare").alias("price"), "id"),
  },
  select_literal: {
    capability: "computed_column",
    golden: true,
    build: (k, trips) => trips.select("id", k.lit(1).alias("one"), k.lit(2.5).alias("half")),
  },
  sink_csv: {
    capability: "write_csv",
    golden: true,
    sink: { format: "csv" },
    build: (_k, trips) => trips.select("id", "zone", "fare"),
  },
  sink_ndjson: {
    capability: "write_jsonl",
    golden: true,
    sink: { format: "ndjson" },
    build: (_k, trips) => trips.select("id", "zone", "fare", "paid"),
  },
  sink_parquet: {
    capability: "write_parquet",
    golden: true,
    sink: { format: "parquet" },
    build: (k, trips) => trips.filter(k.col("fare").gt(10)),
  },
  sink_parquet_snappy: {
    capability: "write_parquet",
    golden: true,
    sink: { format: "parquet", compression: "snappy" },
    build: (_k, trips) => trips.sort("id"),
  },
  sort: {
    capability: "sort",
    golden: true,
    order: "query",
    build: (_k, trips) => trips.sort(["fare", "id"]),
  },
  sort_descending: {
    capability: "sort",
    golden: true,
    order: "query",
    build: (_k, trips) => trips.sort(["fare", "id"], true),
  },
  sort_nulls_last: {
    capability: "sort",
    golden: true,
    order: "query",
    build: (_k, trips) => trips.sort({ by: ["fare", "id"], nullsLast: true }),
  },
  sort_per_key: {
    capability: "sort",
    golden: true,
    order: "query",
    build: (_k, trips) => trips.sort(["zone", "fare", "id"], { descending: [false, true, false], nullsLast: [true, true, false] }),
  },
  sort_then_group_by: {
    capability: "group_by",
    golden: true,
    build: (_k, trips) => trips.sort("id").groupBy("zone").len(),
  },
  sort_then_select: {
    capability: "sort",
    golden: true,
    order: "query",
    build: (k, trips) =>
      trips
        .sort(["passengers", "id"], true, true)
        .filter(k.col("fare").isNotNull())
        .select("id", "passengers", k.col("fare").alias("price")),
  },
  sort_then_with_columns: {
    capability: "sort",
    golden: true,
    order: "query",
    build: (k, trips) => trips.sort("id").withColumns(k.col("fare").add(1).alias("fare")),
  },
  str_case: {
    capability: "string_functions",
    golden: true,
    source: "events",
    build: (k, events) =>
      events.select(
        "id",
        k.col("label").str.toLowerCase().alias("lower"),
        k.col("label").str.toUpperCase().alias("upper"),
        k.col("label").str.lenChars().alias("chars"),
      ),
  },
  str_match: {
    capability: "string_functions",
    golden: true,
    source: "events",
    build: (k, events) =>
      events.select(
        "id",
        k.col("label").str.startsWith("so").alias("starts"),
        k.col("label").str.endsWith("st").alias("ends"),
        k.col("label").str.contains("e", true).alias("has_e"),
      ),
  },
  str_parse: {
    capability: "string_functions",
    golden: true,
    source: "events",
    build: (k, events) =>
      events.select(
        "id",
        k.col("day_text").str.toDate().alias("day"),
        k.col("at_text").str.toDatetime().alias("at"),
        k.col("maybe_text").str.strptime(k.DataType.Date, "%d/%m/%Y", { strict: false }).alias("maybe"),
      ),
  },
  str_split: {
    capability: "string_functions",
    golden: true,
    source: "events",
    build: (k, events) => events.select("id", k.col("label").str.split("-").alias("parts")),
  },
  str_strip: {
    capability: "string_functions",
    golden: true,
    source: "events",
    build: (k, events) =>
      events.select(
        "id",
        k.col("label").str.stripChars().alias("both"),
        k.col("label").str.stripCharsStart(" ").alias("start"),
        k.col("label").str.stripCharsEnd("t ").alias("end"),
      ),
  },
  window_broadcast: {
    capability: "window",
    golden: true,
    build: (k, trips) => trips.select("id", "fare", k.col("fare").sum().alias("total"), k.col("passengers").count().alias("n")),
  },
  window_cum_over: {
    capability: "window",
    golden: true,
    build: (k, trips) => trips.withColumns(k.col("fare").cumSum().over({ partitionBy: "zone", orderBy: "id" }).alias("zone_run")),
  },
  window_cumulative: {
    capability: "window",
    golden: true,
    order: "query",
    build: (k, trips) =>
      trips
        .sort("id")
        .withColumns(
          k.col("fare").cumSum().alias("run_fare"),
          k.col("passengers").cumCount().alias("run_n"),
          k.col("passengers").cumMin().alias("low"),
          k.col("passengers").cumMax(true).alias("high_back"),
        ),
  },
  window_fill: {
    capability: "window",
    golden: true,
    order: "query",
    build: (k, trips) =>
      trips
        .sort("id")
        .select(
          "id",
          "fare",
          k.col("fare").forwardFill().alias("ffill"),
          k.col("fare").backwardFill().alias("bfill"),
          k.col("fare").interpolate().alias("line"),
        ),
  },
  window_filter: {
    capability: "window",
    golden: true,
    build: (k, trips) => trips.filter(k.col("fare").gt(k.col("fare").mean())),
  },
  window_over: {
    capability: "window",
    golden: true,
    build: (k, trips) =>
      trips.withColumns(
        k.col("fare").sum().over("zone").alias("zone_fare"),
        k.col("passengers").mean().over(k.col("zone")).alias("zone_mean"),
        k.col("passengers").max().over("zone", "paid").alias("most"),
      ),
  },
  window_rank: {
    capability: "window",
    golden: true,
    build: (k, trips) =>
      trips.select(
        "id",
        k.col("passengers").rank("min").alias("r_min"),
        k.col("passengers").rank("dense").alias("r_dense"),
        k.col("passengers").rank("max").alias("r_max"),
        k.col("passengers").rank().alias("r_avg"),
        k.col("passengers").rank({ method: "min", descending: true }).alias("r_desc"),
        k.col("passengers").rank("min").over("zone").alias("zone_rank"),
      ),
  },
  window_rolling: {
    capability: "window",
    golden: true,
    order: "query",
    build: (k, trips) =>
      trips
        .sort("id")
        .select(
          "id",
          k.col("fare").rollingSum(2).alias("sum2"),
          k.col("fare").rollingMean({ windowSize: 3, minPeriods: 1 }).alias("mean3"),
          k.col("passengers").rollingMin(2).alias("min2"),
          k.col("passengers").rollingMax(3, null, 2).alias("max3"),
        ),
  },
  window_shift: {
    capability: "window",
    golden: true,
    order: "query",
    build: (k, trips) =>
      trips
        .sort("id")
        .select(
          "id",
          k.col("fare").shift().alias("prev"),
          k.col("fare").shift(-2).alias("next2"),
          k.col("passengers").diff().alias("step"),
          k.col("zone").shift({ periods: 1 }).alias("prev_zone"),
        ),
  },
  with_columns: {
    capability: "computed_column",
    golden: true,
    build: (k, trips) =>
      trips.withColumns(k.col("fare").mul(2).alias("double"), k.col("passengers").add(1).alias("passengers"), k.lit(1).alias("one")),
  },
};

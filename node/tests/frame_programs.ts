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
// the Parquet table leaves NULL `centre`.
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

import type * as Komira from "../src/index.ts";

/** The package's names, as a program reads them. */
export type K = typeof Komira;

/** A program: its matrix cell, whether it has a golden, and its frame over `trips`. */
export interface Program {
  readonly capability:
    | "aggregate"
    | "cast"
    | "computed_column"
    | "filter"
    | "group_by"
    | "limit"
    | "project"
    | "scan_csv"
    | "scan_jsonl"
    | "scan_parquet"
    | "sort";
  readonly golden: boolean;
  /** The trips table's copy the program reads, when it is not the Parquet file. */
  readonly source?: "csv" | "ndjson";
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

/** The programs by name, in name order. */
export const PROGRAMS: Readonly<Record<string, Program>> = {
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
  with_columns: {
    capability: "computed_column",
    golden: true,
    build: (k, trips) =>
      trips.withColumns(k.col("fare").mul(2).alias("double"), k.col("passengers").add(1).alias("passengers"), k.lit(1).alias("one")),
  },
};

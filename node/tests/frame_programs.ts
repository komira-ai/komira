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
// is TRIPS_COLUMNS (src/tests/e2e/ts_polars_e2e/sql/trips.sql).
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
  readonly capability: "aggregate" | "computed_column" | "filter" | "group_by" | "project" | "scan_parquet";
  readonly golden: boolean;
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
  integer_division: {
    capability: "computed_column",
    golden: false,
    build: (k, trips) => trips.select("id", k.col("id").div(k.col("passengers")).alias("per"), k.col("passengers").div(2).alias("half")),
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
};

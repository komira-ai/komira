// The frame programs of `unique`, `dropNulls`, `unpivot` and `concat`, held to
// komira's polars-shaped Python frame in two ways. Each program's plan bytes
// equal its golden (tests/fixtures/frame_plans/<program>.hex), which the same
// program written with komira.pl encodes too
// (python/tests/frame_reshape_programs.py, test_frame_plan_goldens.py); and
// its answer on the real engine equals its entry of
// tests/fixtures/reshape_answers.json, which the Python program's answer
// equals too (python/tests/test_frame_reshape_run.py).
//
// Every program reads the trips table's CSV copy
// (src/tests/e2e/ts_polars_e2e/fixtures/trips.csv, TEXT_COLUMNS of
// frame_programs.ts), which has nulls in four columns. An `empty_` program
// reads no row of it. An answer's rows come in no order, so a program that
// leaves a choice of rows open would have no one answer: `unique_subset`
// gives the rows of a passenger count one value before it keeps one of them.

import type * as Komira from "../src/index.ts";
import type { K } from "./frame_programs.ts";

export interface ReshapeProgram {
  readonly golden: true;
  readonly source: "csv";
  /** Never given: these programs write no file. */
  readonly sink?: never;
  /** "query" when the program's rows come in the order it sets. */
  readonly order?: "query";
  readonly build: (k: K, trips: Komira.LazyDataFrame) => Komira.LazyDataFrame;
}

const of = (build: ReshapeProgram["build"], order?: "query"): ReshapeProgram =>
  order === undefined ? { golden: true, source: "csv", build } : { golden: true, source: "csv", order, build };

/** The programs by name, in name order. */
export const RESHAPE_PROGRAMS: Readonly<Record<string, ReshapeProgram>> = {
  concat: of((k, trips) =>
    k.concat([
      trips.filter(k.col("fare").gt(12)).select("id", "zone"),
      trips.filter(k.col("fare").isNull()).select("id", "zone"),
      trips.filter(k.col("fare").gt(20)).select("id", "zone"),
    ]),
  ),
  drop_nulls: of((_k, trips) => trips.dropNulls()),
  drop_nulls_sorted: of((_k, trips) => trips.sort("id", { descending: true }).dropNulls("tip").select("id", "tip"), "query"),
  drop_nulls_subset: of((_k, trips) => trips.dropNulls(["fare", "passengers"])),
  empty_concat: of((k, trips) =>
    k.concat([trips.filter(k.col("id").lt(0)).select("id", "fare"), trips.filter(k.col("id").gt(10)).select("id", "fare")]),
  ),
  empty_concat_all: of((k, trips) => k.concat([trips.filter(k.col("id").lt(0)), trips.filter(k.col("id").gt(99))])),
  empty_drop_nulls: of((k, trips) => trips.filter(k.col("id").lt(0)).dropNulls()),
  empty_unique: of((k, trips) => trips.filter(k.col("id").lt(0)).unique()),
  empty_unique_none: of((k, trips) => trips.filter(k.col("id").lt(0)).unique("zone", "none")),
  empty_unique_subset: of((k, trips) => trips.filter(k.col("id").lt(0)).unique("zone")),
  empty_unpivot: of((k, trips) => trips.filter(k.col("id").lt(0)).unpivot("id", ["fare", "tip"])),
  unique: of((_k, trips) => trips.select("zone", "paid").unique()),
  unique_none: of((_k, trips) => trips.select("id", "passengers").unique({ subset: "passengers", keep: "none" })),
  unique_sorted: of((k, trips) => trips.sort("id").select("id", "passengers").unique([k.col("passengers"), "id"])),
  unique_subset: of((k, trips) => trips.select("passengers", k.col("id").max().over("passengers").alias("last")).unique("passengers")),
  unpivot: of((_k, trips) => trips.unpivot("id", ["fare", "tip"])),
  unpivot_all: of((_k, trips) => trips.select("id", "passengers").unpivot()),
  unpivot_mixed: of((k, trips) => trips.select("id", "paid", k.col("fare").isNull().alias("free")).unpivot(["id"], ["paid", "free"])),
  unpivot_named: of((_k, trips) => trips.unpivot(["id", "paid"], "zone", { variableName: "what", valueName: "said" })),
};

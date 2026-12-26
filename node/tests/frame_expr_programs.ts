// The frame programs of the expressions a query writes beside its verbs:
// CASEs (`when`, `coalesce`, `fillNull`), membership (`isIn`), rounding and
// powers, regular expressions, slices and joined strings, the parts of a date
// and date literals, and the casts that read a number from text or from a
// decimal. frame_programs.ts says what a program is and holds these with its
// own (PROGRAMS).
//
// Each group of expressions is one builder, run twice: over the table, whose
// rows hold nulls in every column an expression reads, and over the frame
// with no row left (`<program>_empty`), so an empty input answers with the
// same columns and types.

import type * as Komira from "../src/index.ts";
import type { K, Program } from "./frame_programs.ts";

type Frame = Komira.LazyDataFrame;
type Build = Program["build"];

/** `build` over the frame with no row left. */
const empty =
  (build: Build): Build =>
  (k, t) =>
    build(k, t.filter(k.col("id").lt(0)));

const casesOf = (k: K, t: Frame): Frame =>
  t.select(
    "id",
    k
      .when(k.col("fare").gtEq(14))
      .then(k.lit("large"))
      .when(k.col("fare").gt(9))
      .then(k.lit("medium"))
      .otherwise(k.lit("small"))
      .alias("size"),
    k.when(k.col("paid")).then(k.col("passengers")).otherwise(0).alias("paid_seats"),
    k.when(k.col("zone").eq(k.lit("north"))).then(k.col("tip")).otherwise(null).alias("north_tip"),
    k.when(k.col("fare").isNull()).then(null).when(k.col("tip").gt(1)).then(k.col("fare")).otherwise(k.col("passengers")).alias("mixed"),
    k.when(k.col("paid").not()).then(null).otherwise(k.col("zone")).alias("paid_zone"),
  );

const coalesced = (k: K, t: Frame): Frame =>
  t.select(
    "id",
    k.coalesce("tip", "fare").alias("tip_or_fare"),
    k.coalesce(k.col("zone"), k.lit("none")).alias("zone_or_none"),
    k.coalesce(["passengers", k.col("tip")], 0).alias("first"),
    k.coalesce("fare").alias("alone"),
  );

const filled = (k: K, t: Frame): Frame =>
  t.select(
    "id",
    k.col("fare").fillNull(0).alias("fare"),
    k.col("passengers").fillNull(-1).alias("passengers"),
    k.col("zone").fillNull("none").alias("zone"),
    k.col("tip").fillNull(k.col("fare")).alias("tip_or_fare"),
    k.col("fare").mul(2).fillNull(1.5).alias("double"),
  );

const listed = (k: K, t: Frame): Frame =>
  t.select(
    "id",
    k.col("zone").isIn(["north", "west"]).alias("zones"),
    k.col("passengers").isIn([1, 2, 3]).alias("sizes"),
    k.col("fare").isIn([10, 20.5]).alias("fares"),
    k.col("passengers").isIn([2, null]).alias("two"),
    k.col("zone").isIn([]).alias("none"),
  );

const computed = (k: K, t: Frame): Frame =>
  t.select(
    "id",
    k.col("fare").sub(12).abs().alias("off"),
    k.col("passengers").abs().alias("seats"),
    k.col("tip").sub(1).abs().alias("tip_off"),
    k.col("fare").div(3).round(2).alias("third"),
    k.col("fare").div(4).round(0).alias("quarter"),
    k.col("tip").round(1).alias("tip_even"),
    k.col("tip").round({ decimals: 1, mode: "halfawayfromzero" }).alias("tip_away"),
    k.col("passengers").round(2).alias("whole"),
    k.col("fare").sqrt().alias("root"),
    k.col("passengers").sqrt().alias("seats_root"),
    k.col("tip").sqrt().alias("tip_root"),
    k.col("fare").pow(2).alias("square"),
    k.col("passengers").pow({ exponent: 3 }).alias("cube"),
    k.col("tip").pow(2).alias("tip_square"),
  );

const matched = (k: K, t: Frame): Frame =>
  t.select(
    "id",
    k.col("label").str.contains("^[a-z]+-").alias("dashed"),
    k.col("label").str.contains(/east/i).alias("east"),
    k.col("label").str.toLowerCase().str.contains("east|gate").alias("lowered"),
    k.col("label").str.extract("([a-z]+)-([a-z]+)", 2).alias("second"),
    k.col("day_text").str.extract(/(\d{4})-(\d{2})/, 1).alias("year"),
    k.col("label").str.extract("[a-z]+", 0).alias("word"),
    k.col("label").str.replace("[aeiou]", "*").alias("one"),
    k.col("label").str.replaceAll("[aeiou]", "<$0>").alias("all"),
    k.col("label").str.replaceAll("([a-z]+)-([a-z]+)", "${2}\\$$$1").alias("swapped"),
    k.col("label").str.replace("-", "$1", true).alias("one_text"),
    k.col("label").str.replaceAll("-", "$1", true).alias("all_text"),
  );

const sliced = (k: K, t: Frame): Frame =>
  t.select(
    "id",
    k.col("label").str.slice(0, 3).alias("head"),
    k.col("label").str.slice(2).alias("rest"),
    k.col("label").str.slice(-4).alias("tail"),
    k.col("label").str.slice(5, 2).alias("middle"),
    k.col("label").str.slice(1, 0).alias("nothing"),
    k.col("label").str.toUpperCase().str.slice(1, 4).alias("upper"),
  );

const joined = (k: K, t: Frame): Frame =>
  t.select(
    "id",
    k.concatString(["zone", "passengers", k.lit("x")], "-").alias("dashed"),
    k.concatString(["zone", k.col("id")]).alias("commas"),
    k.concatString({ exprs: ["zone", "id"], sep: "/", ignoreNulls: false }).alias("whole"),
    k.concatString({ exprs: [k.col("zone"), k.col("zone")], sep: "", ignoreNulls: false }).alias("twice"),
  );

const parts = (k: K, t: Frame): Frame =>
  t.select(
    "id",
    k.col("day").dt.year().alias("year"),
    k.col("day").dt.month().alias("month"),
    k.col("day").dt.day().alias("day"),
    k.col("at").dt.year().alias("at_year"),
    k.col("at").date.month().alias("at_month"),
    k.col("at").dt.day().alias("at_day"),
  );

const dated = (k: K, t: Frame): Frame =>
  t
    .filter(k.col("day").gtEq(k.date(2026, 10, 1)).and(k.col("at").lt(new Date("2028-01-01T00:00:00Z"))))
    .select(
      "id",
      "day",
      k.date(2026, 9, 1).alias("since"),
      k.lit(new Date("2026-09-01T08:30:00.250Z")).alias("stamp"),
      k.col("day").minus(k.date(2026, 9, 1)).dt.totalDays().alias("days"),
      k.col("at").minus(new Date("2026-09-01T00:00:00Z")).dt.totalSeconds().alias("seconds"),
      k.col("at").isIn([new Date("2026-12-31T12:00:00Z")]).alias("listed"),
      k.col("at").gtEq(k.date(2027, 1, 1)).alias("at_from"),
      k.col("day").lt(new Date("2027-01-01T00:00:00Z")).alias("day_until"),
    );

const read = (k: K, t: Frame): Frame =>
  t.select(
    "id",
    k.col("count_text").cast(k.DataType.Int64).alias("i64"),
    k.col("count_text").cast(k.DataType.Int32).alias("i32"),
    k.col("value_text").cast(k.DataType.Float64).alias("f64"),
    k.col("value_text").cast(k.DataType.Float32).alias("f32"),
  );

const decimals = (k: K, t: Frame): Frame =>
  t.select("id", k.col("price").cast(k.DataType.Float64).alias("price"), k.col("price").cast(k.DataType.Float64, true).mul(2).alias("double"));

/** The programs by name, in name order. */
export const EXPR_PROGRAMS: Readonly<Record<string, Program>> = {
  aggregate_len: {
    capability: "aggregate",
    golden: true,
    build: (k, trips) => trips.select(k.len(), k.when(k.col("paid")).then(1).otherwise(0).sum().alias("paid")),
  },
  aggregate_len_empty: {
    capability: "aggregate",
    golden: true,
    build: empty((k, trips) => trips.select(k.len(), k.when(k.col("paid")).then(1).otherwise(0).sum().alias("paid"))),
  },
  case_when: { capability: "case_when", golden: true, build: casesOf },
  case_when_empty: { capability: "case_when", golden: true, build: empty(casesOf) },
  cast_decimal: { capability: "cast", golden: true, source: "amounts", build: decimals },
  cast_decimal_empty: { capability: "cast", golden: true, source: "amounts", build: empty(decimals) },
  cast_text: { capability: "cast", golden: true, source: "amounts", build: read },
  cast_text_empty: { capability: "cast", golden: true, source: "amounts", build: empty(read) },
  cast_text_strict: {
    capability: "cast",
    golden: true,
    source: "amounts",
    build: (k, amounts) =>
      amounts
        .filter(k.col("id").ltEq(3))
        .select("id", k.col("count_text").cast(k.DataType.Int32, true).alias("i32"), k.col("value_text").cast(k.DataType.Float64, true).alias("f64")),
  },
  cast_text_strict_refused: {
    capability: "cast",
    golden: true,
    source: "amounts",
    refusal: "cast(Int64, strict=True) cannot read the text: 2.5",
    build: (k, amounts) => amounts.filter(k.col("id").eq(4)).select(k.col("count_text").cast(k.DataType.Int64, true)),
  },
  coalesce: { capability: "case_when", golden: true, build: coalesced },
  coalesce_empty: { capability: "case_when", golden: true, build: empty(coalesced) },
  date_literals: { capability: "temporal_extract", golden: true, source: "events", build: dated },
  date_literals_empty: { capability: "temporal_extract", golden: true, source: "events", build: empty(dated) },
  dt_parts: { capability: "temporal_extract", golden: true, source: "events", build: parts },
  dt_parts_empty: { capability: "temporal_extract", golden: true, source: "events", build: empty(parts) },
  fill_null: { capability: "case_when", golden: true, build: filled },
  fill_null_empty: { capability: "case_when", golden: true, build: empty(filled) },
  fill_null_strategy: {
    capability: "window",
    golden: true,
    order: "query",
    build: (k, trips) =>
      trips.sort("id").select("id", k.col("fare").fillNull("forward").alias("ffill"), k.col("fare").fillNull("backward").alias("bfill")),
  },
  group_by_case_len: {
    capability: "group_by",
    golden: true,
    build: (k, trips) =>
      trips
        .groupBy("zone")
        .agg(
          k.len(),
          k.len().mul(2).alias("twice"),
          k.when(k.col("paid")).then(k.col("fare")).otherwise(0).sum().alias("paid_fare"),
          k.col("fare").sum().sqrt().round(3).alias("root"),
        ),
  },
  in_list: { capability: "in_list", golden: true, build: listed },
  in_list_empty: { capability: "in_list", golden: true, build: empty(listed) },
  in_list_filter: {
    capability: "in_list",
    golden: true,
    build: (k, trips) => trips.filter(k.col("zone").isIn(["north", "south"]).not()),
  },
  math_functions: { capability: "math_functions", golden: true, build: computed },
  math_functions_empty: { capability: "math_functions", golden: true, build: empty(computed) },
  regexp: { capability: "regexp", golden: true, source: "events", build: matched },
  regexp_empty: { capability: "regexp", golden: true, source: "events", build: empty(matched) },
  regexp_filter: {
    capability: "regexp",
    golden: true,
    source: "events",
    build: (k, events) => events.filter(k.col("label").str.contains("(?i)^e|-")).select("id"),
  },
  str_concat: { capability: "string_functions", golden: true, build: joined },
  str_concat_empty: { capability: "string_functions", golden: true, build: empty(joined) },
  str_slice: { capability: "string_functions", golden: true, source: "events", build: sliced },
  str_slice_empty: { capability: "string_functions", golden: true, source: "events", build: empty(sliced) },
};

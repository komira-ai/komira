// The vocabulary of the plan wire (src/plan_proto/plan_vocabulary.proto).
//
// The members of each enum a frame writes, by the member's name without its
// prefix, lower-cased. A wire value is the engine's tag plus one; 0 is the
// enum's UNSPECIFIED member, which the reader refuses.

/** `ArrowType`: the raw Arrow type ids, each the enum member's value minus one. */
export const ARROW_TYPES = [
  "null",
  "bool",
  "int8",
  "int16",
  "int32",
  "int64",
  "uint8",
  "uint16",
  "uint32",
  "uint64",
  "float16",
  "float32",
  "float64",
  "string",
  "binary",
  "date32",
  "date64",
  "timestamp",
  "decimal128",
  "dictionary",
  "list",
  "struct",
  "timestamp_s",
  "timestamp_ms",
  "timestamp_us",
  "timestamp_ns",
  "large_string",
  "large_binary",
  "map",
  "decimal256",
  "time32_s",
  "time32_ms",
  "time64_us",
  "time64_ns",
  "duration_s",
  "duration_ms",
  "duration_us",
  "duration_ns",
  "interval_year_month",
  "interval_day_time",
  "interval_month_day_nano",
  "union_sparse",
  "union_dense",
  "large_list",
  "fixed_size_binary",
  "fixed_size_list",
  "binary_view",
  "utf8_view",
  "list_view",
  "large_list_view",
] as const;

/** An Arrow type's name, as `ARROW_TYPES` spells it. */
export type ArrowName = (typeof ARROW_TYPES)[number];

/** The raw Arrow type id of the type `name` (`int64` is 5). */
export function arrowId(name: ArrowName): number {
  return ARROW_TYPES.indexOf(name);
}

/** The name of the raw Arrow type id `id`, or `type <id>` for an id past the vocabulary. */
export function arrowName(id: number): string {
  return ARROW_TYPES[id] ?? `type ${id}`;
}

/** `DTypeCode`: the engine's primitive types, `_DT_<NAME>`. */
export const DTYPE = {
  invalid: 0,
  bool: 1,
  int8: 2,
  int16: 3,
  int32: 4,
  int64: 5,
  uint8: 6,
  uint16: 7,
  uint32: 8,
  uint64: 9,
  float16: 10,
  float32: 11,
  float64: 12,
} as const;

/** `BinaryOp`, `BIN_<NAME>`. */
export const BINARY_OP = {
  add: 1,
  sub: 2,
  mul: 3,
  div: 4,
  mod: 5,
  eq: 11,
  ne: 12,
  lt: 13,
  le: 14,
  gt: 15,
  ge: 16,
  and: 21,
  or: 22,
} as const;

/** `UnaryOp`, `UN_<NAME>`. */
export const UNARY_OP = {
  not: 1,
  negate: 2,
  is_null: 3,
  is_not_null: 4,
  abs: 5,
  sign: 6,
  trunc: 7,
  round: 8,
  bit_count: 9,
} as const;

/** `AggFn`, `AGG_<NAME>`: the aggregates a frame writes. */
export const AGG_FN = {
  sum: 1,
  count: 2,
  min: 3,
  max: 4,
  mean: 5,
  count_distinct: 6,
  stddev_samp: 9,
  median: 11,
  var_samp: 13,
} as const;

/** `MathFn1`, `MATH_<NAME>`: the one-argument math functions a frame writes. */
export const MATH_FN = { sqrt: 3 } as const;

/** `MathFn2`, `MATH2_<NAME>`: the two-argument math functions a frame writes. */
export const MATH_FN2 = { pow: 2 } as const;

/** `RoundDigitsOp`, `RDG_<NAME>`: the roundings to a digit count a frame writes. */
export const ROUND_DIGITS = { round: 1, round_half_even: 3 } as const;

/** `ScalarKind`, `SCALAR_KIND_<NAME>`: the kinds of literal a frame writes. */
export const SCALAR_KIND = { dtype: 1, date32: 3, timestamp: 4, string: 5 } as const;

/** `ScalarTimeUnit`, `SCALAR_TIME_UNIT_<NAME>`. */
export const SCALAR_TIME_UNIT = { micro: 3 } as const;

/** `ColSide`, `COL_SIDE_<NAME>`. */
export const COL_SIDE = { none: 1 } as const;

/** `ExtractField`, `EXTRACT_<NAME>`: the vocabulary's numbers, of which a frame writes the year, the month, the day and the truncations. */
export const EXTRACT = {
  year: 1,
  quarter: 2,
  month: 3,
  day: 4,
  hour: 5,
  minute: 6,
  second: 7,
  isodow: 9,
  dayofyear: 10,
  microsecond: 15,
  trunc_month: 19,
  trunc_week: 20,
  trunc_day: 21,
} as const;

/** `StringOp`, `STR_<NAME>`. */
export const STRING_OP = { contains: 1, starts_with: 2, ends_with: 3 } as const;

/** `RegexpOp`, `REGEXP_<NAME>`: the regular expressions a frame writes. */
export const REGEXP_OP = { like: 1, replace: 3, extract: 4, split_to_array: 5, substr: 9, full_match: 10 } as const;

/** `StringFn`, `STRFN_<NAME>`: the string functions a frame writes. */
export const STRING_FN = { upper: 1, lower: 2, length: 6 } as const;

/** `StringFnN`, `STRFNN_<NAME>`: the string functions of several strings a frame writes. */
export const STRING_FN_N = { concat: 1, concat_ws: 2, replace: 3 } as const;

/** `JoinType`, `JOIN_<NAME>`. */
export const JOIN_TYPE = { inner: 1, left: 2, right: 3, full: 4, semi: 5, anti: 6, cross: 7 } as const;

/** `JoinAlgo`, `JOIN_ALGO_<NAME>`: the engine picks the algorithm. */
export const JOIN_ALGO = { auto: 1 } as const;

/** `WindowFn`, `PF_<NAME>`: the window functions a frame writes. */
export const WINDOW_FN = {
  row_number: 1,
  rank: 2,
  dense_rank: 3,
  lag: 11,
  lead: 12,
  first_value: 13,
  last_value: 14,
  sum: 21,
  avg: 22,
  count: 23,
  min: 24,
  max: 25,
} as const;

/** `FrameUnits`, `FRAME_UNITS_<NAME>`. */
export const FRAME_UNITS = { rows: 1, range: 2 } as const;

/** `FrameBound`, `FRAME_BOUND_<NAME>`. */
export const FRAME_BOUND = {
  unbounded_preceding: 1,
  preceding: 2,
  current_row: 3,
  following: 4,
  unbounded_following: 5,
} as const;

/** `WriteFormat`, `WFMT_<NAME>`. */
export const WRITE_FORMAT = { parquet: 1, csv: 2, jsonl: 3 } as const;

/** `WriteCompression`, `WCOMP_<NAME>`. */
export const WRITE_CODEC = { snappy: 1, uncompressed: 2, zstd: 3, gzip: 4, lz4: 5 } as const;

/** `SourceOrientation`, `SOURCE_KIND_<NAME>`. */
export const SOURCE_KIND = { columnar: 1, row: 2 } as const;

// The plan wire, `komira.plan.v1` (src/plan_proto/plan.proto and
// plan_vocabulary.proto): the messages a TypeScript frontend writes, and
// reads back from libkomira, as protobuf bytes in the form protoc's runtimes
// write them.
//
// Every frontend of the plan door that is written in TypeScript encodes
// through this module. It knows the messages below, each field by its number
// and type exactly as plan.proto declares it (node/tests/plan_wire.test.ts
// holds every entry to the proto's text), and only those: a frame of the
// polars shape needs no more, and a later frontend adds the messages it
// writes, which is additive as the proto's own fields are (rule B8).
//
// The bytes are protoc's (python/komira/_plan writes the same through the
// protobuf runtime), so a plan built here and the same plan built in Python
// are equal bytes:
//   - the fields of a message in the order of their numbers;
//   - a scalar field outside a oneof left out when it holds its default (0,
//     false, the empty string; a double whose bits are all zero, so -0.0 is
//     written);
//   - a message field, and any field of a oneof, written whenever it is set,
//     an empty message as its tag and a zero length;
//   - repeated numbers and booleans packed, repeated strings and messages one
//     record each;
//   - a negative int32 or int64 as ten bytes, the two's complement, never
//     zigzag (the proto has no sint field).
//
// `decode` reads what libkomira hands back (a schema, a source, a binding),
// which the engine writes with its defaults spelled out, in any order, and a
// repeated number packed or not. Decoding drops the default values a later
// encode would leave out, and keeps the bytes of each field it does not know
// in `$unknown`, which `encode` writes after the known fields, in the order
// they came: what protobuf's runtime does with an unknown field. A message
// field met twice is merged, as protobuf merges it.
//
// Numbers: an int64 or uint64 field decodes to a bigint and encodes from a
// number or a bigint; every other number is a JavaScript number.

/** A protobuf scalar type of the plan wire. */
export type ScalarType = "bool" | "double" | "enum" | "int32" | "int64" | "string" | "uint32" | "uint64";

/** The name of a message this module knows. */
export type MessageName = keyof typeof MESSAGES;

/** A field of a message: its name, number and type, as plan.proto declares it. */
export interface FieldSpec {
  readonly name: string;
  readonly number: number;
  readonly type: ScalarType | MessageName;
  readonly repeated: boolean;
  /** The oneof the field is a member of, or null. */
  readonly oneof: string | null;
}

/**
 * A message's value: its fields by their proto names, each absent or
 * undefined when unset, and the bytes of the fields it was decoded with that
 * this module does not know.
 */
export interface Message {
  [field: string]: unknown;
  $unknown?: Uint8Array | undefined;
}

/** A field of a message, written as plan.proto writes it: `[name, number, type, label]`. */
type Row = readonly [string, number, string, "" | "repeated" | `oneof ${string}`];

// ---- the messages ---------------------------------------------------------------
//
// Each message's rows in the order plan.proto declares its fields.

const MESSAGES = {
  WireField: [
    ["name", 1, "string", ""],
    ["arrow_type_id", 2, "uint32", ""],
    ["dtype_code", 3, "enum", ""],
    ["nullable", 4, "bool", ""],
    ["decimal_precision", 5, "int64", ""],
    ["decimal_scale", 6, "int64", ""],
    ["tz", 7, "string", ""],
    ["dict_index_type_id", 8, "uint32", ""],
    ["union_type_ids", 9, "int64", "repeated"],
    ["flags", 10, "int64", ""],
    ["metadata_keys", 11, "string", "repeated"],
    ["metadata_values", 12, "string", "repeated"],
    ["child_names", 13, "string", "repeated"],
    ["child_type_ids", 14, "uint32", "repeated"],
    ["child_nullables", 15, "bool", "repeated"],
    ["children", 16, "WireField", "repeated"],
  ],
  WireSchema: [
    ["fields", 1, "WireField", "repeated"],
    ["metadata_keys", 2, "string", "repeated"],
    ["metadata_values", 3, "string", "repeated"],
  ],
  WireScalar: [
    ["dtype_code", 1, "enum", ""],
    ["int_val", 2, "int64", ""],
    ["float_val", 3, "double", ""],
    ["string_val", 4, "string", ""],
    ["bool_val", 5, "bool", ""],
    ["kind", 6, "enum", ""],
    ["dec128_high", 7, "int64", ""],
    ["dec128_low", 8, "int64", ""],
    ["dec128_precision", 9, "int64", ""],
    ["dec128_scale", 10, "int64", ""],
    ["date32_val", 11, "int32", ""],
    ["ts_micros", 12, "int64", ""],
    ["null_dtype_code", 13, "enum", ""],
    ["iv_months", 14, "int32", ""],
    ["iv_days", 15, "int32", ""],
    ["iv_nanos", 16, "int64", ""],
    ["time_unit", 17, "enum", ""],
    ["dec256_high_lo", 18, "int64", ""],
    ["dec256_high_hi", 19, "int64", ""],
  ],
  WireParam: [
    ["key", 1, "string", ""],
    ["tag", 2, "enum", ""],
    ["s", 3, "string", ""],
    ["i", 4, "int64", ""],
    ["f", 5, "double", ""],
  ],
  WirePushdownGate: [
    ["mode", 1, "enum", ""],
    ["allowed_binary_ops", 2, "uint32", ""],
    ["allow_and_recurse", 3, "bool", ""],
    ["allow_in_list", 4, "bool", ""],
    ["require_stat_friendly_col", 5, "bool", ""],
  ],
  WireScanBinding: [
    ["kind_id", 1, "uint32", ""],
    ["kind_name", 2, "string", ""],
    ["name", 3, "string", ""],
    ["params", 4, "WireParam", "repeated"],
    ["schema", 5, "WireSchema", ""],
    ["fingerprint", 6, "uint64", ""],
    ["structural_id", 7, "uint64", ""],
    ["pushdown_gate", 8, "WirePushdownGate", ""],
    ["pushdown_extra_cols", 9, "string", "repeated"],
    ["snapshot_policy", 10, "enum", ""],
    ["snapshot_token", 11, "uint64", ""],
    ["orientation", 12, "enum", ""],
    ["has_legacy_source_type", 16, "bool", ""],
    ["legacy_source_type", 13, "enum", ""],
    ["variant_tag", 14, "enum", ""],
    ["has_stats", 15, "bool", ""],
  ],
  WireParquetSource: [
    ["paths", 1, "string", "repeated"],
    ["schema", 2, "WireSchema", ""],
    ["has_name", 3, "bool", ""],
    ["name", 4, "string", ""],
    ["mtime_ns", 5, "uint64", ""],
    ["partition_cols", 6, "WireField", "repeated"],
    ["partition_values", 7, "WirePartitionValueRow", "repeated"],
    ["hive_dir_scan", 8, "bool", ""],
    ["has_hive_predicate", 9, "bool", ""],
    ["fs_is_local", 10, "bool", ""],
    ["bound_source", 12, "string", "oneof _bound_source"],
  ],
  WirePartitionValueRow: [["values", 1, "string", "repeated"]],
  WireScanSource: [
    ["parquet", 1, "WireParquetSource", "oneof payload"],
    ["binding", 2, "WireScanBinding", "oneof payload"],
  ],
  WireColRef: [
    ["name", 1, "string", ""],
    ["side", 2, "enum", ""],
  ],
  WireBinaryOp: [
    ["op", 1, "enum", ""],
    ["left", 2, "WireExpr", ""],
    ["right", 3, "WireExpr", ""],
  ],
  WireUnaryOp: [
    ["op", 1, "enum", ""],
    ["child", 2, "WireExpr", ""],
  ],
  WireAlias: [
    ["child", 1, "WireExpr", ""],
    ["name", 2, "string", ""],
  ],
  WireCast: [
    ["child", 1, "WireExpr", ""],
    ["target_dtype_code", 2, "enum", ""],
    ["target_arrow_type_id", 3, "uint32", ""],
    ["decimal_precision", 4, "int64", ""],
    ["decimal_scale", 5, "int64", ""],
    ["try_cast", 6, "bool", ""],
  ],
  WireWhenCase: [
    ["condition", 1, "WireExpr", ""],
    ["result", 2, "WireExpr", ""],
  ],
  WireWhen: [
    ["cases", 1, "WireWhenCase", "repeated"],
    ["default_expr", 2, "WireExpr", ""],
  ],
  WireExtract: [
    ["unit", 1, "enum", ""],
    ["child", 2, "WireExpr", ""],
  ],
  WireStringOp: [
    ["op", 1, "enum", ""],
    ["child", 2, "WireExpr", ""],
    ["pattern", 3, "string", ""],
  ],
  WireRegexp: [
    ["op", 1, "enum", ""],
    ["child", 2, "WireExpr", ""],
    ["pattern", 3, "string", ""],
    ["replacement", 4, "string", ""],
    ["flags", 5, "string", ""],
    ["group", 6, "int64", ""],
    ["group_name", 7, "string", ""],
  ],
  WireStringFn: [
    ["op", 1, "enum", ""],
    ["child", 2, "WireExpr", ""],
  ],
  WireExpr: [
    ["col_ref", 2, "WireColRef", "oneof node"],
    ["literal", 4, "WireScalar", "oneof node"],
    ["binary_op", 5, "WireBinaryOp", "oneof node"],
    ["unary_op", 6, "WireUnaryOp", "oneof node"],
    ["alias", 7, "WireAlias", "oneof node"],
    ["cast", 9, "WireCast", "oneof node"],
    ["when", 11, "WireWhen", "oneof node"],
    ["extract", 13, "WireExtract", "oneof node"],
    ["string_op", 17, "WireStringOp", "oneof node"],
    ["regexp", 18, "WireRegexp", "oneof node"],
    ["string_fn", 24, "WireStringFn", "oneof node"],
  ],
  WireAggExpr: [
    ["func", 1, "enum", ""],
    ["has_child0", 2, "bool", ""],
    ["child0", 3, "WireExpr", ""],
    ["has_child1", 4, "bool", ""],
    ["child1", 5, "WireExpr", ""],
    ["has_child2", 6, "bool", ""],
    ["child2", 7, "WireExpr", ""],
    ["has_child3", 8, "bool", ""],
    ["child3", 9, "WireExpr", ""],
    ["has_alias_name", 10, "bool", ""],
    ["alias_name", 11, "string", ""],
  ],
  WireScanNode: [
    ["source", 1, "WireScanSource", ""],
    ["has_schema", 2, "bool", ""],
    ["schema", 3, "WireSchema", ""],
    ["has_projection", 4, "bool", ""],
    ["projection", 5, "string", "repeated"],
    ["has_filter", 6, "bool", ""],
    ["filter", 7, "WireExpr", ""],
    ["has_row_count", 8, "bool", ""],
    ["row_count", 9, "int64", ""],
    ["source_kind", 10, "enum", ""],
    ["has_table_stats", 11, "bool", ""],
  ],
  WireFilterNode: [
    ["predicate", 1, "WireExpr", ""],
    ["child", 2, "WirePlan", ""],
  ],
  WireProjectNode: [
    ["exprs", 1, "WireExpr", "repeated"],
    ["child", 2, "WirePlan", ""],
    ["is_cse_introduced", 3, "bool", ""],
  ],
  WireAggregateNode: [
    ["group_by", 1, "WireExpr", "repeated"],
    ["agg_exprs", 2, "WireAggExpr", "repeated"],
    ["child", 3, "WirePlan", ""],
    ["has_estimated_groups", 4, "bool", ""],
    ["estimated_groups", 5, "int64", ""],
  ],
  WireSortNode: [
    ["keys", 1, "string", "repeated"],
    ["descending", 2, "bool", "repeated"],
    ["nulls_first", 3, "bool", "repeated"],
    ["child", 4, "WirePlan", ""],
  ],
  WireLimitNode: [
    ["n", 1, "int64", ""],
    ["offset", 2, "int64", ""],
    ["child", 3, "WirePlan", ""],
  ],
  WireDistinctNode: [["child", 3, "WirePlan", ""]],
  WireUnionNode: [["children", 1, "WirePlan", "repeated"]],
  WireJoinNode: [
    ["left", 1, "WirePlan", ""],
    ["right", 2, "WirePlan", ""],
    ["left_on", 3, "string", "repeated"],
    ["right_on", 4, "string", "repeated"],
    ["join_type", 5, "enum", ""],
    ["algo_hint", 6, "enum", ""],
    ["has_residual", 7, "bool", ""],
    ["residual", 8, "WireExpr", ""],
    ["build_side", 9, "enum", ""],
  ],
  WireFrame: [
    ["units", 1, "enum", ""],
    ["start_tag", 2, "enum", ""],
    ["start_offset", 3, "int64", ""],
    ["end_tag", 4, "enum", ""],
    ["end_offset", 5, "int64", ""],
  ],
  WirePartitionExpr: [
    ["func", 1, "enum", ""],
    ["column", 2, "string", ""],
    ["offset", 3, "int64", ""],
    ["default_value", 4, "WireScalar", ""],
    ["has_default", 5, "bool", ""],
    ["frame", 6, "WireFrame", ""],
    ["alias_name", 7, "string", ""],
  ],
  WirePartitionByNode: [
    ["partition_keys", 1, "string", "repeated"],
    ["order_keys", 2, "string", "repeated"],
    ["descending", 3, "bool", "repeated"],
    ["partition_exprs", 4, "WirePartitionExpr", "repeated"],
    ["child", 5, "WirePlan", ""],
    ["nulls_first", 6, "bool", "repeated"],
  ],
  WirePlan: [
    ["output_schema", 2, "WireSchema", ""],
    ["scan", 4, "WireScanNode", "oneof node"],
    ["filter", 5, "WireFilterNode", "oneof node"],
    ["project", 6, "WireProjectNode", "oneof node"],
    ["aggregate", 7, "WireAggregateNode", "oneof node"],
    ["join", 8, "WireJoinNode", "oneof node"],
    ["sort", 9, "WireSortNode", "oneof node"],
    ["limit", 10, "WireLimitNode", "oneof node"],
    ["distinct", 11, "WireDistinctNode", "oneof node"],
    ["union_all", 13, "WireUnionNode", "oneof node"],
    ["partition_by", 14, "WirePartitionByNode", "oneof node"],
  ],
  WireWriteTarget: [
    ["path", 1, "string", "oneof destination"],
    ["format", 2, "enum", ""],
    ["codec", 3, "enum", ""],
  ],
  WirePlanEnvelope: [
    ["format_version", 1, "uint32", ""],
    ["plan", 2, "WirePlan", ""],
    ["write_target", 3, "WireWriteTarget", ""],
  ],
} as const satisfies Record<string, readonly Row[]>;

/** Each message's fields, in the order of their numbers. */
const FIELDS = new Map<string, readonly FieldSpec[]>();
/** Each message's fields by number. */
const BY_NUMBER = new Map<string, ReadonlyMap<number, FieldSpec>>();

for (const [message, rows] of Object.entries(MESSAGES) as [string, readonly Row[]][]) {
  const specs = rows.map(([name, number, type, label]): FieldSpec => ({
    name,
    number,
    type: type as ScalarType | MessageName,
    repeated: label === "repeated",
    oneof: label.startsWith("oneof ") ? label.slice("oneof ".length) : null,
  }));
  specs.sort((a, b) => a.number - b.number);
  FIELDS.set(message, specs);
  BY_NUMBER.set(message, new Map(specs.map((s) => [s.number, s])));
}

/** The fields of `message`, as plan.proto declares them, in the order of their numbers. */
export function fieldsOf(message: MessageName): readonly FieldSpec[] {
  return FIELDS.get(message) as readonly FieldSpec[];
}

/** The names of the messages this module knows. */
export function messageNames(): MessageName[] {
  return Object.keys(MESSAGES) as MessageName[];
}

// ---- the vocabulary (plan_vocabulary.proto) ----------------------------------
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

/** `ScalarKind`, `SCALAR_KIND_<NAME>`. */
export const SCALAR_KIND = { dtype: 1, string: 5 } as const;

/** `ScalarTimeUnit`, `SCALAR_TIME_UNIT_<NAME>`. */
export const SCALAR_TIME_UNIT = { micro: 3 } as const;

/** `ColSide`, `COL_SIDE_<NAME>`. */
export const COL_SIDE = { none: 1 } as const;

/** `ExtractField`, `EXTRACT_<NAME>`: the vocabulary's numbers, of which a frame writes the truncations. */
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
export const REGEXP_OP = { replace: 3, extract: 4, split_to_array: 5, full_match: 10 } as const;

/** `StringFn`, `STRFN_<NAME>`: the string functions a frame writes. */
export const STRING_FN = { upper: 1, lower: 2, length: 6 } as const;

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

// ---- encoding ---------------------------------------------------------------------

const WIRE_VARINT = 0;
const WIRE_FIXED64 = 1;
const WIRE_LEN = 2;
const WIRE_FIXED32 = 5;

/** A growing byte buffer. */
class Writer {
  #bytes = new Uint8Array(256);
  #at = 0;

  #room(n: number): void {
    if (this.#at + n <= this.#bytes.length) {
      return;
    }
    const grown = new Uint8Array(Math.max(this.#bytes.length * 2, this.#at + n));
    grown.set(this.#bytes.subarray(0, this.#at));
    this.#bytes = grown;
  }

  byte(b: number): void {
    this.#room(1);
    this.#bytes[this.#at++] = b;
  }

  bytes(b: Uint8Array): void {
    this.#room(b.length);
    this.#bytes.set(b, this.#at);
    this.#at += b.length;
  }

  /** An unsigned varint of `v`, at most 64 bits. */
  varint(v: bigint): void {
    while (v >= 0x80n) {
      this.byte(Number(v & 0x7fn) | 0x80);
      v >>= 7n;
    }
    this.byte(Number(v));
  }

  tag(number: number, wire: number): void {
    this.varint(BigInt(number * 8 + wire));
  }

  done(): Uint8Array {
    return this.#bytes.slice(0, this.#at);
  }
}

const UTF8 = new TextEncoder();

/** An integer field's value as a bigint: a number must be a safe integer. */
function integer(value: unknown, where: string): bigint {
  if (typeof value === "bigint") {
    return value;
  }
  if (typeof value === "number" && Number.isSafeInteger(value)) {
    return BigInt(value);
  }
  throw new TypeError(`${where} must be an integer, not ${String(value)}`);
}

/** The varint bits of a scalar of the varint type `type`. */
function varintBits(type: ScalarType, value: unknown, where: string): bigint {
  if (type === "bool") {
    if (typeof value !== "boolean") {
      throw new TypeError(`${where} must be a boolean`);
    }
    return value ? 1n : 0n;
  }
  const v = integer(value, where);
  const [bits, signed] = type === "uint32" ? [32, false] : type === "uint64" ? [64, false] : type === "int64" ? [64, true] : [32, true];
  const fits = signed ? BigInt.asIntN(bits, v) === v : BigInt.asUintN(bits, v) === v;
  if (!fits) {
    throw new RangeError(`${where} is ${v}, outside ${type}`);
  }
  // A negative int32, enum or int64 is written as 64 bits of two's complement.
  return BigInt.asUintN(64, v);
}

/** Whether a scalar outside a oneof holds its default, which is left out. */
function isDefault(type: ScalarType, value: unknown): boolean {
  switch (type) {
    case "string":
      return value === "";
    case "bool":
      return value === false;
    case "double":
      return Object.is(value, 0);
    default:
      return value === 0 || value === 0n;
  }
}

function writeDouble(w: Writer, value: unknown, where: string): void {
  if (typeof value !== "number") {
    throw new TypeError(`${where} must be a number`);
  }
  const b = new Uint8Array(8);
  new DataView(b.buffer).setFloat64(0, value, true);
  w.bytes(b);
}

function writeString(w: Writer, value: unknown, where: string): void {
  if (typeof value !== "string") {
    throw new TypeError(`${where} must be a string`);
  }
  if (!value.isWellFormed()) {
    throw new RangeError(`${where} holds a lone surrogate, which UTF-8 cannot spell`);
  }
  const b = UTF8.encode(value);
  w.varint(BigInt(b.length));
  w.bytes(b);
}

/** One value of a scalar field, without its tag. */
function writeScalar(w: Writer, type: ScalarType, value: unknown, where: string): void {
  if (type === "string") {
    writeString(w, value, where);
  } else if (type === "double") {
    writeDouble(w, value, where);
  } else {
    w.varint(varintBits(type, value, where));
  }
}

function isMessageType(type: ScalarType | MessageName): type is MessageName {
  return type in MESSAGES;
}

function writeField(w: Writer, message: string, spec: FieldSpec, value: unknown): void {
  const where = `${message}.${spec.name}`;
  const { type } = spec;
  if (spec.repeated) {
    if (!Array.isArray(value)) {
      throw new TypeError(`${where} must be an array`);
    }
    if (value.length === 0) {
      return;
    }
    if (isMessageType(type)) {
      for (const item of value) {
        w.tag(spec.number, WIRE_LEN);
        writeLengthDelimited(w, encode(type, item as Message));
      }
    } else if (type === "string") {
      for (const item of value) {
        w.tag(spec.number, WIRE_LEN);
        writeString(w, item, where);
      }
    } else {
      const packed = new Writer();
      for (const item of value) {
        writeScalar(packed, type, item, where);
      }
      w.tag(spec.number, WIRE_LEN);
      writeLengthDelimited(w, packed.done());
    }
    return;
  }
  if (isMessageType(type)) {
    w.tag(spec.number, WIRE_LEN);
    writeLengthDelimited(w, encode(type, value as Message));
    return;
  }
  if (spec.oneof === null && isDefault(type, value)) {
    return;
  }
  w.tag(spec.number, type === "string" ? WIRE_LEN : type === "double" ? WIRE_FIXED64 : WIRE_VARINT);
  writeScalar(w, type, value, where);
}

function writeLengthDelimited(w: Writer, body: Uint8Array): void {
  w.varint(BigInt(body.length));
  w.bytes(body);
}

/**
 * The bytes of `value` as the message `message`: its known fields in the
 * order of their numbers, then its unknown ones. Throws TypeError for a
 * field of the wrong type and RangeError for a number its type cannot hold;
 * a key that is no field of the message is a TypeError.
 */
export function encode(message: MessageName, value: Message): Uint8Array {
  if (typeof value !== "object" || value === null) {
    throw new TypeError(`a ${message} must be an object`);
  }
  const specs = fieldsOf(message);
  for (const key of Object.keys(value)) {
    if (key !== "$unknown" && !specs.some((s) => s.name === key)) {
      throw new TypeError(`${message} has no field ${JSON.stringify(key)}`);
    }
  }
  const w = new Writer();
  for (const spec of specs) {
    const v = value[spec.name];
    if (v !== undefined) {
      writeField(w, message, spec, v);
    }
  }
  if (value.$unknown !== undefined) {
    w.bytes(value.$unknown);
  }
  return w.done();
}

// ---- decoding ---------------------------------------------------------------------

const TEXT = new TextDecoder("utf-8", { fatal: true });

/** A reader of one message's bytes. */
class Reader {
  readonly #bytes: Uint8Array;
  #at: number;
  readonly #end: number;

  constructor(bytes: Uint8Array, at = 0, end = bytes.length) {
    this.#bytes = bytes;
    this.#at = at;
    this.#end = end;
  }

  get at(): number {
    return this.#at;
  }

  get done(): boolean {
    return this.#at >= this.#end;
  }

  varint(): bigint {
    let v = 0n;
    for (let shift = 0n; shift < 70n; shift += 7n) {
      if (this.#at >= this.#end) {
        throw new RangeError("the bytes end inside a varint");
      }
      const b = this.#bytes[this.#at++] as number;
      v |= BigInt(b & 0x7f) << shift;
      if (b < 0x80) {
        return BigInt.asUintN(64, v);
      }
    }
    throw new RangeError("a varint is longer than ten bytes");
  }

  take(n: number): Uint8Array {
    if (n > this.#end - this.#at) {
      throw new RangeError("a field's length runs past the end of its message");
    }
    const out = this.#bytes.subarray(this.#at, this.#at + n);
    this.#at += n;
    return out;
  }

  slice(from: number): Uint8Array {
    return this.#bytes.slice(from, this.#at);
  }
}

/** The value of a varint-typed scalar of type `type` from its bits. */
function fromBits(type: ScalarType, bits: bigint): unknown {
  switch (type) {
    case "bool":
      return bits !== 0n;
    case "int64":
      return BigInt.asIntN(64, bits);
    case "uint64":
      return bits;
    case "uint32":
      return Number(BigInt.asUintN(32, bits));
    default:
      return Number(BigInt.asIntN(32, bits));
  }
}

function readScalar(r: Reader, type: ScalarType): unknown {
  if (type === "double") {
    const b = r.take(8);
    return new DataView(b.buffer, b.byteOffset, 8).getFloat64(0, true);
  }
  return fromBits(type, r.varint());
}

/** The wire type a field of `spec` is written with, unpacked. */
function wireOf(spec: FieldSpec): number {
  if (isMessageType(spec.type) || spec.type === "string") {
    return WIRE_LEN;
  }
  return spec.type === "double" ? WIRE_FIXED64 : WIRE_VARINT;
}

/** Skips the payload of a field of wire type `wire`. */
function skip(r: Reader, wire: number): void {
  if (wire === WIRE_VARINT) {
    r.varint();
  } else if (wire === WIRE_FIXED64) {
    r.take(8);
  } else if (wire === WIRE_LEN) {
    r.take(Number(r.varint()));
  } else if (wire === WIRE_FIXED32) {
    r.take(4);
  } else {
    throw new RangeError(`a field of wire type ${wire}, which the plan wire does not use`);
  }
}

function appendUnknown(out: Message, bytes: Uint8Array): void {
  const before = out.$unknown;
  if (before === undefined) {
    out.$unknown = bytes;
    return;
  }
  const joined = new Uint8Array(before.length + bytes.length);
  joined.set(before);
  joined.set(bytes, before.length);
  out.$unknown = joined;
}

/** Clears the other members of `spec`'s oneof, as setting one member does. */
function clearOneof(out: Message, message: string, spec: FieldSpec): void {
  if (spec.oneof === null) {
    return;
  }
  for (const other of fieldsOf(message as MessageName)) {
    if (other.oneof === spec.oneof && other !== spec) {
      delete out[other.name];
    }
  }
}

function decodeInto(message: MessageName, r: Reader, out: Message): void {
  const known = BY_NUMBER.get(message) as ReadonlyMap<number, FieldSpec>;
  while (!r.done) {
    const start = r.at;
    const key = r.varint();
    const number = Number(key >> 3n);
    const wire = Number(key & 7n);
    if (number === 0) {
      throw new RangeError(`${message} holds a field numbered 0`);
    }
    const spec = known.get(number);
    const packable = spec !== undefined && spec.repeated && !isMessageType(spec.type) && spec.type !== "string";
    if (spec === undefined || (wire !== wireOf(spec) && !(packable && wire === WIRE_LEN))) {
      skip(r, wire);
      appendUnknown(out, r.slice(start));
      continue;
    }
    const { type } = spec;
    if (isMessageType(type)) {
      const body = r.take(Number(r.varint()));
      if (spec.repeated) {
        const list = (out[spec.name] ??= []) as Message[];
        const item: Message = {};
        decodeInto(type, new Reader(body), item);
        list.push(item);
      } else {
        clearOneof(out, message, spec);
        const item = (out[spec.name] ??= {}) as Message;
        decodeInto(type, new Reader(body), item);
      }
      continue;
    }
    if (type === "string") {
      const text = TEXT.decode(r.take(Number(r.varint())));
      if (spec.repeated) {
        ((out[spec.name] ??= []) as string[]).push(text);
      } else if (text === "") {
        // A default the engine spelled out is the same as none.
        delete out[spec.name];
      } else {
        out[spec.name] = text;
      }
      continue;
    }
    if (spec.repeated) {
      const list = (out[spec.name] ??= []) as unknown[];
      if (wire === WIRE_LEN) {
        const packed = new Reader(r.take(Number(r.varint())));
        while (!packed.done) {
          list.push(readScalar(packed, type));
        }
      } else {
        list.push(readScalar(r, type));
      }
      continue;
    }
    const value = readScalar(r, type);
    if (isDefault(type, value)) {
      // A default the engine spelled out is the same as none.
      delete out[spec.name];
    } else {
      out[spec.name] = value;
    }
  }
}

/**
 * The message `message` that `bytes` hold. A field this module does not
 * know is kept as its bytes in `$unknown`. Throws RangeError for bytes that
 * are no protobuf message (a truncated field, a varint past ten bytes, a
 * field numbered 0 or of a wire type the plan wire does not use) and
 * TypeError for a string that is not UTF-8.
 */
export function decode(message: MessageName, bytes: Uint8Array): Message {
  const out: Message = {};
  decodeInto(message, new Reader(bytes), out);
  return out;
}

// DataType, the data types of a lazy frame in the shape of nodejs-polars:
// what `Expr.cast` and `str.strptime` take. Each is the type a cast of the plan targets
// (plan_tree.ts, CastTarget), as komira's polars-shaped Python frame names
// its dtypes (python/komira/pl/_expr.py, _CAST_NUMERIC and _CAST_ARROW).

import { UnsupportedOperation } from "./errors.ts";
import type { CastTarget, TimeUnit } from "./plan_tree.ts";

let targetOf: (dtype: DataType) => CastTarget;

/**
 * A data type, in the shape of nodejs-polars' `DataType`: the members are
 * `DataType.Bool`, the signed integers `Int8` to `Int64`, the unsigned
 * `UInt8` to `UInt64`, `Float32`, `Float64`, the string type `Utf8`
 * (also named `String`), `Date`, and `Datetime(unit)`. `Expr.cast` takes
 * one of the others, and refuses a cast to a `Date` or a `Datetime` from
 * another type; `Expr.str.strptime` takes a `Date` or a `Datetime`.
 */
export class DataType {
  readonly #name: string;
  readonly #target: CastTarget;

  static {
    targetOf = (dtype) => dtype.#target;
  }

  private constructor(name: string, target: CastTarget) {
    this.#name = name;
    this.#target = target;
  }

  /** A boolean. */
  static readonly Bool: DataType = new DataType("Bool", "bool");
  /** A signed 8-bit integer. */
  static readonly Int8: DataType = new DataType("Int8", "int8");
  /** A signed 16-bit integer. */
  static readonly Int16: DataType = new DataType("Int16", "int16");
  /** A signed 32-bit integer. */
  static readonly Int32: DataType = new DataType("Int32", "int32");
  /** A signed 64-bit integer. */
  static readonly Int64: DataType = new DataType("Int64", "int64");
  /** An unsigned 8-bit integer. */
  static readonly UInt8: DataType = new DataType("UInt8", "uint8");
  /** An unsigned 16-bit integer. */
  static readonly UInt16: DataType = new DataType("UInt16", "uint16");
  /** An unsigned 32-bit integer. */
  static readonly UInt32: DataType = new DataType("UInt32", "uint32");
  /** An unsigned 64-bit integer. */
  static readonly UInt64: DataType = new DataType("UInt64", "uint64");
  /** A 32-bit float. */
  static readonly Float32: DataType = new DataType("Float32", "float32");
  /** A 64-bit float. */
  static readonly Float64: DataType = new DataType("Float64", "float64");
  /** A UTF-8 string. */
  static readonly Utf8: DataType = new DataType("Utf8", "string");
  /** A UTF-8 string: the same type as `Utf8`. */
  static readonly String: DataType = new DataType("String", "string");
  /** A calendar date, a count of days since the Unix epoch. */
  static readonly Date: DataType = new DataType("Date", "date32");

  /**
   * A date and time of day with no time zone, a count of `timeUnit` ("ms",
   * "us" or "ns"; "us" when undefined) since the Unix epoch. A time zone is
   * refused: a komira Datetime has none.
   */
  static Datetime(timeUnit: "ms" | "us" | "ns" = "us", timeZone?: string | null): DataType {
    if (timeUnit !== "ms" && timeUnit !== "us" && timeUnit !== "ns") {
      throw new RangeError(`Datetime: the time unit must be 'ms', 'us' or 'ns', not ${JSON.stringify(timeUnit)}`);
    }
    if (timeZone !== undefined && timeZone !== null) {
      throw new UnsupportedOperation(`Datetime: the time zone ${JSON.stringify(timeZone)} is not supported: a komira Datetime has no time zone`);
    }
    return new DataType(`Datetime('${timeUnit}')`, `timestamp_${timeUnit satisfies TimeUnit}`);
  }

  /** The type's nodejs-polars name, `Int64` say. */
  toString(): string {
    return this.#name;
  }
}

/** The cast target of `dtype`: TypeError for a value that is no DataType. */
export function castTarget(dtype: unknown, verb: string): CastTarget {
  if (!(dtype instanceof DataType)) {
    throw new TypeError(`${verb} takes a DataType, DataType.Int64 say, not ${dtype === null ? "null" : typeof dtype}`);
  }
  return targetOf(dtype);
}

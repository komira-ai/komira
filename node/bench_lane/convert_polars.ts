// A nodejs-polars DataFrame (the collected answer of a lazy query) as an
// `Answer`: the declared type of each column from its polars type.

import { Refusal, arrayCells, checkNames, type Answer, type ColumnView, type Kind } from "./convert.ts";

/** The parts of a nodejs-polars DataFrame this module reads. */
export interface PolarsFrame {
  readonly columns: string[];
  readonly dtypes: readonly { readonly variant: string }[];
  readonly height: number;
  getColumns(): readonly { toArray(): unknown[] }[];
}

/** The declared type and rendering of each polars type the protocol has a declared type for, by the type's name. */
const TYPES: Readonly<Record<string, { type: string; kind: Kind }>> = {
  Bool: { type: "BOOLEAN", kind: "bool" },
  Date: { type: "DATE", kind: "date" },
  Float32: { type: "FLOAT", kind: "float32" },
  Float64: { type: "DOUBLE", kind: "float64" },
  Int16: { type: "SMALLINT", kind: "int" },
  Int32: { type: "INTEGER", kind: "int" },
  Int64: { type: "BIGINT", kind: "int" },
  Int8: { type: "TINYINT", kind: "int" },
  String: { type: "VARCHAR", kind: "string" },
  UInt16: { type: "USMALLINT", kind: "int" },
  UInt32: { type: "UINTEGER", kind: "int" },
  UInt64: { type: "UBIGINT", kind: "int" },
  UInt8: { type: "UTINYINT", kind: "int" },
};

/** The answer of `df`; a column of a type the protocol cannot declare is refused as `result_type_unsupported`. */
export function polarsAnswer(df: PolarsFrame): Answer {
  checkNames(df.columns);
  const columns: ColumnView[] = df.columns.map((name, index) => {
    const variant = (df.dtypes[index] as { variant: string }).variant;
    const d = Object.hasOwn(TYPES, variant) ? (TYPES[variant] as { type: string; kind: Kind }) : null;
    if (d === null) {
      throw new Refusal("result_type_unsupported", `column ${JSON.stringify(name)} has the polars type ${variant}`);
    }
    return { name, ...d, scale: 0, cells: () => arrayCells((df.getColumns()[index] as { toArray(): unknown[] }).toArray()) };
  });
  return { rowCount: df.height, columns };
}

// An Arrow table (komira's answer, read whole) as an `Answer`: the declared
// type of each column from its Arrow type, as the protocol's table gives them.

import { DataType, DateUnit, Precision, type Table } from "apache-arrow";

import { Refusal, checkNames, type Answer, type ColumnView, type Kind } from "./convert.ts";

/** The declared type and rendering of an Arrow type, or null for a type the protocol has no declared type for. */
function describe(type: DataType): { type: string; kind: Kind; scale: number } | null {
  if (DataType.isInt(type)) {
    const names = type.isSigned ? ["TINYINT", "SMALLINT", "INTEGER", "BIGINT"] : ["UTINYINT", "USMALLINT", "UINTEGER", "UBIGINT"];
    // The widths of an Arrow integer are 8, 16, 32 and 64.
    return { type: names[Math.log2(type.bitWidth) - 3] as string, kind: "int", scale: 0 };
  }
  if (DataType.isFloat(type)) {
    if (type.precision === Precision.SINGLE) {
      return { type: "FLOAT", kind: "float32", scale: 0 };
    }
    return type.precision === Precision.DOUBLE ? { type: "DOUBLE", kind: "float64", scale: 0 } : null;
  }
  if (DataType.isDecimal(type)) {
    return type.bitWidth === 128 ? { type: `DECIMAL(${type.precision},${type.scale})`, kind: "decimal", scale: type.scale } : null;
  }
  if (DataType.isUtf8(type) || DataType.isLargeUtf8(type)) {
    return { type: "VARCHAR", kind: "string", scale: 0 };
  }
  if (DataType.isDate(type)) {
    return type.unit === DateUnit.DAY ? { type: "DATE", kind: "date", scale: 0 } : null;
  }
  return DataType.isBool(type) ? { type: "BOOLEAN", kind: "bool", scale: 0 } : null;
}

/** The answer of `table`; a column of a type the protocol cannot declare is refused as `result_type_unsupported`. */
export function arrowAnswer(table: Table): Answer {
  checkNames(table.schema.fields.map((f) => f.name));
  const columns: ColumnView[] = table.schema.fields.map((field, index) => {
    const valueType = DataType.isDictionary(field.type) ? field.type.dictionary : field.type;
    const d = describe(valueType);
    if (d === null) {
      throw new Refusal("result_type_unsupported", `column ${JSON.stringify(field.name)} has the Arrow type ${String(field.type)}`);
    }
    return { name: field.name, ...d, cells: () => table.getChildAt(index) as { length: number; get(row: number): unknown } };
  });
  return { rowCount: table.numRows, columns };
}

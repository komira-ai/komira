// The answer of a query as the protocol sends it (README.md, "The protocol"):
// the declared type of each column, and the rows as one line of JSON in the
// form DuckDB's `.mode json` prints. A library's own result (a nodejs-polars
// DataFrame, an Arrow table) is first described as an `Answer`; this module
// renders it and holds the rules that do not depend on the library.

/** The query cannot be answered by this library: the protocol's `refused` reply, naming a construct. */
export class Refusal extends Error {
  readonly construct: string;

  constructor(construct: string, message: string = construct) {
    super(message);
    this.name = "Refusal";
    this.construct = construct;
  }
}

/** How a column's values are written as JSON. */
export type Kind = "bool" | "date" | "decimal" | "float32" | "float64" | "int" | "string";

/** Random access to the values of one column. */
export interface Cells {
  readonly length: number;
  get(row: number): unknown;
}

/**
 * One column of an answer. `type` is the declared type of the protocol;
 * `scale` is the scale of a decimal and 0 for every other kind. `cells` reads
 * the values only when the rows are rendered, so a timed run never pays for it.
 */
export interface ColumnView {
  readonly name: string;
  readonly type: string;
  readonly kind: Kind;
  readonly scale: number;
  cells(): Cells;
}

/** The whole answer of one query. */
export interface Answer {
  readonly rowCount: number;
  readonly columns: readonly ColumnView[];
}

/** The columns' names must be unique: the rows are objects keyed by them. */
export function checkNames(names: readonly string[]): void {
  const seen = new Set<string>();
  for (const name of names) {
    if (seen.has(name)) {
      throw new Error(`the answer has two columns named ${JSON.stringify(name)}`);
    }
    seen.add(name);
  }
}

/** An Array as cells. */
export function arrayCells(values: readonly unknown[]): Cells {
  return { length: values.length, get: (row) => values[row] };
}

/** The shortest decimal text that is the float32 `x` (JavaScript's own `String` would print the double's digits). */
function float32Text(x: number): string {
  let digits = 1;
  while (Math.fround(Number(x.toPrecision(digits))) !== x) {
    digits++;
  }
  return String(Number(x.toPrecision(digits)));
}

/** A float as a JSON value: the shortest text that reads back as the same number, `NaN`, `Infinity` and `-Infinity` bare. */
export function floatText(x: number, single: boolean): string {
  if (Number.isNaN(x)) {
    return "NaN";
  }
  if (x === Infinity) {
    return "Infinity";
  }
  if (x === -Infinity) {
    return "-Infinity";
  }
  if (Object.is(x, -0)) {
    return "-0";
  }
  return single ? float32Text(x) : String(x);
}

/** The exact text of the decimal whose unscaled value is the two's complement number of `words` (little endian 32-bit words), with `scale` digits after the point. */
export function decimalText(words: ArrayLike<number>, scale: number): string {
  let value = 0n;
  for (let i = words.length - 1; i >= 0; i--) {
    value = (value << 32n) | BigInt(words[i] as number);
  }
  if (value >> BigInt(32 * words.length - 1) !== 0n) {
    value -= 1n << BigInt(32 * words.length);
  }
  const negative = value < 0n;
  const digits = (negative ? -value : value).toString().padStart(scale + 1, "0");
  const whole = digits.slice(0, digits.length - scale);
  const text = scale > 0 ? `${whole}.${digits.slice(digits.length - scale)}` : whole;
  return negative ? `-${text}` : text;
}

/** A date as `YYYY-MM-DD`: `value` is the milliseconds since the epoch of its midnight in UTC, as a number or a Date. */
export function dateText(value: unknown): string {
  const ms = value instanceof Date ? value.getTime() : Number(value);
  if (!Number.isFinite(ms)) {
    throw new Error(`a date column holds ${String(value)}, which is no date`);
  }
  const iso = new Date(ms).toISOString();
  if (iso.length !== 24) {
    throw new Error(`the date ${iso} is outside 0000-01-01 to 9999-12-31`);
  }
  return iso.slice(0, 10);
}

/** One value as JSON text. */
export function cellText(kind: Kind, scale: number, value: unknown): string {
  if (value === null || value === undefined) {
    return "null";
  }
  switch (kind) {
    case "bool":
      return value === true ? "true" : "false";
    case "date":
      return JSON.stringify(dateText(value));
    case "decimal":
      return JSON.stringify(decimalText(value as ArrayLike<number>, scale));
    case "float32":
      return floatText(Number(value), true);
    case "float64":
      return floatText(Number(value), false);
    case "int":
      return String(value as bigint | number);
    case "string":
      return JSON.stringify(String(value));
  }
}

/** The rows of `answer` as one JSON array of objects, keys in column order. */
export function rowsText(answer: Answer): string {
  const keys = answer.columns.map((c) => `${JSON.stringify(c.name)}:`);
  const cells = answer.columns.map((c) => c.cells());
  const rows: string[] = [];
  for (let row = 0; row < answer.rowCount; row++) {
    const fields: string[] = [];
    for (let c = 0; c < cells.length; c++) {
      const column = answer.columns[c] as ColumnView;
      fields.push(keys[c] + cellText(column.kind, column.scale, (cells[c] as Cells).get(row)));
    }
    rows.push(`{${fields.join(",")}}`);
  }
  return `[${rows.join(",")}]`;
}

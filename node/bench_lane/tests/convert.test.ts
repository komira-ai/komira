// The answer conversion (convert.ts, convert_arrow.ts, convert_polars.ts): how
// values are written as JSON, the declared type of each Arrow and polars type,
// and the refusal of a type the protocol cannot declare.

import assert from "node:assert/strict";
import { test } from "node:test";

import * as arrow from "apache-arrow";
import pl from "nodejs-polars";

import {
  Refusal,
  arrayCells,
  cellText,
  checkNames,
  dateText,
  decimalText,
  floatText,
  rowsText,
  type Answer,
  type ColumnView,
} from "../convert.ts";
import { arrowAnswer } from "../convert_arrow.ts";
import { polarsAnswer, type PolarsFrame } from "../convert_polars.ts";

/** The refusal `f` throws: its construct. */
function refusedAs(f: () => unknown): string {
  try {
    f();
  } catch (e) {
    assert.ok(e instanceof Refusal, `${String(e)} is not a Refusal`);
    return e.construct;
  }
  return assert.fail("nothing was refused");
}

function column(name: string, kind: ColumnView["kind"], values: unknown[], scale = 0): ColumnView {
  return { name, type: "T", kind, scale, cells: () => arrayCells(values) };
}

test("a float is written in the shortest form that reads back, with NaN and the infinities as bare words", () => {
  const cases: [number, string][] = [
    [0.1, "0.1"],
    [1, "1"],
    [-2.5, "-2.5"],
    [1e21, "1e+21"],
    [1e-7, "1e-7"],
    [123456789.123456789, "123456789.12345679"],
    [5e-324, "5e-324"],
    [NaN, "NaN"],
    [Infinity, "Infinity"],
    [-Infinity, "-Infinity"],
    [-0, "-0"],
    [0, "0"],
  ];
  for (const [x, text] of cases) {
    assert.equal(floatText(x, false), text, String(x));
  }
});

test("a FLOAT is written in the shortest form that reads back as the same single-precision number", () => {
  const cases: [number, string][] = [
    [Math.fround(0.1), "0.1"],
    [Math.fround(16777216), "16777216"],
    [Math.fround(1.1), "1.1"],
    [Math.fround(3.4028234663852886e38), "3.4028235e+38"],
    [Math.fround(1e-10), "1e-10"],
    [NaN, "NaN"],
    [-Infinity, "-Infinity"],
  ];
  for (const [x, text] of cases) {
    assert.equal(floatText(x, true), text, String(x));
  }
});

test("a decimal is its exact value with its scale's digits: signs, leading zeros, scale 0 and 128 bits", () => {
  const cases: [number[], number, string][] = [
    [[12345, 0, 0, 0], 2, "123.45"],
    [[5, 0, 0, 0], 2, "0.05"],
    [[0, 0, 0, 0], 4, "0.0000"],
    [[7, 0, 0, 0], 0, "7"],
    [[0xffffff9c, 0xffffffff, 0xffffffff, 0xffffffff], 2, "-1.00"],
    [[0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff], 0, "-1"],
    // 2**100, which a double cannot hold exactly.
    [[0, 0, 0, 16], 0, "1267650600228229401496703205376"],
  ];
  for (const [words, scale, text] of cases) {
    assert.equal(decimalText(words, scale), text, `${words.join(",")} scale ${scale}`);
  }
  // The largest DECIMAL(38,2) value, 38 nines.
  const big = BigInt("9".repeat(38));
  const words = [0, 1, 2, 3].map((i) => Number((big >> BigInt(32 * i)) & 0xffffffffn));
  assert.equal(decimalText(words, 2), `${"9".repeat(36)}.99`);
});

test("a date is YYYY-MM-DD of its UTC midnight, from a Date or from milliseconds", () => {
  assert.equal(dateText(0), "1970-01-01");
  assert.equal(dateText(new Date(Date.UTC(1995, 2, 15))), "1995-03-15");
  assert.equal(dateText(-86400000), "1969-12-31");
  assert.equal(dateText(Date.UTC(9999, 11, 31)), "9999-12-31");
});

test("a value that is no date, or a date beyond year 9999, is an error, not a wrong text", () => {
  assert.throws(() => dateText("soon"), /is no date/);
  assert.throws(() => dateText(Date.UTC(10000, 0, 1)), /outside 0000-01-01 to 9999-12-31/);
  assert.throws(() => dateText(-62167219200001), /outside 0000-01-01 to 9999-12-31/);
});

test("each kind of value is written as its JSON form, and NULL as null whatever the kind", () => {
  assert.equal(cellText("int", 0, 5), "5");
  assert.equal(cellText("int", 0, -9223372036854775808n), "-9223372036854775808");
  assert.equal(cellText("float64", 0, 2.5), "2.5");
  assert.equal(cellText("float32", 0, Math.fround(0.1)), "0.1");
  assert.equal(cellText("decimal", 2, new Uint32Array([12345, 0, 0, 0])), '"123.45"');
  assert.equal(cellText("date", 0, new Date(0)), '"1970-01-01"');
  assert.equal(cellText("string", 0, 'a"b\\c\né'), '"a\\"b\\\\c\\né"');
  assert.equal(cellText("bool", 0, true), "true");
  assert.equal(cellText("bool", 0, false), "false");
  for (const kind of ["bool", "date", "decimal", "float32", "float64", "int", "string"] as const) {
    assert.equal(cellText(kind, 0, null), "null", kind);
    assert.equal(cellText(kind, 0, undefined), "null", kind);
  }
});

test("rows are one JSON array of objects with the keys in column order, and no rows is []", () => {
  const answer: Answer = {
    rowCount: 3,
    columns: [
      column("id", "int", [1, 2, 3]),
      column("share", "float64", [0.5, NaN, null]),
      column("name", "string", ["a", null, "c"]),
      column("day", "date", [new Date(0), null, new Date(86400000)]),
      column("price", "decimal", [new Uint32Array([100, 0, 0, 0]), null, new Uint32Array([5, 0, 0, 0])], 2),
    ],
  };
  assert.equal(
    rowsText(answer),
    '[{"id":1,"share":0.5,"name":"a","day":"1970-01-01","price":"1.00"},' +
      '{"id":2,"share":NaN,"name":null,"day":null,"price":null},' +
      '{"id":3,"share":null,"name":"c","day":"1970-01-02","price":"0.05"}]',
  );
  assert.equal(rowsText({ rowCount: 0, columns: [column("id", "int", [])] }), "[]");
});

test("two columns of one name are refused: the rows are objects keyed by name", () => {
  assert.doesNotThrow(() => checkNames(["a", "b"]));
  assert.throws(() => checkNames(["a", "b", "a"]), /two columns named "a"/);
});

/** One column per Arrow type the protocol declares, two rows each. */
function arrowTable(): arrow.Table {
  const v = (type: arrow.DataType, values: unknown[]): arrow.Vector => arrow.vectorFromArray(values as never[], type);
  const decimal = new arrow.Vector([
    arrow.makeData({
      type: new arrow.Decimal(2, 10, 128),
      length: 2,
      data: new Uint32Array([12345, 0, 0, 0, 0xffffff9c, 0xffffffff, 0xffffffff, 0xffffffff]),
    }),
  ]);
  return new arrow.Table({
    i8: v(new arrow.Int8(), [1, null]),
    i16: v(new arrow.Int16(), [-2, null]),
    i32: v(new arrow.Int32(), [3, null]),
    i64: v(new arrow.Int64(), [-9223372036854775808n, null]),
    u8: v(new arrow.Uint8(), [4, null]),
    u16: v(new arrow.Uint16(), [5, null]),
    u32: v(new arrow.Uint32(), [6, null]),
    u64: v(new arrow.Uint64(), [18446744073709551615n, null]),
    f32: v(new arrow.Float32(), [0.1, null]),
    f64: v(new arrow.Float64(), [NaN, null]),
    dec: decimal,
    str: v(new arrow.Utf8(), ['a"b', null]),
    big: v(new arrow.LargeUtf8(), ["x", null]),
    dict: v(new arrow.Dictionary(new arrow.Utf8(), new arrow.Int32()), ["p", null]),
    day: v(new arrow.DateDay(), [new Date(Date.UTC(2020, 0, 5)), null]),
    flag: v(new arrow.Bool(), [true, null]),
  });
}

test("an Arrow table is declared by the table of the contract: integers, floats, decimal(p,s), text, a decoded dictionary, date32, bool", () => {
  const answer = arrowAnswer(arrowTable());
  assert.equal(answer.rowCount, 2);
  assert.deepEqual(
    answer.columns.map((c) => [c.name, c.type]),
    [
      ["i8", "TINYINT"],
      ["i16", "SMALLINT"],
      ["i32", "INTEGER"],
      ["i64", "BIGINT"],
      ["u8", "UTINYINT"],
      ["u16", "USMALLINT"],
      ["u32", "UINTEGER"],
      ["u64", "UBIGINT"],
      ["f32", "FLOAT"],
      ["f64", "DOUBLE"],
      ["dec", "DECIMAL(10,2)"],
      ["str", "VARCHAR"],
      ["big", "VARCHAR"],
      ["dict", "VARCHAR"],
      ["day", "DATE"],
      ["flag", "BOOLEAN"],
    ],
  );
});

test("an Arrow table's rows are written exactly: int64 beyond 2**53, NaN, an exact decimal, a decoded dictionary, a date", () => {
  assert.equal(
    rowsText(arrowAnswer(arrowTable())),
    '[{"i8":1,"i16":-2,"i32":3,"i64":-9223372036854775808,"u8":4,"u16":5,"u32":6,"u64":18446744073709551615,' +
      '"f32":0.1,"f64":NaN,"dec":"123.45","str":"a\\"b","big":"x","dict":"p","day":"2020-01-05","flag":true},' +
      '{"i8":null,"i16":null,"i32":null,"i64":null,"u8":null,"u16":null,"u32":null,"u64":null,' +
      '"f32":null,"f64":null,"dec":"-1.00","str":null,"big":null,"dict":null,"day":null,"flag":null}]',
  );
});

test("an Arrow type with no declared type is refused as result_type_unsupported, a nested or odd one too", () => {
  const v = (type: arrow.DataType, values: unknown[]): arrow.Vector => arrow.vectorFromArray(values as never[], type);
  const unsupported: [string, arrow.Vector][] = [
    ["timestamp", v(new arrow.TimestampMillisecond(), [1])],
    ["list", v(new arrow.List(new arrow.Field("item", new arrow.Int32())), [[1]])],
    ["date64", v(new arrow.DateMillisecond(), [new Date(0)])],
    ["float16", v(new arrow.Float16(), [1])],
    ["decimal256", new arrow.Vector([arrow.makeData({ type: new arrow.Decimal(2, 10, 256), length: 1, data: new Uint32Array(8) })])],
  ];
  for (const [what, vector] of unsupported) {
    assert.equal(
      refusedAs(() => arrowAnswer(new arrow.Table({ col: vector }))),
      "result_type_unsupported",
      what,
    );
  }
});

test("an Arrow table with two columns of one name is refused", () => {
  const field = (): arrow.Field => new arrow.Field("a", new arrow.Int32());
  const table = { schema: { fields: [field(), field()] }, numRows: 0 } as unknown as arrow.Table;
  assert.throws(() => arrowAnswer(table), /two columns named "a"/);
});

test("a dictionary of an undeclared type is refused by the type it decodes to", () => {
  const dictionary = new arrow.Dictionary(new arrow.TimestampMillisecond(), new arrow.Int32());
  const table = { schema: { fields: [new arrow.Field("c", dictionary)] }, numRows: 0 } as unknown as arrow.Table;
  assert.equal(
    refusedAs(() => arrowAnswer(table)),
    "result_type_unsupported",
  );
});

/** A polars frame of one column per type the protocol declares, two rows each. */
function polarsFrame(): ReturnType<typeof pl.DataFrame> {
  return pl.DataFrame([
    pl.Series("i8", [1, null], pl.Int8),
    pl.Series("i16", [-2, null], pl.Int16),
    pl.Series("i32", [3, null], pl.Int32),
    pl.Series("i64", [-4, null], pl.Int64),
    pl.Series("u8", [4, null], pl.UInt8),
    pl.Series("u16", [5, null], pl.UInt16),
    pl.Series("u32", [6, null], pl.UInt32),
    pl.Series("u64", [7n, null], pl.UInt64),
    pl.Series("f32", [0.1, null], pl.Float32),
    pl.Series("f64", [NaN, Infinity], pl.Float64),
    pl.Series("str", ['a"b', null]),
    pl.Series("day", [18000, null], pl.Int32).cast(pl.Date),
    pl.Series("flag", [true, null]),
  ]);
}

test("a polars frame is declared by the same table: its types by name, text as VARCHAR", () => {
  const answer = polarsAnswer(polarsFrame() as unknown as PolarsFrame);
  assert.equal(answer.rowCount, 2);
  assert.deepEqual(
    answer.columns.map((c) => [c.name, c.type]),
    [
      ["i8", "TINYINT"],
      ["i16", "SMALLINT"],
      ["i32", "INTEGER"],
      ["i64", "BIGINT"],
      ["u8", "UTINYINT"],
      ["u16", "USMALLINT"],
      ["u32", "UINTEGER"],
      ["u64", "UBIGINT"],
      ["f32", "FLOAT"],
      ["f64", "DOUBLE"],
      ["str", "VARCHAR"],
      ["day", "DATE"],
      ["flag", "BOOLEAN"],
    ],
  );
});

test("a polars frame's rows are written exactly: NaN and Infinity bare, a single-precision float shortest, a date, NULLs", () => {
  assert.equal(
    rowsText(polarsAnswer(polarsFrame() as unknown as PolarsFrame)),
    '[{"i8":1,"i16":-2,"i32":3,"i64":-4,"u8":4,"u16":5,"u32":6,"u64":7,"f32":0.1,"f64":NaN,"str":"a\\"b","day":"2019-04-14","flag":true},' +
      '{"i8":null,"i16":null,"i32":null,"i64":null,"u8":null,"u16":null,"u32":null,"u64":null,"f32":null,"f64":Infinity,"str":null,"day":null,"flag":null}]',
  );
});

test("a polars type with no declared type is refused as result_type_unsupported", () => {
  const unsupported: [string, ReturnType<typeof pl.Series>][] = [
    ["datetime", pl.Series("c", [1, 2]).cast(pl.Datetime("ms"))],
    ["list", pl.Series("c", [[1], [2]])],
    ["categorical", pl.Series("c", ["x", "y"]).cast(pl.Categorical)],
    ["decimal", pl.Series("c", [1.5, 2]).cast(pl.Decimal(10, 2))],
  ];
  for (const [what, series] of unsupported) {
    assert.equal(
      refusedAs(() => polarsAnswer(pl.DataFrame([series]) as unknown as PolarsFrame)),
      "result_type_unsupported",
      what,
    );
  }
});

test("a polars frame with two columns of one name is refused", () => {
  const frame: PolarsFrame = { columns: ["a", "a"], dtypes: [{ variant: "Int32" }, { variant: "Int32" }], height: 0, getColumns: () => [] };
  assert.throws(() => polarsAnswer(frame), /two columns named "a"/);
});

// The checks the other tests rest on: the reader of the protocol's JSON (bare
// NaN and Infinity) and the comparison of an answer with DuckDB's by the
// runner's rules. Each rule has a case that must be refused.

import assert from "node:assert/strict";
import { test } from "node:test";

import { parseJson } from "./json.ts";
import { departedTypes, difference, floatsEqual, type Expected } from "./reference.ts";

test("the reader reads JSON with NaN, Infinity and -Infinity as numbers and integers beyond 2**53 as bigints", () => {
  assert.deepEqual(parseJson('[1, -2.5, 1e3, NaN, Infinity, -Infinity, 9223372036854775807, -0]'), [1, -2.5, 1000, NaN, Infinity, -Infinity, 9223372036854775807n, 0]);
  assert.deepEqual(parseJson(' {"a": [true, false, null], "b": "x\\ny\\u00e9", "c": {}, "d": []} '), { a: [true, false, null], b: "x\nyé", c: {}, d: [] });
  assert.equal(parseJson('"NaN"'), "NaN");
});

test("the reader refuses text that is not JSON", () => {
  for (const text of ["", "[1,]", "[1 2]", '{"a" 1}', '{"a":1,}', "{1:2}", '"open', "tru", "Nan", "[1] x", "{", "[", "-", "1.", '{"a":1 "b":2}']) {
    assert.throws(() => parseJson(text), SyntaxError, JSON.stringify(text));
  }
});

test("floats are equal within max(1e-9 of the larger magnitude, 1e-6), NaN with NaN, infinities with themselves", () => {
  assert.ok(floatsEqual(1e12, 1e12 + 500));
  assert.ok(!floatsEqual(1e12, 1e12 + 5000));
  assert.ok(floatsEqual(0, 5e-7));
  assert.ok(!floatsEqual(0, 5e-6));
  assert.ok(floatsEqual(NaN, NaN));
  assert.ok(!floatsEqual(NaN, 1));
  assert.ok(!floatsEqual(1, NaN));
  assert.ok(floatsEqual(Infinity, Infinity));
  assert.ok(!floatsEqual(Infinity, -Infinity));
});

const EXPECTED: Expected = {
  columns: ["k", "n", "x", "d", "price"],
  types: ["VARCHAR", "BIGINT", "DOUBLE", "DATE", "DECIMAL(15,2)"],
  rows: [
    ["b", 2, 0.5, "1995-01-02", "10.50"],
    ["a", 1, 1.5, "1995-01-01", "9.00"],
    ["c", 3, null, null, null],
  ],
  order_keys: [[0, true, false]],
};

const REPLY = { row_count: 3, types: ["VARCHAR", "BIGINT", "DOUBLE", "DATE", "DECIMAL(15,2)"] };

function rows(...r: unknown[][]): Record<string, unknown>[] {
  return r.map((cells) => Object.fromEntries(EXPECTED.columns.map((c, i) => [c, cells[i]])));
}

const GOOD = rows(["c", 3, null, null, null], ["b", 2, 0.5, "1995-01-02", "10.50"], ["a", 1, 1.5, "1995-01-01", "9.00"]);

test("an answer equal to DuckDB's, in the ORDER BY's order, agrees", () => {
  assert.equal(difference(EXPECTED, REPLY, GOOD, "typed"), null);
});

test("a float within tolerance agrees and one beyond it does not", () => {
  const near = rows(["c", 3, null, null, null], ["b", 2, 0.5 + 1e-8, "1995-01-02", "10.50"], ["a", 1, 1.5, "1995-01-01", "9.00"]);
  assert.equal(difference(EXPECTED, REPLY, near, "typed"), null);
  const far = rows(["c", 3, null, null, null], ["b", 2, 0.51, "1995-01-02", "10.50"], ["a", 1, 1.5, "1995-01-01", "9.00"]);
  assert.match(difference(EXPECTED, REPLY, far, "typed") ?? "", /no row equal to \["b",2,0.5/);
});

test("a wrong integer, text, date or NULL is a difference", () => {
  const wrong: unknown[][][] = [
    [["c", 3, null, null, null], ["b", 3, 0.5, "1995-01-02", "10.50"], ["a", 1, 1.5, "1995-01-01", "9.00"]],
    [["c", 3, null, null, null], ["bb", 2, 0.5, "1995-01-02", "10.50"], ["a", 1, 1.5, "1995-01-01", "9.00"]],
    [["c", 3, null, null, null], ["b", 2, 0.5, "1995-01-03", "10.50"], ["a", 1, 1.5, "1995-01-01", "9.00"]],
    [["c", 3, null, null, null], ["b", 2, null, "1995-01-02", "10.50"], ["a", 1, 1.5, "1995-01-01", "9.00"]],
    [["c", 3, 0, null, null], ["b", 2, 0.5, "1995-01-02", "10.50"], ["a", 1, 1.5, "1995-01-01", "9.00"]],
    [["c", "3", null, null, null], ["b", 2, 0.5, "1995-01-02", "10.50"], ["a", 1, 1.5, "1995-01-01", "9.00"]],
  ];
  for (const r of wrong) {
    assert.match(difference(EXPECTED, REPLY, rows(...r), "typed") ?? "", /no row equal to/, JSON.stringify(r));
  }
});

test("rows are compared as a multiset: a repeated row needs as many matches, a missing or extra row is a difference", () => {
  const twice: Expected = { ...EXPECTED, rows: [EXPECTED.rows[0] as unknown[], EXPECTED.rows[0] as unknown[]], order_keys: [] };
  const reply = { row_count: 2, types: REPLY.types };
  const b = ["b", 2, 0.5, "1995-01-02", "10.50"];
  assert.equal(difference(twice, reply, rows(b, b), "typed"), null);
  assert.match(difference(twice, reply, rows(b, ["a", 1, 1.5, "1995-01-01", "9.00"]), "typed") ?? "", /no row equal to/);
  assert.match(difference(EXPECTED, REPLY, GOOD.slice(1), "typed") ?? "", /3 rows expected, row_count 3, 2 rows sent/);
  assert.match(difference(EXPECTED, { ...REPLY, row_count: 2 }, GOOD, "typed") ?? "", /3 rows expected, row_count 2, 3 rows sent/);
});

test("the order of the ORDER BY is held, with ties in any order, descending and NULLs placed", () => {
  const swapped = rows(["b", 2, 0.5, "1995-01-02", "10.50"], ["c", 3, null, null, null], ["a", 1, 1.5, "1995-01-01", "9.00"]);
  assert.match(difference(EXPECTED, REPLY, swapped, "typed") ?? "", /rows 0 and 1 are out of the order/);

  const tied: Expected = { ...EXPECTED, rows: [["a", 1, 1.5, "d", "1.00"], ["a", 2, 1.5, "d", "1.00"]], order_keys: [[0, false, false]] };
  const cells = (n: number): unknown[] => ["a", n, 1.5, "d", "1.00"];
  assert.equal(difference(tied, { row_count: 2, types: REPLY.types }, rows(cells(2), cells(1)), "typed"), null);

  const byNumber: Expected = { ...EXPECTED, rows: [["a", 9, 0.5, "d", "1.00"], ["b", 10, 0.5, "d", "1.00"]], order_keys: [[1, false, false]] };
  const reply = { row_count: 2, types: REPLY.types };
  assert.equal(difference(byNumber, reply, rows(["a", 9, 0.5, "d", "1.00"], ["b", 10, 0.5, "d", "1.00"]), "typed"), null);
  assert.match(difference(byNumber, reply, rows(["b", 10, 0.5, "d", "1.00"], ["a", 9, 0.5, "d", "1.00"]), "typed") ?? "", /out of the order/);

  const nulls: Expected = { ...EXPECTED, rows: [["a", 1, null, "d", "1.00"], ["b", 2, 0.5, "d", "1.00"]], order_keys: [[2, false, true]] };
  assert.equal(difference(nulls, reply, rows(["a", 1, null, "d", "1.00"], ["b", 2, 0.5, "d", "1.00"]), "typed"), null);
  assert.match(difference(nulls, reply, rows(["b", 2, 0.5, "d", "1.00"], ["a", 1, null, "d", "1.00"]), "typed") ?? "", /out of the order/);
  const nullsLast: Expected = { ...nulls, order_keys: [[2, false, false]] };
  assert.equal(difference(nullsLast, reply, rows(["b", 2, 0.5, "d", "1.00"], ["a", 1, null, "d", "1.00"]), "typed"), null);

  const decimals: Expected = { ...EXPECTED, rows: [["a", 1, 1, "d", "9.00"], ["b", 2, 1, "d", "10.50"]], order_keys: [[4, false, false]] };
  assert.equal(difference(decimals, reply, rows(["a", 1, 1, "d", "9.00"], ["b", 2, 1, "d", "10.50"]), "typed"), null);
  assert.match(difference(decimals, reply, rows(["b", 2, 1, "d", "10.50"], ["a", 1, 1, "d", "9.00"]), "typed") ?? "", /out of the order/);
});

test("integers are compared exactly whether they arrive as numbers or bigints; text as text", () => {
  const big: Expected = { columns: ["n"], types: ["HUGEINT"], rows: [[9223372036854775807n]], order_keys: [] };
  const reply = { row_count: 1, types: ["HUGEINT"] };
  assert.equal(difference(big, reply, [{ n: 9223372036854775807n }], "typed"), null);
  assert.match(difference(big, reply, [{ n: 9223372036854775806n }], "typed") ?? "", /no row equal to \[\"9223372036854775807\"\]/);
  assert.match(difference(big, reply, [{ n: 1.5 }], "typed") ?? "", /no row equal/);
  assert.match(difference(big, reply, [{ n: "9223372036854775807" }], "typed") ?? "", /no row equal/);
  // DuckDB's JSON quotes a HUGEINT: the expected "728" is the integer 728, and a
  // worker's 728 (a number or a bigint) equals it; 729 does not.
  const quoted: Expected = { columns: ["n"], types: ["HUGEINT"], rows: [["728"]], order_keys: [] };
  assert.equal(difference(quoted, { row_count: 1, types: ["BIGINT"] }, [{ n: 728 }], "values"), null);
  assert.equal(difference(quoted, { row_count: 1, types: ["BIGINT"] }, [{ n: 728n }], "values"), null);
  assert.match(difference(quoted, { row_count: 1, types: ["BIGINT"] }, [{ n: 729 }], "values") ?? "", /no row equal/);
});

test("a typed DECIMAL(38,0) in place of DuckDB's HUGEINT is the allowed departure, compared value for value", () => {
  const quoted: Expected = { columns: ["k", "n"], types: ["VARCHAR", "HUGEINT"], rows: [["a", "728"]], order_keys: [] };
  const departed = { row_count: 1, types: ["VARCHAR", "DECIMAL(38,0)"] };
  assert.deepEqual(departedTypes(["VARCHAR", "HUGEINT"]), ["VARCHAR", "DECIMAL(38,0)"]);
  assert.equal(difference(quoted, departed, [{ k: "a", n: "728" }], "typed"), null);
  assert.match(difference(quoted, departed, [{ k: "a", n: "729" }], "typed") ?? "", /no row equal/);
  // Any other type in the HUGEINT's place is a difference of types.
  assert.match(difference(quoted, { row_count: 1, types: ["VARCHAR", "BIGINT"] }, [{ k: "a", n: 728 }], "typed") ?? "", /types .* differ/);
  assert.match(difference(quoted, { row_count: 1, types: ["VARCHAR", "DECIMAL(38,2)"] }, [{ k: "a", n: "728" }], "typed") ?? "", /types .* differ/);
});

test("for a library whose decimals are floats they are compared as floats and their types are not compared; for a typed one both are", () => {
  const asFloats = rows(["c", 3, null, null, null], ["b", 2, 0.5, "1995-01-02", 10.5], ["a", 1, 1.5, "1995-01-01", 9]);
  const floatTypes = { row_count: 3, types: ["VARCHAR", "BIGINT", "DOUBLE", "DATE", "DOUBLE"] };
  assert.equal(difference(EXPECTED, floatTypes, asFloats, "values"), null);
  assert.match(difference(EXPECTED, floatTypes, asFloats, "typed") ?? "", /^types \[.*\] differ from/);
  assert.match(difference(EXPECTED, REPLY, asFloats, "typed") ?? "", /no row equal/);
  const off = rows(["c", 3, null, null, null], ["b", 2, 0.5, "1995-01-02", 10.6], ["a", 1, 1.5, "1995-01-01", 9]);
  assert.match(difference(EXPECTED, floatTypes, off, "values") ?? "", /no row equal/);
  const asText = rows(["c", 3, null, null, null], ["b", 2, 0.5, "1995-01-02", "10.50"], ["a", 1, 1.5, "1995-01-01", "9.00"]);
  assert.match(difference(EXPECTED, floatTypes, asText, "values") ?? "", /no row equal/);
});

test("columns are held to the names and order of the answer, and the declared types to their number", () => {
  const renamed = GOOD.map((r) => ({ ...r, extra: 1 }));
  assert.match(difference(EXPECTED, REPLY, renamed, "values") ?? "", /^columns \[.*\] differ from/);
  const reordered = GOOD.map((r) => Object.fromEntries(Object.entries(r).reverse()));
  assert.match(difference(EXPECTED, REPLY, reordered, "values") ?? "", /^columns/);
  assert.match(difference(EXPECTED, { row_count: 3, types: ["VARCHAR"] }, GOOD, "values") ?? "", /5 columns expected, 1 types declared/);
});

// The ts_polars cell sort of the surface capability matrix: each program of
// node/tests/frame_programs.ts that proves it answers as DuckDB does, rows in
// its order. The programs sort the same keys with and without each option,
// and DuckDB's answers differ, so each option changes the frame's answer.

import assert from "node:assert/strict";
import { test } from "node:test";

import { answerOf, equalsDuckDb } from "./duckdb_oracle.mjs";

equalsDuckDb("sort");

test("descending changes the answer: sort_descending's rows are not in sort's order", () => {
  assert.notEqual(answerOf("sort_descending"), answerOf("sort"));
});

test("nullsLast changes the answer: sort_nulls_last's rows are not in sort's order", () => {
  assert.notEqual(answerOf("sort_nulls_last"), answerOf("sort"));
});

// The ts_polars cell limit of the surface capability matrix: each program of
// node/tests/frame_programs.ts that proves it answers as DuckDB does, rows in
// its order. head(0) answers no row, and head past the end every row.

import assert from "node:assert/strict";
import { test } from "node:test";

import { answerOf, equalsDuckDb } from "./duckdb_oracle.mjs";

equalsDuckDb("limit");

const lines = (name) => answerOf(name).split("\n").filter((line) => line !== "");

test("head(0) answers the header and no row", () => {
  assert.equal(lines("head_zero").length, 1);
});

// The trips table's rows (sql/trips.sql).
const TRIPS_ROWS = 12;

test("head past the end answers the header and every row of the table", () => {
  assert.equal(lines("head_past_end").length, 1 + TRIPS_ROWS);
});

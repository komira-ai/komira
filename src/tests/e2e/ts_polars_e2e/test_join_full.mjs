// The ts_polars cell join_full of the surface capability matrix: each program
// of node/tests/frame_programs.ts that proves it answers as DuckDB does, with
// both keys kept and with the keys coalesced into one.

import assert from "node:assert/strict";
import { test } from "node:test";

import { answerOf, equalsDuckDb } from "./duckdb_oracle.mjs";

equalsDuckDb("join_full");

test("coalesce changes the answer: join_full_coalesce has one key column where join_full has two", () => {
  assert.notEqual(answerOf("join_full_coalesce"), answerOf("join_full"));
});

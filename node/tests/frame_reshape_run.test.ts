// The answers of the programs of reshape_programs.ts (`unique`, `dropNulls`,
// `unpivot`, `concat`) on the real engine: each program's column names, Arrow
// types and rows equal its entry of tests/fixtures/reshape_answers.json, which
// python/tests/test_frame_reshape_run.py holds the same program written with
// komira.pl to, over the trips table's CSV copy, which holds nulls, and over
// no row of it. Rows with no order are compared as a multiset.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import type { Table } from "apache-arrow";

import * as k from "../src/index.ts";
import { setHost } from "../src/native.ts";
import { CSV_SEPARATOR } from "./frame_programs.ts";
import { LINUX_X64, fixture } from "./helpers.ts";
import { RESHAPE_PROGRAMS, type ReshapeProgram } from "./reshape_programs.ts";

setHost(LINUX_X64);

interface Answer {
  readonly columns: [name: string, type: string][];
  readonly rows: string[];
}

const ANSWERS = JSON.parse(readFileSync(fixture("reshape_answers.json"), "utf8")) as Record<string, Answer>;

/** Each Arrow type of an answer, as pyarrow names it. */
const PYARROW: Readonly<Record<string, string>> = { Bool: "bool", Float64: "double", Int64: "int64", Utf8: "string" };

/** The code points of `a` and `b` compared, as Python sorts text. */
const byBytes = (a: string, b: string): number => Buffer.compare(Buffer.from(a), Buffer.from(b));

function answerOf(t: Table, order: ReshapeProgram["order"]): Answer {
  const columns = t.schema.fields.map((f): [string, string] => [f.name, PYARROW[String(f.type)] ?? String(f.type)]);
  const values = columns.map(([name]) => [...(t.getChild(name) ?? [])] as unknown[]);
  const rows = Array.from({ length: t.numRows }, (_, i) => {
    const cells = values.map((c) => JSON.stringify(typeof c[i] === "bigint" ? Number(c[i]) : c[i]));
    return `[${cells.join(", ")}]`;
  });
  return { columns, rows: order === "query" ? rows : rows.sort(byBytes) };
}

test("there is an answer for each program and no other, some of nulls and some of no row", () => {
  assert.deepEqual(Object.keys(ANSWERS).sort(), Object.keys(RESHAPE_PROGRAMS).sort());
  assert.ok(Object.values(ANSWERS).some((a) => a.rows.some((r) => r.includes("null"))));
  assert.ok(Object.values(ANSWERS).some((a) => a.rows.length === 0));
});

for (const [name, program] of Object.entries(RESHAPE_PROGRAMS)) {
  test(`${name}: the answer equals komira.pl's`, async () => {
    const trips = k.scanCsv(fixture("trips.csv"), { sep: CSV_SEPARATOR });
    const got = answerOf(await (await program.build(k, trips).collect()).toArrow(), program.order);
    assert.deepEqual(got, ANSWERS[name]);
  });
}

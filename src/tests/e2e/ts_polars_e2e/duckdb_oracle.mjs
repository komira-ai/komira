// What each ts_polars test shares: the programs of one capability
// (frame_programs.ts, staged beside it from node/tests) run through the
// TypeScript package as npm lays it out, on the real libkomira, over the trips
// Parquet file the pinned DuckDB wrote (sql/trips.sql), or the table's CSV or
// NDJSON copy (fixtures/trips.csv, fixtures/trips.ndjson) for a program whose
// `source` names it, each collected answer written as the SQL conformance
// corpus writes one (render.ts, staged from node/tests/conformance) and held
// to DuckDB's answer to the same program in SQL (sql/answers.sql), byte for
// byte: in the program's own order when its `order` is "query", else with
// the rows sorted.

import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";

import * as k from "@komira-ai/komira";

import { CSV_SEPARATOR, PROGRAMS } from "./frame_programs.ts";
import { answerText } from "./render.ts";

const HERE = import.meta.dirname;

/** The scan of the trips table, or of its copy, that the program `name` reads. */
function tripsOf(name) {
  const source = PROGRAMS[name].source;
  if (source === "csv") {
    return k.scanCsv(path.join(HERE, "trips.csv"), { sep: CSV_SEPARATOR });
  }
  if (source === "ndjson") {
    return k.scanNdjson(path.join(HERE, "trips.ndjson"));
  }
  return k.scanParquet(path.join(HERE, "trips.parquet"));
}

/** DuckDB's answer to the program `name`, as sql/answers.sql wrote it. */
export function answerOf(name) {
  return readFileSync(path.join(HERE, "answers", `${name}.tsv`), "utf8");
}

/**
 * Registers a test per program of `capability`: its answer equals DuckDB's,
 * or, for a program the engine cannot run yet, collect rejects with its
 * refusal.
 */
export function equalsDuckDb(capability) {
  const names = Object.keys(PROGRAMS).filter((name) => PROGRAMS[name].capability === capability);
  test(`${capability}: there are programs to run, and an answer for each program the engine runs and no other`, () => {
    assert.ok(names.length > 0, `no program of node/tests/frame_programs.ts proves ${capability}`);
    const answered = Object.keys(PROGRAMS).filter((name) => PROGRAMS[name].refusal === undefined);
    const answers = readdirSync(path.join(HERE, "answers")).map((f) => f.slice(0, -".tsv".length));
    assert.deepEqual(answers.sort(), answered.sort());
  });
  for (const name of names) {
    const refusal = PROGRAMS[name].refusal;
    if (refusal !== undefined) {
      test(`${name}: the engine refuses the frame by name`, async () => {
        const frame = PROGRAMS[name].build(k, tripsOf(name));
        await assert.rejects(frame.collect(), (e) => e instanceof k.KomiraError && e.message.includes(refusal));
      });
      continue;
    }
    test(`${name}: the frame's answer is DuckDB's`, async () => {
      const frame = PROGRAMS[name].build(k, tripsOf(name));
      const got = answerText(await (await frame.collect()).toArrow(), PROGRAMS[name].order ?? "rows");
      assert.equal(got, answerOf(name));
    });
  }
}

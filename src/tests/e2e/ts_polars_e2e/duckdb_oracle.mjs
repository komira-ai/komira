// What each ts_polars test shares: the programs of one capability
// (frame_programs.ts, staged beside it from node/tests) run through the
// TypeScript package as npm lays it out, on the real libkomira, over the trips
// Parquet file the pinned DuckDB wrote (sql/trips.sql), or the table's CSV or
// NDJSON copy (fixtures/trips.csv, fixtures/trips.ndjson) for a program whose
// `source` names it, each collected answer written as the SQL conformance
// corpus writes one (render.ts, staged from node/tests/conformance) and held
// to DuckDB's answer to the same program in SQL (sql/answers.sql), byte for
// byte: in the program's own order when its `order` is "query", else with
// the rows sorted. A program whose `source` is `events` reads the events
// Parquet file DuckDB wrote beside trips (sql/trips.sql). A program with a
// `sink` writes its frame's rows to a file in the test's own temporary
// directory, reads the file back with the reader of its format, and holds
// what it read to DuckDB's answer and to the frame's own collected answer.

import assert from "node:assert/strict";
import { mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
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
  if (source === "events") {
    return k.scanParquet(path.join(HERE, "events.parquet"));
  }
  return k.scanParquet(path.join(HERE, "trips.parquet"));
}

/** The answer text of `frame`, in the order of the program `name`. */
async function textOf(name, frame) {
  return answerText(await (await frame.collect()).toArrow(), PROGRAMS[name].order ?? "rows");
}

/** The frame of what the program `name`'s sink wrote: its file in `dir`, written now and read back by the reader of its format. */
async function writtenBack(name, frame, dir) {
  const { format, compression } = PROGRAMS[name].sink;
  const file = path.join(dir, `out.${format}`);
  const options = compression === undefined ? undefined : { compression };
  if (format === "csv") {
    await frame.sinkCSV(file, options);
    return k.scanCsv(file);
  }
  if (format === "ndjson") {
    await frame.sinkNdJson(file, options);
    return k.scanNdjson(file);
  }
  await frame.sinkParquet(file, options);
  return k.scanParquet(file);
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
    if (PROGRAMS[name].sink !== undefined) {
      test(`${name}: the file the frame writes, read back, is DuckDB's answer and the frame's own`, async () => {
        const frame = PROGRAMS[name].build(k, tripsOf(name));
        const dir = mkdtempSync(path.join(tmpdir(), "ts-polars-"));
        try {
          const got = await textOf(name, await writtenBack(name, frame, dir));
          assert.equal(got, answerOf(name));
          assert.equal(got, await textOf(name, frame));
        } finally {
          rmSync(dir, { recursive: true });
        }
      });
      continue;
    }
    test(`${name}: the frame's answer is DuckDB's`, async () => {
      const frame = PROGRAMS[name].build(k, tripsOf(name));
      assert.equal(await textOf(name, frame), answerOf(name));
    });
  }
}

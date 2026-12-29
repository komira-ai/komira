// The komira backend (backend_komira.ts): which engine errors are a refusal of
// the program and which a failed run, how the session is made and closed and
// the files read at prepare, and every corpus key run through the real engine
// over the tiny reference. A refusal of the engine is recorded and printed; a
// wrong answer fails.

import assert from "node:assert/strict";
import { test } from "node:test";

import * as komira from "@komira-ai/komira";
import { KomiraError, Session, UnsupportedOperation } from "@komira-ai/komira";

import { komiraBackend, refusalOf } from "../backend_komira.ts";
import { Refusal, rowsText } from "../convert.ts";
import type { Query } from "../queries_komira.ts";
import { parseJson } from "./json.ts";
import { difference, loadAnswers, tablesOf } from "./reference.ts";

const ANSWERS = loadAnswers();
const KEYS = Object.keys(ANSWERS).sort();

const request = (key: string) => ({ key, suite: "s", id: "i", sql: "", materialize: true });

test("an error from a step before the run, or an UnsupportedOperation, is the engine refusing the query, named <step>.<CODE>", () => {
  const cases: [Error, string][] = [
    [new KomiraError("m", { status: -3, step: "bind", code: "SQL_UNKNOWN_TABLE" }), "bind.SQL_UNKNOWN_TABLE"],
    [new KomiraError("m", { status: -3, step: "parse" }), "parse"],
    [new KomiraError("m", { status: -3, step: "optimize", code: "OPTIMIZE_X" }), "optimize.OPTIMIZE_X"],
    [new KomiraError("m", { status: -3, step: "lower", code: "LOWERING_JOIN_UNSERVED" }), "lower.LOWERING_JOIN_UNSERVED"],
    [new UnsupportedOperation("m", { status: -3, code: "SQL_NOT_SUPPORTED" }), "SQL_NOT_SUPPORTED"],
    [new UnsupportedOperation("m", { status: -3, step: "execute", code: "STORAGE_URL_REFUSED" }), "execute.STORAGE_URL_REFUSED"],
    [new UnsupportedOperation("m"), "unsupported"],
  ];
  for (const [error, construct] of cases) {
    const refusal = refusalOf(error);
    assert.ok(refusal instanceof Refusal, construct);
    assert.equal(refusal.construct, construct);
    assert.equal(refusal.message, "m");
  }
});

test("an error of the run itself, or no engine error, is not a refusal", () => {
  assert.equal(refusalOf(new KomiraError("out of memory", { status: -3, step: "execute", code: "MEMORY_LIMIT_EXCEEDED" })), null);
  assert.equal(refusalOf(new KomiraError("m")), null);
  assert.equal(refusalOf(new Error("boom")), null);
  assert.equal(refusalOf(new TypeError("boom")), null);
  assert.equal(refusalOf("text"), null);
});

/** Sessions the backend made, as it made them. */
function recordedSessions(): { factory: (options: { threads: number; memoryLimit?: number }) => Session; made: { options: unknown; session: Session }[] } {
  const made: { options: unknown; session: Session }[] = [];
  const factory = (options: { threads: number; memoryLimit?: number }): Session => {
    const session = new Session(options);
    made.push({ options, session });
    return session;
  };
  return { factory, made };
}

test("prepare makes one session with the threads and the memory limit it was given and reads the schema of each table's file", async () => {
  const { factory, made } = recordedSessions();
  const backend = komiraBackend(komira, factory);
  const prepared = await backend.prepare({ threads: 4, memoryLimitBytes: 1 << 28, tables: await tablesOf("h2o/j1") });
  assert.deepEqual(prepared, {
    lane: "typescript",
    library: "komira",
    version: komira.version,
    threads: "4 (Session threads)",
    memoryLimit: "268435456 bytes (Session memoryLimit)",
    compare: "values",
  });
  assert.deepEqual(
    made.map((m) => m.options),
    [{ threads: 4, memoryLimit: 1 << 28 }],
  );
  await backend.close();
});

test("without a memory limit the session is made without one, and the reply says so", async () => {
  const { factory, made } = recordedSessions();
  const prepared = await komiraBackend(komira, factory).prepare({ threads: 2, memoryLimitBytes: 0, tables: [] });
  assert.equal(prepared.memoryLimit, "none given (the Session default)");
  assert.deepEqual(
    made.map((m) => m.options),
    [{ threads: 2 }],
  );
  made[0]?.session.close();
});

test("prepare of a file that cannot be read rejects with the engine's error", async () => {
  const backend = komiraBackend(komira);
  await assert.rejects(backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: [{ name: "x", path: "/nonexistent/x.parquet", rows: 1 }] }), KomiraError);
  await backend.close();
});

test("close drops the session, a second prepare drops the first, and close without a session does nothing", async () => {
  const { factory, made } = recordedSessions();
  const backend = komiraBackend(komira, factory);
  await backend.close();
  assert.equal(made.length, 0);
  await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: [] });
  await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: [] });
  assert.deepEqual(
    made.map((m) => m.session.closed),
    [true, false],
  );
  await backend.close();
  await backend.close();
  assert.deepEqual(
    made.map((m) => m.session.closed),
    [true, true],
  );
});

test("run executes the program of the key and turns an engine refusal into a Refusal and any other error into itself", async () => {
  const errors: Record<string, Error> = {
    fail: new KomiraError("out of memory", { status: -3, step: "execute", code: "MEMORY_LIMIT_EXCEEDED" }),
    crash: new Error("addon crashed"),
  };
  const collecting = (error: Error): Query => () => ({ collect: () => Promise.reject(error) }) as never;
  const queries: Record<string, Query> = {
    building: () => {
      throw new UnsupportedOperation("no such verb", { code: "UNSUPPORTED_VERB" });
    },
    refuse: collecting(new KomiraError("no such table", { status: -3, step: "bind", code: "SQL_UNKNOWN_TABLE" })),
    fail: collecting(errors["fail"] as Error),
    crash: collecting(errors["crash"] as Error),
  };
  const backend = komiraBackend(komira, undefined, queries);
  await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: [] });
  await assert.rejects(backend.run(request("building")), (e: unknown) => e instanceof Refusal && e.construct === "UNSUPPORTED_VERB");
  await assert.rejects(backend.run(request("refuse")), (e: unknown) => e instanceof Refusal && e.construct === "bind.SQL_UNKNOWN_TABLE");
  await assert.rejects(backend.run(request("fail")), (e: unknown) => e === errors["fail"]);
  await assert.rejects(backend.run(request("crash")), (e: unknown) => e === errors["crash"]);
  await backend.close();
});

test("a key with no program is refused as no_query, whatever its spelling", async () => {
  const backend = komiraBackend(komira);
  await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: [] });
  for (const key of ["tpch/q23", "h2o/q11", "clickbench/q1", "", "constructor", "__proto__", "hasOwnProperty"]) {
    await assert.rejects(backend.run(request(key)), (e: unknown) => e instanceof Refusal && e.construct === "no_query", key);
  }
  await backend.close();
});

test("a program over a table that was not registered fails by naming it; after close no table is registered", async () => {
  const backend = komiraBackend(komira);
  await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: [] });
  await assert.rejects(backend.run(request("h2o/q1")), /the table x is not registered/);
  await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: await tablesOf("h2o/q1") });
  assert.equal((await backend.run(request("h2o/q1"))).rowCount, ANSWERS["h2o/q1"]?.rows.length);
  await backend.close();
  await assert.rejects(backend.run(request("h2o/q1")), /the table x is not registered/);
});

test("every corpus key runs through the real engine: refusals and execution errors are printed and recorded, a wrong answer fails", async (t) => {
  const refused: string[] = [];
  const failed: string[] = [];
  const backend = komiraBackend(komira);
  let dataset = "";
  for (const key of KEYS) {
    await t.test(key, async () => {
      const tables = await tablesOf(key);
      const place = tables[0]?.path.split("/").at(-2) ?? "";
      if (place !== dataset) {
        dataset = place;
        await backend.close();
        await backend.prepare({ threads: 2, memoryLimitBytes: 1 << 30, tables });
      }
      const expected = ANSWERS[key]!;
      let answer;
      try {
        answer = await backend.run(request(key));
      } catch (e) {
        if (e instanceof Refusal) {
          refused.push(`${key}: ${e.construct}`);
          console.log(`komira refuses ${key}: ${e.construct} (${e.message.split("\n")[0]})`);
          return;
        }
        if (e instanceof Error && e.name === "KomiraError") {
          // The engine's execution error: the runner records it as EXEC_FAIL, a result of the benchmark.
          failed.push(key);
          console.log(`komira fails ${key} while running: ${e.message.split("\n")[0]}`);
          return;
        }
        throw e;
      }
      const rows = parseJson(rowsText(answer)) as Record<string, unknown>[];
      assert.equal(difference(expected, { row_count: answer.rowCount, types: answer.columns.map((c) => c.type) }, rows, "values"), null);
    });
  }
  await backend.close();
  console.log(`komira refused ${refused.length} of ${KEYS.length} keys: ${refused.join(", ")}`);
  console.log(`komira failed while running ${failed.length} of ${KEYS.length} keys: ${failed.join(", ")}`);
});

test("a program refused by name is a refusal: a rank that numbers ties by row order", async () => {
  const backend = komiraBackend(komira, undefined, {
    ordinal: (k, scan) => scan("x", ["id4", "v3"]).select("id4", k.col("v3").rank("ordinal").over("id4").alias("place")),
  });
  await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: await tablesOf("h2o/q6") });
  await assert.rejects(
    backend.run(request("ordinal")),
    (e: unknown) => e instanceof Refusal && e.message.includes("ordinal"),
  );
  await backend.close();
});

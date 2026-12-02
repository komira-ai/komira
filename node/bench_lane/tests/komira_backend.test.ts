// The komira backend (backend_komira.ts): which engine errors are a refusal of
// the query and which a failed run, how the session is made and closed, and
// every corpus key run through the real engine over the tiny reference. A
// refusal of the engine is recorded and printed; a wrong answer fails.

import assert from "node:assert/strict";
import { test } from "node:test";

import { KomiraError, Session, UnsupportedOperation, version } from "@komira-ai/komira";

import { komiraBackend, refusalOf } from "../backend_komira.ts";
import { Refusal, rowsText } from "../convert.ts";
import { parseJson } from "./json.ts";
import { difference, loadAnswers, tablesOf } from "./reference.ts";

const ANSWERS = loadAnswers();
const KEYS = Object.keys(ANSWERS).sort();

const request = (sql: string) => ({ key: "k", suite: "s", id: "i", sql, materialize: true });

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

/** A stand-in session that records what the backend does with it. */
function fakeSessions(sql: (text: string) => Promise<unknown>): {
  factory: (options: { threads: number; memoryLimit?: number }) => Session;
  log: string[];
} {
  const log: string[] = [];
  const factory = (options: { threads: number; memoryLimit?: number }): Session => {
    log.push(`session ${JSON.stringify(options)}`);
    return {
      registerParquet: (name: string, path: string) => (log.push(`register ${name} ${path}`), Promise.resolve()),
      sql: (text: string) => (log.push(`sql ${text}`), sql(text)),
      [Symbol.asyncDispose]: () => (log.push("dispose"), Promise.resolve()),
    } as unknown as Session;
  };
  return { factory, log };
}

test("prepare makes one session with the threads and the memory limit it was given and registers each table by name", async () => {
  const { factory, log } = fakeSessions(() => Promise.reject(new Error("unused")));
  const backend = komiraBackend("9.9.9", factory);
  const tables = [
    { name: "a", path: "/d/a.parquet", rows: 1 },
    { name: "b", path: "/d/b.parquet", rows: 2 },
  ];
  const prepared = await backend.prepare({ threads: 4, memoryLimitBytes: 2048, tables });
  assert.deepEqual(prepared, {
    lane: "typescript",
    library: "komira",
    version: "9.9.9",
    threads: "4 (Session threads)",
    memoryLimit: "2048 bytes (Session memoryLimit)",
    compare: "typed",
  });
  assert.deepEqual(log, ['session {"threads":4,"memoryLimit":2048}', "register a /d/a.parquet", "register b /d/b.parquet"]);
});

test("without a memory limit the session is made without one, and the reply says so", async () => {
  const { factory, log } = fakeSessions(() => Promise.reject(new Error("unused")));
  const prepared = await komiraBackend("1", factory).prepare({ threads: 2, memoryLimitBytes: 0, tables: [] });
  assert.equal(prepared.memoryLimit, "none given (the Session default)");
  assert.deepEqual(log, ['session {"threads":2}']);
});

test("close drops the session, a second prepare drops the first, and close without a session does nothing", async () => {
  const { factory, log } = fakeSessions(() => Promise.reject(new Error("unused")));
  const backend = komiraBackend("1", factory);
  await backend.close();
  assert.deepEqual(log, []);
  await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: [] });
  await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: [] });
  await backend.close();
  await backend.close();
  assert.deepEqual(log, ['session {"threads":2}', "dispose", 'session {"threads":2}', "dispose"]);
});

test("run gives the SQL text to the session and turns an engine refusal into a Refusal and any other error into itself", async () => {
  const errors: Record<string, Error> = {
    refuse: new KomiraError("no such table", { status: -3, step: "bind", code: "SQL_UNKNOWN_TABLE" }),
    fail: new KomiraError("out of memory", { status: -3, step: "execute", code: "MEMORY_LIMIT_EXCEEDED" }),
    crash: new Error("addon crashed"),
  };
  const { factory, log } = fakeSessions((text) => Promise.reject(errors[text]));
  const backend = komiraBackend("1", factory);
  await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: [] });
  await assert.rejects(backend.run(request("refuse")), (e: unknown) => e instanceof Refusal && e.construct === "bind.SQL_UNKNOWN_TABLE");
  await assert.rejects(backend.run(request("fail")), (e: unknown) => e === errors["fail"]);
  await assert.rejects(backend.run(request("crash")), (e: unknown) => e === errors["crash"]);
  assert.deepEqual(log.slice(1), ["sql refuse", "sql fail", "sql crash"]);
});

test("every corpus key runs through the real engine: refusals and execution errors are printed and recorded, a wrong answer fails", async (t) => {
  const refused: string[] = [];
  const failed: string[] = [];
  const backend = komiraBackend(version, (options) => new Session(options));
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
      assert.equal(typeof expected.sql, "string", `answers.json holds the SQL of ${key}`);
      let answer;
      try {
        answer = await backend.run(request(expected.sql as string));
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
      assert.equal(difference(expected, { row_count: answer.rowCount, types: answer.columns.map((c) => c.type) }, rows, "typed"), null);
    });
  }
  await backend.close();
  console.log(`komira refused ${refused.length} of ${KEYS.length} keys: ${refused.join(", ")}`);
  console.log(`komira failed while running ${failed.length} of ${KEYS.length} keys: ${failed.join(", ")}`);
});

test("SQL the engine cannot parse or bind is a refusal named by its step", async () => {
  const backend = komiraBackend(version, (options) => new Session(options));
  await backend.prepare({ threads: 2, memoryLimitBytes: 0, tables: [] });
  await assert.rejects(backend.run(request("selec 1")), (e: unknown) => e instanceof Refusal && /^parse(\.[A-Z_]+)?$/.test(e.construct));
  await assert.rejects(backend.run(request("select * from no_such_table")), (e: unknown) => e instanceof Refusal && /^bind(\.[A-Z_]+)?$/.test(e.construct));
  await backend.close();
});

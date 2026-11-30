// The komira worker as the runner runs it: a child process of the pinned node
// started with `--library komira --threads 2`, driven through its standard
// input and output over the tiny reference. Every corpus key is held to
// DuckDB's answer, declared types included; a key komira refuses is printed
// and recorded, a wrong answer fails.

import assert from "node:assert/strict";
import { test } from "node:test";

import { datasetOf, departedTypes, loadAnswers } from "./reference.ts";
import { WorkerProcess, prepareRequest, runAndCompare, runRequest } from "./worker_process.ts";

const ANSWERS = loadAnswers();
const KEYS = Object.keys(ANSWERS).sort();
const START = ["--library", "komira", "--threads", "2"];

test("every corpus key, over the protocol, answers as DuckDB does or is refused or fails by name", async (t) => {
  const w = new WorkerProcess(START);
  const refused: string[] = [];
  const failed: string[] = [];
  try {
    let dataset = "";
    for (const key of KEYS) {
      await t.test(key, async () => {
        if (datasetOf(key) !== dataset) {
          if (dataset !== "") {
            w.send({ op: "close" });
            assert.deepEqual(await w.reply(), { reply: "closed" });
          }
          dataset = datasetOf(key);
          w.send(await prepareRequest(key, 2));
          const prepared = await w.reply();
          assert.equal(prepared["reply"], "prepared");
          assert.equal(prepared["library"], "komira");
          assert.equal(prepared["compare"], "typed");
          assert.equal(prepared["threads"], "2 (Session threads)");
          assert.equal(prepared["memory_limit"], "1073741824 bytes (Session memoryLimit)");
        }
        assert.equal(typeof ANSWERS[key]!.sql, "string", `answers.json holds the SQL of ${key}`);
        const outcome = await runAndCompare(w, key, ANSWERS[key]!, "typed");
        if (outcome.kind === "refused") {
          assert.match(outcome.construct, /^[a-z0-9_.]+$/);
          refused.push(`${key}: ${outcome.construct}`);
          console.log(`komira refuses ${key}: ${outcome.construct}`);
          return;
        }
        if (outcome.kind === "exec_fail") {
          // The engine's execution error: the runner records it as EXEC_FAIL, a result of the benchmark.
          assert.ok(outcome.message.length > 0);
          failed.push(key);
          console.log(`komira fails ${key} while running: ${outcome.message.split("\n")[0]}`);
          return;
        }
        assert.equal(outcome.difference, null);
      });
    }
    console.log(`komira refused ${refused.length} of ${KEYS.length} keys: ${refused.join(", ")}`);
    console.log(`komira failed while running ${failed.length} of ${KEYS.length} keys: ${failed.join(", ")}`);
  } finally {
    await w.end();
  }
});

test("a timed run is answered with the row count and the declared types, and no rows line follows", async () => {
  const w = new WorkerProcess(START);
  try {
    w.send(await prepareRequest("h2o/q1", 2));
    await w.reply();
    w.send(runRequest("h2o/q1", ANSWERS["h2o/q1"]!.sql as string, false));
    const rows = await w.reply();
    // komira's answer is Arrow: DuckDB's HUGEINT (a sum of integers) is its DECIMAL(38,0).
    assert.deepEqual(rows, { reply: "rows", row_count: ANSWERS["h2o/q1"]!.rows.length, types: departedTypes(ANSWERS["h2o/q1"]!.types) });
    w.send({ op: "close" });
    assert.deepEqual(await w.reply(), { reply: "closed" });
  } finally {
    await w.end();
  }
});

test("SQL the engine refuses is a refused reply naming the step, and the worker serves the next request", async () => {
  const w = new WorkerProcess(START);
  try {
    w.send(await prepareRequest("h2o/q1", 2));
    await w.reply();
    w.send(runRequest("h2o/q1", "selec 1", true));
    const reply = await w.reply();
    assert.equal(reply["reply"], "refused");
    assert.match(String(reply["construct"]), /^parse(\.[a-z_]+)?$/);
    assert.deepEqual(await runAndCompare(w, "h2o/q1", ANSWERS["h2o/q1"]!, "typed"), { kind: "checked", difference: null });
  } finally {
    await w.end();
  }
});

test("close, then prepare again, then run works: a cold repetition", async () => {
  const w = new WorkerProcess(START);
  try {
    for (let round = 0; round < 2; round++) {
      w.send(await prepareRequest("h2o/q1", 2));
      assert.equal((await w.reply())["reply"], "prepared");
      assert.deepEqual(await runAndCompare(w, "h2o/q1", ANSWERS["h2o/q1"]!, "typed"), { kind: "checked", difference: null });
      w.send({ op: "close" });
      assert.deepEqual(await w.reply(), { reply: "closed" });
    }
  } finally {
    await w.end();
  }
});

test("a prepare with another thread count is a fault and the worker ends with 1", async () => {
  const w = new WorkerProcess(START);
  w.send(await prepareRequest("h2o/q1", 5));
  const reply = await w.reply();
  assert.equal(reply["reply"], "fault");
  assert.match(String(reply["message"]), /--threads 2; prepare asks for 5/);
  assert.equal(await w.exited(), 1);
});

test("a prepare naming a file that does not exist is a fault carrying the engine's message, and the worker ends with 1", async () => {
  const w = new WorkerProcess(START);
  w.send({ op: "prepare", threads: 2, memory_limit_bytes: 0, tables: [{ name: "x", path: "/nonexistent/x.parquet", rows: 1 }] });
  const reply = await w.reply();
  assert.equal(reply["reply"], "fault");
  assert.notEqual(String(reply["message"]), "");
  assert.equal(await w.exited(), 1);
});

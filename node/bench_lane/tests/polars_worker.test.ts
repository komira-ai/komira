// The polars worker as the runner runs it: a child process of the pinned node
// started with `--library polars --threads 2`, driven through its standard
// input and output over the tiny reference, every corpus key held to DuckDB's
// answer; and the protocol's faults, refusals and endings as the process shows
// them.

import assert from "node:assert/strict";
import { test } from "node:test";

import { parseJson } from "./json.ts";
import { datasetOf, loadAnswers } from "./reference.ts";
import { WorkerProcess, prepareRequest, runAndCompare, runRequest } from "./worker_process.ts";

const ANSWERS = loadAnswers();
const KEYS = Object.keys(ANSWERS).sort();
const START = ["--library", "polars", "--threads", "2"];

/** The workers a test started, which `end` stops. */
async function withWorker(body: (w: WorkerProcess) => Promise<void>): Promise<void> {
  const w = new WorkerProcess(START);
  try {
    await body(w);
  } finally {
    await w.end();
  }
}

test("every corpus key, over the protocol, answers as DuckDB does", async (t) => {
  await withWorker(async (w) => {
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
          assert.equal(prepared["lane"], "typescript");
          assert.equal(prepared["library"], "polars");
          assert.equal(prepared["compare"], "values");
        }
        const outcome = await runAndCompare(w, key, ANSWERS[key]!, "values");
        assert.deepEqual(outcome, { kind: "checked", difference: null });
      });
    }
  });
});

test("a timed run is answered with the row count and the types, and no rows line follows", async () => {
  await withWorker(async (w) => {
    w.send(await prepareRequest("h2o/q1", 2));
    await w.reply();
    w.send(runRequest("h2o/q1", "", false));
    const rows = await w.reply();
    assert.equal(rows["reply"], "rows");
    assert.equal(rows["row_count"], ANSWERS["h2o/q1"]!.rows.length);
    assert.deepEqual(rows["types"], ["VARCHAR", "BIGINT"]);
    // The next line is the answer to the next request, not rows.
    w.send({ op: "close" });
    assert.deepEqual(await w.reply(), { reply: "closed" });
  });
});

test("prepare tells what polars was given and that nodejs-polars has no memory limit", async () => {
  await withWorker(async (w) => {
    w.send(await prepareRequest("h2o/q1", 2));
    const prepared = await w.reply();
    assert.match(String(prepared["version"]), /^\d+\.\d+\.\d+$/);
    assert.match(String(prepared["threads"]), /^2 \(POLARS_MAX_THREADS/);
    assert.match(String(prepared["memory_limit"]), /^none \(nodejs-polars has no memory limit/);
  });
});

test("a key with no query is refused as no_query and the worker serves the next request", async () => {
  await withWorker(async (w) => {
    w.send(await prepareRequest("h2o/q1", 2));
    await w.reply();
    w.send(runRequest("tpch/q23", "select 1", true));
    assert.deepEqual(await w.reply(), { reply: "refused", construct: "no_query" });
    assert.deepEqual(await runAndCompare(w, "h2o/q1", ANSWERS["h2o/q1"]!, "values"), { kind: "checked", difference: null });
  });
});

test("a run that fails is an exec_fail with its message: the query's table was not registered", async () => {
  await withWorker(async (w) => {
    w.send({ op: "prepare", threads: 2, memory_limit_bytes: 0, tables: [] });
    await w.reply();
    w.send(runRequest("h2o/q1", "", true));
    const reply = await w.reply();
    assert.equal(reply["reply"], "exec_fail");
    assert.match(String(reply["message"]), /the table x is not registered/);
  });
});

test("close, then prepare again, then run works: a cold repetition", async () => {
  await withWorker(async (w) => {
    for (let round = 0; round < 2; round++) {
      w.send(await prepareRequest("h2o/q1", 2));
      assert.equal((await w.reply())["reply"], "prepared");
      assert.deepEqual(await runAndCompare(w, "h2o/q1", ANSWERS["h2o/q1"]!, "values"), { kind: "checked", difference: null });
      w.send({ op: "close" });
      assert.deepEqual(await w.reply(), { reply: "closed" });
    }
  });
});

test("closing the input after the last close ends the worker with 0 and nothing more on standard output", async () => {
  const w = new WorkerProcess(START);
  w.send(await prepareRequest("h2o/q1", 2));
  await w.reply();
  w.send({ op: "close" });
  await w.reply();
  assert.equal(await w.end(), 0);
  assert.equal(await w.line(), null);
});

/** Requests the worker must answer with a fault, and the text of the fault. */
const FAULTS: [string, unknown, RegExp][] = [
  ["a line that is not JSON", "this is not json", /not JSON/],
  ["an unknown op", { op: "restart" }, /unknown op "restart"/],
  ["a prepare with another thread count", { op: "prepare", threads: 4, tables: [] }, /--threads 2; prepare asks for 4/],
  ["a run before prepare", { op: "run", key: "h2o/q1", suite: "h2o", id: "q1", sql: "", materialize: true }, /run before prepare/],
];

for (const [what, request, message] of FAULTS) {
  test(`${what} is a fault: the worker replies with it, ends with 1, and answers nothing after`, async () => {
    const w = new WorkerProcess(START);
    w.send(request);
    w.send({ op: "close" });
    const reply = await w.reply();
    assert.equal(reply["reply"], "fault");
    assert.match(String(reply["message"]), message);
    assert.equal(await w.exited(), 1);
    assert.equal(await w.line(), null);
  });
}

/** Command lines the worker refuses to start with: no reply is possible, the process ends with 1 and says why on standard error. */
const BAD_STARTS: [string, string[], RegExp][] = [
  ["no flags", [], /missing --threads/],
  ["no library", ["--threads", "2"], /missing --library/],
  ["no thread count", ["--library", "polars"], /missing --threads/],
  ["a thread count of 0", ["--library", "polars", "--threads", "0"], /--threads must be a positive integer/],
  ["a thread count that is no number", ["--library", "polars", "--threads", "many"], /--threads must be a positive integer/],
  ["an unknown library", ["--library", "pandas", "--threads", "2"], /unknown library "pandas": it is polars or komira/],
];

for (const [what, args, message] of BAD_STARTS) {
  test(`${what} is refused at start with a message on standard error and an exit of 1`, async () => {
    const w = new WorkerProcess(args);
    assert.equal(await w.exited(), 1);
    assert.equal(await w.line(), null);
    assert.match(w.stderr, message);
  });
}

test("the worker writes only protocol lines on standard output: every line of a whole run is a reply or a rows array", async () => {
  const w = new WorkerProcess(START);
  const lines: string[] = [];
  w.send(await prepareRequest("h2o/q4", 2));
  w.send(runRequest("h2o/q4", "", true));
  w.send({ op: "close" });
  for (let i = 0; i < 4; i++) {
    lines.push((await w.line()) as string);
  }
  assert.equal(await w.end(), 0);
  assert.equal(await w.line(), null);
  assert.deepEqual(
    lines.map((l) => (Array.isArray(parseJson(l)) ? "rows" : String((parseJson(l) as { reply: string }).reply))),
    ["prepared", "rows", "rows", "closed"],
  );
});

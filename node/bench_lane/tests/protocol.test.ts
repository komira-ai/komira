// The protocol (worker.ts) against a stand-in backend: what each request is
// answered with, what a malformed or unserved request is answered with (a
// fault and the end of the worker), and that a timed run sends no rows.

import assert from "node:assert/strict";
import { test } from "node:test";

import { Refusal, arrayCells, type Answer } from "../convert.ts";
import { constructToken, serve, type Backend, type Prepared, type PrepareRequest, type RunRequest } from "../worker.ts";

const PREPARED: Prepared = {
  lane: "typescript",
  library: "stand-in",
  version: "1.2.3",
  threads: "2 (stand-in)",
  memoryLimit: "none",
  compare: "values",
};

/** A backend that records its calls; `run` answers by the request's key. */
function standIn(): Backend & { calls: string[]; cellReads: number; prepares: PrepareRequest[]; runs: RunRequest[] } {
  const self = {
    calls: [] as string[],
    cellReads: 0,
    prepares: [] as PrepareRequest[],
    runs: [] as RunRequest[],
    prepare(request: PrepareRequest): Promise<Prepared> {
      self.calls.push("prepare");
      self.prepares.push(request);
      return Promise.resolve(PREPARED);
    },
    run(request: RunRequest): Promise<Answer> {
      self.calls.push(`run ${request.key}`);
      self.runs.push(request);
      switch (request.key) {
        case "refuse":
          return Promise.reject(new Refusal("Parse.SQL_Syntax-Error", "text the reply must not carry"));
        case "fail":
          return Promise.reject(new Error("out of memory"));
        case "fail-nonerror":
          return Promise.reject("a string was thrown");
        case "bad-cells":
          return Promise.resolve({
            rowCount: 1,
            columns: [{ name: "a", type: "DATE", kind: "date", scale: 0, cells: () => arrayCells(["not a date"]) }],
          });
        default:
          return Promise.resolve({
            rowCount: 2,
            columns: [
              { name: "a", type: "BIGINT", kind: "int", scale: 0, cells: () => (self.cellReads++, arrayCells([1, 2])) },
              { name: "b", type: "VARCHAR", kind: "string", scale: 0, cells: () => (self.cellReads++, arrayCells(["x", null])) },
            ],
          });
      }
    },
    close(): Promise<void> {
      self.calls.push("close");
      return Promise.resolve();
    },
  };
  return self;
}

/** Serves `requests` (a string is a line as it is, anything else its JSON) and returns the exit code and the lines written. */
async function converse(requests: unknown[], backend: Backend, threads = 2): Promise<{ code: number; out: string[] }> {
  const written: string[] = [];
  async function* lines(): AsyncGenerator<string> {
    for (const r of requests) {
      yield typeof r === "string" ? r : JSON.stringify(r);
    }
  }
  const code = await serve(lines(), (text) => (written.push(text), Promise.resolve()), backend, threads);
  const out = written.join("").split("\n");
  assert.equal(out.pop(), "", "every line ends with a newline");
  return { code, out };
}

const TABLES = [{ name: "t", path: "/data/t.parquet", rows: 7 }];
const prepare = { op: "prepare", threads: 2, memory_limit_bytes: 1073741824, tables: TABLES };
const run = (key: string, materialize: boolean): object => ({ op: "run", key, suite: "s", id: "i", sql: "select 1", materialize });

test("prepare records the tables and settings and is answered with what the library was given", async () => {
  const backend = standIn();
  const { code, out } = await converse([prepare], backend);
  assert.equal(code, 0);
  assert.deepEqual(out, [
    '{"reply":"prepared","lane":"typescript","library":"stand-in","version":"1.2.3","threads":"2 (stand-in)","memory_limit":"none","compare":"values"}',
  ]);
  assert.deepEqual(backend.prepares, [{ threads: 2, memoryLimitBytes: 1073741824, tables: TABLES }]);
});

test("a prepare without a memory limit asks for none", async () => {
  const backend = standIn();
  const { memory_limit_bytes: _unused, ...withoutLimit } = prepare;
  await converse([withoutLimit], backend);
  assert.equal(backend.prepares[0]?.memoryLimitBytes, 0);
});

test("a run with materialize is answered with the row count, the declared types and, on the next line, the rows", async () => {
  const { code, out } = await converse([prepare, run("q", true)], standIn());
  assert.equal(code, 0);
  assert.deepEqual(out.slice(1), ['{"reply":"rows","row_count":2,"types":["BIGINT","VARCHAR"]}', '[{"a":1,"b":"x"},{"a":2,"b":null}]']);
});

test("a timed run is answered with the row count alone: the rows are not read, let alone rendered", async () => {
  const backend = standIn();
  const { out } = await converse([prepare, run("q", false)], backend);
  assert.deepEqual(out.slice(1), ['{"reply":"rows","row_count":2,"types":["BIGINT","VARCHAR"]}']);
  assert.equal(backend.cellReads, 0);
});

test("a query the library refuses is answered with the construct as a token of lower case letters, digits, _ and .", async () => {
  const { code, out } = await converse([prepare, run("refuse", true)], standIn());
  assert.equal(code, 0);
  assert.deepEqual(out.slice(1), ['{"reply":"refused","construct":"parse.sql_syntax_error"}']);
  assert.equal(constructToken("Bind.A/B c"), "bind.a_b_c");
});

test("a run that fails is answered with exec_fail and its message, and the worker serves on", async () => {
  const { code, out } = await converse([prepare, run("fail", true), run("fail-nonerror", false), run("q", false)], standIn());
  assert.equal(code, 0);
  assert.deepEqual(out.slice(1), [
    '{"reply":"exec_fail","message":"out of memory"}',
    '{"reply":"exec_fail","message":"a string was thrown"}',
    '{"reply":"rows","row_count":2,"types":["BIGINT","VARCHAR"]}',
  ]);
});

test("rows that cannot be written are an exec_fail, not a broken line", async () => {
  const { out } = await converse([prepare, run("bad-cells", true)], standIn());
  assert.equal(out.length, 2);
  assert.match(out[1] as string, /^\{"reply":"exec_fail","message":".*no date.*"\}$/);
});

test("close is answered, and prepare works again after it", async () => {
  const backend = standIn();
  const { code, out } = await converse([prepare, { op: "close" }, prepare, run("q", false), { op: "close" }, { op: "close" }], backend);
  assert.equal(code, 0);
  assert.deepEqual(
    out.map((l) => (JSON.parse(l) as { reply: string }).reply),
    ["prepared", "closed", "prepared", "rows", "closed", "closed"],
  );
  assert.deepEqual(backend.calls, ["prepare", "close", "prepare", "run q", "close", "close", "close"]);
});

test("a second prepare without a close drops the first session before it makes the next", async () => {
  const backend = standIn();
  await converse([prepare, prepare], backend);
  assert.deepEqual(backend.calls, ["prepare", "close", "prepare", "close"]);
});

test("the end of the input closes the library and ends the worker with 0", async () => {
  const backend = standIn();
  const { code, out } = await converse([], backend);
  assert.equal(code, 0);
  assert.deepEqual(out, []);
  assert.deepEqual(backend.calls, ["close"]);
});

/** Each of these is a fault: the reply is a `fault` with a message, the worker ends with 1 and serves nothing after it. */
const FAULTS: [string, unknown, RegExp][] = [
  ["a line that is not JSON", "{not json", /the request is not JSON/],
  ["an empty line", "", /the request is not JSON/],
  ["JSON that is not an object", "[1]", /must be a JSON object/],
  ["null", "null", /must be a JSON object/],
  ["an unknown op", { op: "stop" }, /unknown op "stop"/],
  ["no op", { threads: 2 }, /unknown op undefined/],
  ["prepare for another thread count", { ...prepare, threads: 3 }, /started with --threads 2; prepare asks for 3/],
  ["prepare with no threads", { op: "prepare", tables: [] }, /"threads" must be a positive integer/],
  ["prepare with threads 0", { ...prepare, threads: 0 }, /"threads" must be a positive integer/],
  ["prepare with fractional threads", { ...prepare, threads: 1.5 }, /"threads" must be a positive integer/],
  ["prepare with a negative memory limit", { ...prepare, memory_limit_bytes: -1 }, /"memory_limit_bytes" must be a non-negative integer/],
  ["prepare with no tables", { op: "prepare", threads: 2 }, /"tables" must be an array/],
  ["prepare with a table that is not an object", { ...prepare, tables: [3] }, /each entry of "tables" must be an object/],
  ["prepare with a table that is null", { ...prepare, tables: [null] }, /each entry of "tables" must be an object/],
  ["prepare with a table with no path", { ...prepare, tables: [{ name: "t", rows: 1 }] }, /"path" must be a string/],
  ["prepare with a table with rows as text", { ...prepare, tables: [{ name: "t", path: "/p", rows: "1" }] }, /"rows" must be a non-negative integer/],
  ["run with no key", { op: "run", suite: "s", id: "i", sql: "x", materialize: true }, /"key" must be a string/],
  ["run with no sql", { op: "run", key: "k", suite: "s", id: "i", materialize: true }, /"sql" must be a string/],
  ["run with materialize as text", { op: "run", key: "k", suite: "s", id: "i", sql: "x", materialize: "yes" }, /"materialize" must be true or false/],
];

for (const [what, request, message] of FAULTS) {
  test(`${what} is a fault: the reply says why and the worker ends with 1 without serving the next request`, async () => {
    const backend = standIn();
    const { code, out } = await converse([prepare, request, run("q", false)], backend);
    assert.equal(code, 1);
    // prepare's reply, and the fault's: nothing after it.
    assert.equal(out.length, 2);
    const fault = JSON.parse(out[1] as string) as { reply: string; message: string };
    assert.equal(fault.reply, "fault");
    assert.match(fault.message, message);
    assert.equal(backend.calls.includes("run q"), false);
    assert.equal(backend.calls.at(-1), "close");
  });
}

test("a run before any prepare is a fault", async () => {
  const backend = standIn();
  const { code, out } = await converse([run("q", true)], backend);
  assert.equal(code, 1);
  assert.deepEqual(out, ['{"reply":"fault","message":"run before prepare"}']);
  assert.deepEqual(backend.calls, ["close"]);
});

test("a run after close is a fault: the session is gone", async () => {
  const { code, out } = await converse([prepare, { op: "close" }, run("q", true)], standIn());
  assert.equal(code, 1);
  assert.equal((JSON.parse(out[2] as string) as { reply: string }).reply, "fault");
});

test("a prepare the library cannot serve is a fault carrying its message", async () => {
  const backend = standIn();
  backend.prepare = () => Promise.reject(new Error("no such file /data/t.parquet"));
  const { code, out } = await converse([prepare], backend);
  assert.equal(code, 1);
  assert.deepEqual(out, ['{"reply":"fault","message":"no such file /data/t.parquet"}']);
});

test("a fault is reported even when the library cannot be closed", async () => {
  const backend = standIn();
  backend.close = () => Promise.reject(new Error("already gone"));
  const { code, out } = await converse(["{"], backend);
  assert.equal(code, 1);
  assert.equal(out.length, 1);
});

test("a thrown value that is no Error is a fault with its text", async () => {
  const backend = standIn();
  backend.prepare = () => Promise.reject("plain text");
  const { out } = await converse([prepare], backend);
  assert.deepEqual(out, ['{"reply":"fault","message":"plain text"}']);
});

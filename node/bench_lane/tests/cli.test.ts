// The command line (cli.ts) in this process: the library it starts, its
// thread count, and the usage errors. The komira library's start is held by
// komira_worker.test.ts.

import assert from "node:assert/strict";
import { test } from "node:test";

import { main } from "../cli.ts";
import { loadAnswers, tablesOf } from "./reference.ts";

/** Runs `main` over `requests` and returns the exit code and the text written. */
async function start(argv: string[], requests: unknown[]): Promise<{ code: number; out: string }> {
  async function* lines(): AsyncGenerator<string> {
    for (const r of requests) {
      yield JSON.stringify(r);
    }
  }
  let out = "";
  const code = await main(argv, lines(), (text) => ((out += text), Promise.resolve()));
  return { code, out };
}

test("the polars library is started with the pool size set from --threads before nodejs-polars is imported", async () => {
  const key = "h2o/q1";
  const tables = await tablesOf(key);
  const requests = [
    { op: "prepare", threads: 3, memory_limit_bytes: 0, tables },
    { op: "run", key, suite: "h2o", id: "q1", sql: "", materialize: false },
    { op: "close" },
  ];
  const { code, out } = await start(["--library", "polars", "--threads", "3"], requests);
  assert.equal(code, 0);
  assert.equal(process.env["POLARS_MAX_THREADS"], "3");
  const replies = out.trimEnd().split("\n").map((l) => (JSON.parse(l) as { reply: string }).reply);
  assert.deepEqual(replies, ["prepared", "rows", "closed"]);
  assert.equal(JSON.parse(out.split("\n")[1] as string).row_count, loadAnswers()[key]!.rows.length);
});

test("a prepare for another thread count than --threads is a fault", async () => {
  const { code, out } = await start(["--library", "polars", "--threads", "3"], [{ op: "prepare", threads: 5, tables: [] }]);
  assert.equal(code, 1);
  assert.match(out, /^\{"reply":"fault","message":"the worker was started with --threads 3; prepare asks for 5"\}\n$/);
});

test("a missing flag, a thread count that is not a positive integer and an unknown library are usage errors", async () => {
  const bad: [string[], RegExp][] = [
    [[], /missing --threads/],
    [["--threads", "2"], /missing --library/],
    [["--library", "polars", "--threads"], /missing --threads/],
    [["--library", "polars", "--threads", "0"], /--threads must be a positive integer/],
    [["--library", "polars", "--threads", "1.5"], /--threads must be a positive integer/],
    [["--library", "polars", "--threads", "-2"], /--threads must be a positive integer/],
    [["--library", "polars", "--threads", "two"], /--threads must be a positive integer/],
    [["--library", "duckdb", "--threads", "2"], /unknown library "duckdb": it is polars or komira/],
  ];
  for (const [argv, message] of bad) {
    await assert.rejects(start(argv, []), message, argv.join(" "));
  }
});

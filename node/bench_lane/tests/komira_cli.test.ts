// The command line starting the komira library (cli.ts) in this process.

import assert from "node:assert/strict";
import { test } from "node:test";

import { main } from "../cli.ts";
import { departedTypes, loadAnswers, tablesOf } from "./reference.ts";

test("--library komira starts a session with --threads and serves the protocol over it", async () => {
  const key = "h2o/q1";
  const expected = loadAnswers()[key]!;
  assert.equal(typeof expected.sql, "string");
  const requests = [
    { op: "prepare", threads: 2, memory_limit_bytes: 1 << 30, tables: await tablesOf(key) },
    { op: "run", key, suite: "h2o", id: "q1", sql: expected.sql, materialize: false },
    { op: "close" },
  ];
  async function* lines(): AsyncGenerator<string> {
    for (const r of requests) {
      yield JSON.stringify(r);
    }
  }
  let out = "";
  const code = await main(["--library", "komira", "--threads", "2"], lines(), (text) => ((out += text), Promise.resolve()));
  assert.equal(code, 0);
  const replies = out.trimEnd().split("\n").map((l) => JSON.parse(l) as Record<string, unknown>);
  assert.equal(replies[0]?.["library"], "komira");
  assert.equal(replies[0]?.["compare"], "typed");
  assert.equal(replies[0]?.["threads"], "2 (Session threads)");
  assert.deepEqual(replies[1], { reply: "rows", row_count: expected.rows.length, types: departedTypes(expected.types) });
  assert.deepEqual(replies[2], { reply: "closed" });
});

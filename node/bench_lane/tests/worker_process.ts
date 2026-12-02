// A lane worker run as a child process by the pinned node, driven through its
// standard input and output as the runner drives it.

import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import path from "node:path";
import { createInterface } from "node:readline";

import { ROOT, type Expected, difference, tablesOf } from "./reference.ts";
import { parseJson } from "./json.ts";

/** The worker's file. */
export const WORKER = path.join(ROOT, "lane_worker.ts");

/** What a request got back: the reply, and for rows the rows line. */
export type Reply = Record<string, unknown>;

export class WorkerProcess {
  readonly #child: ChildProcessWithoutNullStreams;
  readonly #lines: AsyncIterator<string>;
  readonly #exited: Promise<number | null>;
  #stderr = "";

  /** Starts the worker with `args` (the flags after the script). */
  constructor(args: readonly string[]) {
    // The node's own environment, less the variable that makes a child write coverage into the test's directory.
    const env: Record<string, string> = {};
    for (const [name, value] of Object.entries(process.env)) {
      if (value !== undefined && name !== "NODE_V8_COVERAGE") {
        env[name] = value;
      }
    }
    this.#child = spawn(process.execPath, [WORKER, ...args], { cwd: ROOT, env, stdio: ["pipe", "pipe", "pipe"] });
    this.#child.stderr.setEncoding("utf8");
    this.#child.stderr.on("data", (chunk: string) => {
      this.#stderr += chunk;
    });
    this.#child.stdin.on("error", () => undefined);
    this.#lines = createInterface({ input: this.#child.stdout, crlfDelay: Infinity })[Symbol.asyncIterator]();
    this.#exited = new Promise((resolve) => this.#child.once("close", (code) => resolve(code)));
  }

  /** What the worker wrote to standard error. */
  get stderr(): string {
    return this.#stderr;
  }

  /** Sends one line, which is the JSON of `request` unless it is a string. */
  send(request: unknown): void {
    this.#child.stdin.write(`${typeof request === "string" ? request : JSON.stringify(request)}\n`);
  }

  /** The next line the worker wrote, or null when it has closed its output. */
  async line(): Promise<string | null> {
    const next = await this.#lines.next();
    return next.done === true ? null : next.value;
  }

  /** The next reply, parsed. */
  async reply(): Promise<Reply> {
    const line = await this.line();
    if (line === null) {
      throw new Error(`the worker closed its output; its stderr: ${this.#stderr}`);
    }
    return parseJson(line) as Reply;
  }

  /** Closes the input and waits for the worker to end; its exit code. */
  async end(): Promise<number | null> {
    this.#child.stdin.end();
    return this.#exited;
  }

  /** Waits for the worker to end without closing its input; its exit code. */
  exited(): Promise<number | null> {
    return this.#exited;
  }
}

/** The `prepare` request for `key`'s tables. */
export async function prepareRequest(key: string, threads: number): Promise<Record<string, unknown>> {
  return { op: "prepare", threads, memory_limit_bytes: 1 << 30, tables: await tablesOf(key) };
}

/** A `run` request for `key`; `sql` is the text komira runs (the other libraries ignore it). */
export function runRequest(key: string, sql: string, materialize: boolean): Record<string, unknown> {
  const [suite, id] = key.split("/") as [string, string];
  return { op: "run", key, suite, id, sql, materialize };
}

/** What running a corpus key through a worker came to: a refusal, or the first difference from DuckDB's answer (null: none). */
export type Outcome =
  | { kind: "refused"; construct: string }
  | { kind: "exec_fail"; message: string }
  | { kind: "checked"; difference: string | null };

/** Runs `key` with its rows through `worker` and compares the answer with `expected`. A refusal and an
 * execution failure are outcomes of their own; any other reply that is not rows is a difference. */
export async function runAndCompare(worker: WorkerProcess, key: string, expected: Expected, mode: "typed" | "values"): Promise<Outcome> {
  worker.send(runRequest(key, expected.sql ?? "", true));
  const reply = await worker.reply();
  if (reply["reply"] === "refused") {
    return { kind: "refused", construct: String(reply["construct"]) };
  }
  if (reply["reply"] === "exec_fail") {
    return { kind: "exec_fail", message: String(reply["message"]) };
  }
  if (reply["reply"] !== "rows") {
    return { kind: "checked", difference: `${key}: ${JSON.stringify(reply)}` };
  }
  const rows = await worker.line();
  if (rows === null) {
    return { kind: "checked", difference: `${key}: no rows line` };
  }
  const parsed = parseJson(rows) as Record<string, unknown>[];
  return { kind: "checked", difference: difference(expected, { row_count: reply["row_count"], types: reply["types"] }, parsed, mode) };
}

// The protocol of a lane worker (README.md): one request per line on the
// input, one reply per line on the output, a `rows` reply with rows followed by
// the rows. This module is the protocol alone; the library behind it is a
// `Backend` (backend_polars.ts, backend_komira.ts) and the process's streams
// belong to lane_worker.ts.

import { Refusal, rowsText, type Answer } from "./convert.ts";

/** A table the runner registers: its name, the absolute path of its Parquet file and its row count. */
export interface TableSpec {
  readonly name: string;
  readonly path: string;
  readonly rows: number;
}

/** A `prepare` request. A `memoryLimitBytes` of 0 is no limit. */
export interface PrepareRequest {
  readonly threads: number;
  readonly memoryLimitBytes: number;
  readonly tables: readonly TableSpec[];
}

/** A `run` request. */
export interface RunRequest {
  readonly key: string;
  readonly suite: string;
  readonly id: string;
  /** The corpus' SQL text, which the runner sends and neither library of this lane reads: each runs the program of its `key`. */
  readonly sql: string;
  readonly materialize: boolean;
}

/** What a library says it was given, the body of the `prepared` reply. */
export interface Prepared {
  readonly lane: string;
  readonly library: string;
  readonly version: string;
  readonly threads: string;
  readonly memoryLimit: string;
  readonly compare: "typed" | "values";
}

/** A library behind the protocol. `run` throws a `Refusal` for a query it cannot run, any other error for a failed run. */
export interface Backend {
  prepare(request: PrepareRequest): Promise<Prepared>;
  run(request: RunRequest): Promise<Answer>;
  close(): Promise<void>;
}

/** A request the worker cannot serve: the reply is a `fault` and the worker ends. */
class Fault extends Error {}

type Json = Record<string, unknown>;

function field<T>(request: Json, name: string, check: (v: unknown) => v is T, what: string): T {
  const value = request[name];
  if (!check(value)) {
    throw new Fault(`the request field "${name}" must be ${what}`);
  }
  return value;
}

const isString = (v: unknown): v is string => typeof v === "string";
const isBool = (v: unknown): v is boolean => typeof v === "boolean";
const isCount = (v: unknown): v is number => typeof v === "number" && Number.isSafeInteger(v) && v >= 0;
const isPositive = (v: unknown): v is number => isCount(v) && v > 0;
const isList = (v: unknown): v is unknown[] => Array.isArray(v);

function tableSpec(value: unknown): TableSpec {
  if (typeof value !== "object" || value === null) {
    throw new Fault("each entry of \"tables\" must be an object");
  }
  const t = value as Json;
  return {
    name: field(t, "name", isString, "a string"),
    path: field(t, "path", isString, "a string"),
    rows: field(t, "rows", isCount, "a non-negative integer"),
  };
}

function prepareRequest(request: Json): PrepareRequest {
  return {
    threads: field(request, "threads", isPositive, "a positive integer"),
    memoryLimitBytes: "memory_limit_bytes" in request ? field(request, "memory_limit_bytes", isCount, "a non-negative integer") : 0,
    tables: field(request, "tables", isList, "an array").map(tableSpec),
  };
}

function runRequest(request: Json): RunRequest {
  return {
    key: field(request, "key", isString, "a string"),
    suite: field(request, "suite", isString, "a string"),
    id: field(request, "id", isString, "a string"),
    sql: field(request, "sql", isString, "a string"),
    materialize: field(request, "materialize", isBool, "true or false"),
  };
}

function parse(line: string): Json {
  let request: unknown;
  try {
    request = JSON.parse(line);
  } catch (e) {
    throw new Fault(`the request is not JSON: ${(e as Error).message}`);
  }
  if (typeof request !== "object" || request === null || Array.isArray(request)) {
    throw new Fault("the request must be a JSON object");
  }
  return request as Json;
}

/** A token of the `refused` reply: lower case letters, digits, `_` and `.`; anything else becomes `_`. */
export function constructToken(construct: string): string {
  return construct.toLowerCase().replace(/[^a-z0-9_.]/g, "_");
}

/**
 * Serves the requests of `lines` until the input ends (0) or a fault ends the
 * worker (1), writing each reply with `write`. `threads` is the thread count
 * the worker was started with: a `prepare` for another one is a fault.
 */
export async function serve(
  lines: AsyncIterable<string>,
  write: (text: string) => Promise<void>,
  backend: Backend,
  threads: number,
): Promise<number> {
  const reply = (body: Json, rows?: string): Promise<void> => write(`${JSON.stringify(body)}\n${rows === undefined ? "" : `${rows}\n`}`);
  let prepared = false;
  const handle = async (request: Json): Promise<void> => {
    const op = request["op"];
    if (op === "prepare") {
      const r = prepareRequest(request);
      if (r.threads !== threads) {
        throw new Fault(`the worker was started with --threads ${threads}; prepare asks for ${r.threads}`);
      }
      if (prepared) {
        await backend.close();
        prepared = false;
      }
      const info = await backend.prepare(r);
      prepared = true;
      await reply({
        reply: "prepared",
        lane: info.lane,
        library: info.library,
        version: info.version,
        threads: info.threads,
        memory_limit: info.memoryLimit,
        compare: info.compare,
      });
    } else if (op === "run") {
      const r = runRequest(request);
      if (!prepared) {
        throw new Fault("run before prepare");
      }
      let answer: Answer;
      let rows: string | undefined;
      try {
        answer = await backend.run(r);
        rows = r.materialize ? rowsText(answer) : undefined;
      } catch (e) {
        if (e instanceof Refusal) {
          await reply({ reply: "refused", construct: constructToken(e.construct) });
        } else {
          await reply({ reply: "exec_fail", message: e instanceof Error ? e.message : String(e) });
        }
        return;
      }
      await reply({ reply: "rows", row_count: answer.rowCount, types: answer.columns.map((c) => c.type) }, rows);
    } else if (op === "close") {
      await backend.close();
      prepared = false;
      await reply({ reply: "closed" });
    } else {
      throw new Fault(`unknown op ${JSON.stringify(op)}`);
    }
  };
  try {
    for await (const line of lines) {
      await handle(parse(line));
    }
  } catch (e) {
    await reply({ reply: "fault", message: e instanceof Error ? e.message : String(e) });
    await backend.close().catch(() => undefined);
    return 1;
  }
  await backend.close();
  return 0;
}

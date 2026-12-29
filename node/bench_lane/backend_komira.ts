// The komira library of the TypeScript lane: the komira TypeScript SDK, one
// Session for the run, and the lazy-frame programs of queries_komira.ts run over
// the Parquet files `prepare` was given: each program is collected as the
// answer.

import { KomiraError, UnsupportedOperation, type Session } from "@komira-ai/komira";

import { Refusal, type Answer } from "./convert.ts";
import { arrowAnswer } from "./convert_arrow.ts";
import { QUERIES, parquetScan, type Komira, type Query } from "./queries_komira.ts";
import type { Backend, Prepared, PrepareRequest, RunRequest } from "./worker.ts";

/** The steps of a run before it executes: an error from one of them is the engine refusing the program. */
const PLANNING_STEPS: ReadonlySet<string> = new Set(["parse", "bind", "optimize", "lower"]);

/** The refusal the engine's error is, named `<step>.<CODE>` (or the step or the code alone), or null for an error of the run itself. */
export function refusalOf(error: unknown): Refusal | null {
  if (!(error instanceof KomiraError)) {
    return null;
  }
  const planning = error.step !== null && PLANNING_STEPS.has(error.step);
  if (!planning && !(error instanceof UnsupportedOperation)) {
    return null;
  }
  const construct = [error.step, error.code].filter((part) => part !== null).join(".");
  return new Refusal(construct === "" ? "unsupported" : construct, error.message);
}

/**
 * The komira backend over the module `komira`. `session` makes a Session
 * with the thread count and the memory limit (undefined: none) `prepare` is
 * given, by default a `Session` of the module; `queries` are the programs by
 * corpus key.
 */
export function komiraBackend(
  komira: Komira,
  session: (options: { threads: number; memoryLimit?: number }) => Session = (options) => new komira.Session(options),
  queries: Readonly<Record<string, Query>> = QUERIES,
): Backend {
  let open: Session | null = null;
  let paths = new Map<string, string>();
  const close = async (): Promise<void> => {
    const s = open;
    open = null;
    paths = new Map();
    await s?.[Symbol.asyncDispose]();
  };
  return {
    async prepare(request: PrepareRequest): Promise<Prepared> {
      await close();
      const options = request.memoryLimitBytes > 0 ? { threads: request.threads, memoryLimit: request.memoryLimitBytes } : { threads: request.threads };
      const s = session(options);
      open = s;
      // The files' schemas are read here, so that a file that cannot be read is a fault of `prepare`.
      for (const table of request.tables) {
        await (await komira.scanParquet(table.path, { session: s }).head(0).collect()).toArrow();
      }
      paths = new Map(request.tables.map((t) => [t.name, t.path]));
      return {
        lane: "typescript",
        library: "komira",
        version: komira.version,
        threads: `${request.threads} (Session threads)`,
        memoryLimit: request.memoryLimitBytes > 0 ? `${request.memoryLimitBytes} bytes (Session memoryLimit)` : "none given (the Session default)",
        compare: "values",
      };
    },

    async run(request: RunRequest): Promise<Answer> {
      const query = Object.hasOwn(queries, request.key) ? queries[request.key] : undefined;
      if (query === undefined) {
        throw new Refusal("no_query", `the komira lane has no query ${request.key}`);
      }
      try {
        return arrowAnswer(await (await query(komira, parquetScan(komira, open as Session, paths)).collect()).toArrow());
      } catch (e) {
        throw refusalOf(e) ?? e;
      }
    },

    close,
  };
}

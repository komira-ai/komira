// The komira library of the TypeScript lane: the komira TypeScript SDK, one
// Session for the run, the Parquet files registered by `prepare` and each
// query's SQL text run as it is given.

import { KomiraError, UnsupportedOperation, type Session } from "@komira-ai/komira";

import { Refusal, type Answer } from "./convert.ts";
import { arrowAnswer } from "./convert_arrow.ts";
import type { Backend, Prepared, PrepareRequest, RunRequest } from "./worker.ts";

/** The steps of a query before it runs: an error from one of them is the engine refusing the query. */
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
 * The komira backend. `session` makes a Session with the thread count and
 * the memory limit (undefined: none) `prepare` is given; `version` is the
 * package's version.
 */
export function komiraBackend(
  version: string,
  session: (options: { threads: number; memoryLimit?: number }) => Session,
): Backend {
  let open: Session | null = null;
  const close = async (): Promise<void> => {
    const s = open;
    open = null;
    await s?.[Symbol.asyncDispose]();
  };
  return {
    async prepare(request: PrepareRequest): Promise<Prepared> {
      await close();
      const options = request.memoryLimitBytes > 0 ? { threads: request.threads, memoryLimit: request.memoryLimitBytes } : { threads: request.threads };
      const s = session(options);
      open = s;
      for (const table of request.tables) {
        await s.registerParquet(table.name, table.path);
      }
      return {
        lane: "typescript",
        library: "komira",
        version,
        threads: `${request.threads} (Session threads)`,
        memoryLimit: request.memoryLimitBytes > 0 ? `${request.memoryLimitBytes} bytes (Session memoryLimit)` : "none given (the Session default)",
        compare: "typed",
      };
    },

    async run(request: RunRequest): Promise<Answer> {
      const s = open as Session;
      try {
        return arrowAnswer(await (await s.sql(request.sql)).toArrow());
      } catch (e) {
        throw refusalOf(e) ?? e;
      }
    },

    close,
  };
}

// The polars library of the TypeScript lane: nodejs-polars, running the lazy
// queries of queries_polars.ts over the Parquet files `prepare` registered.

import { Refusal, type Answer } from "./convert.ts";
import { polarsAnswer, type PolarsFrame } from "./convert_polars.ts";
import { QUERIES, parquetScan, type Polars } from "./queries_polars.ts";
import type { Backend, Prepared, PrepareRequest, RunRequest } from "./worker.ts";

/**
 * The polars backend over the module `pl` (imported by the caller after
 * POLARS_MAX_THREADS was set from `--threads`, which is when polars sizes its
 * pool). nodejs-polars reports neither its pool size nor a memory limit, so
 * the `prepared` reply says what the worker set and what the library lacks.
 */
export function polarsBackend(pl: Polars, threads: number): Backend {
  let paths = new Map<string, string>();
  return {
    prepare(request: PrepareRequest): Promise<Prepared> {
      paths = new Map(request.tables.map((t) => [t.name, t.path]));
      const limit = request.memoryLimitBytes > 0 ? `; the requested ${request.memoryLimitBytes} bytes is not applied` : "";
      return Promise.resolve({
        lane: "typescript",
        library: "polars",
        version: String(pl.version),
        threads: `${threads} (POLARS_MAX_THREADS; nodejs-polars does not report its pool size)`,
        memoryLimit: `none (nodejs-polars has no memory limit${limit})`,
        compare: "values",
      });
    },

    async run(request: RunRequest): Promise<Answer> {
      const query = Object.hasOwn(QUERIES, request.key) ? QUERIES[request.key] : undefined;
      if (query === undefined) {
        throw new Refusal("no_query", `the polars lane has no query ${request.key}`);
      }
      return polarsAnswer((await query(pl, parquetScan(pl, paths)).collect()) as PolarsFrame);
    },

    close(): Promise<void> {
      paths = new Map();
      return Promise.resolve();
    },
  };
}

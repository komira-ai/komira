// The command line of the worker: `--library <polars|komira> --threads <N>`,
// and the choice and import of the library's backend. lane_worker.ts gives it
// the process's streams.

import { serve, type Backend } from "./worker.ts";

/** The value of `--name` in `argv`, which must be given with a value. */
function flag(argv: readonly string[], name: string): string {
  const at = argv.indexOf(`--${name}`);
  const value = at < 0 ? undefined : argv[at + 1];
  if (value === undefined) {
    throw new Error(`usage: lane_worker.ts --library <polars|komira> --threads <N> (missing --${name})`);
  }
  return value;
}

/**
 * The backend of `library`. Its module is imported only now: polars sizes its
 * thread pool when it is imported, so the worker sets POLARS_MAX_THREADS from
 * its own `--threads` flag first.
 */
async function backend(library: string, threads: number): Promise<Backend> {
  if (library === "polars") {
    process.env["POLARS_MAX_THREADS"] = String(threads);
    const { polarsBackend } = await import("./backend_polars.ts");
    return polarsBackend((await import("nodejs-polars")).default, threads);
  }
  if (library === "komira") {
    const { Session, version } = await import("@komira-ai/komira");
    const { komiraBackend } = await import("./backend_komira.ts");
    return komiraBackend(version, (options) => new Session(options));
  }
  throw new Error(`unknown library ${JSON.stringify(library)}: it is polars or komira`);
}

/** Starts the worker `argv` names over the requests `lines` and the replies `write`; its exit code. A usage error is thrown. */
export async function main(argv: readonly string[], lines: AsyncIterable<string>, write: (text: string) => Promise<void>): Promise<number> {
  const threads = Number(flag(argv, "threads"));
  if (!Number.isSafeInteger(threads) || threads < 1) {
    throw new Error("--threads must be a positive integer");
  }
  return serve(lines, write, await backend(flag(argv, "library"), threads), threads);
}

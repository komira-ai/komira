// The worker of the TypeScript lane: `node lane_worker.ts --library
// <polars|komira> --threads <N>`. It serves the protocol of README.md on
// standard input and output; the work is in cli.ts.

import { createInterface } from "node:readline";

import { main } from "./cli.ts";

const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
const write = (text: string): Promise<void> => new Promise((resolve, reject) => process.stdout.write(text, (e) => (e ? reject(e) : resolve())));
try {
  process.exitCode = await main(process.argv.slice(2), lines, write);
} catch (e) {
  process.stderr.write(`${e instanceof Error ? e.message : String(e)}\n`);
  process.exitCode = 1;
}
// A fault ends the worker with its input still open.
lines.close();
process.stdin.destroy();

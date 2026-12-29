// The argument checks of a lazy frame's write terminals, `sinkCSV`,
// `sinkParquet` and `sinkNdJson` (frame.ts), with nodejs-polars' option
// names: komira's polars-shaped Python frame's (python/komira/pl/_sink.py),
// rule for rule.
//
// Each check returns what the engine is given, the destination and the
// codec, or throws before the library is called: a value komira writes
// otherwise is refused by name with UnsupportedOperation, a value of the
// wrong type with a TypeError, and an option nodejs-polars has and these do
// not take with a TypeError naming it.

import { UnsupportedOperation } from "./errors.ts";
import { optionsOf } from "./options.ts";
import type { WriteCodec, WriteTarget } from "./plan_tree.ts";
import { filePath } from "./session.ts";

/** The options of `sinkCSV`, in the shape of nodejs-polars; each is taken only at the value komira writes. */
export interface SinkCsvOptions {
  /** Whether a header line of the column names comes first: true, the only value komira writes. */
  readonly includeHeader?: boolean | undefined;
  /** The cell separator: `,`, the only one komira writes. */
  readonly separator?: string | undefined;
  /** The end of each line: `\n`, the only one komira writes. */
  readonly lineTerminator?: string | undefined;
  /** The character a cell is quoted with: `"`, the only one komira writes. */
  readonly quoteChar?: string | undefined;
  /** The text of a null: the empty cell, the only one komira writes (`""` or undefined). */
  readonly nullValue?: string | undefined;
  /** Whether a byte order mark comes first: false, the only value komira writes. */
  readonly includeBom?: boolean | undefined;
  /** `"uncompressed"` (the default), `"gzip"` or `"zstd"`. */
  readonly compression?: "uncompressed" | "gzip" | "zstd" | undefined;
  /** Refused: komira writes each codec at its default level. */
  readonly compressionLevel?: number | undefined;
  /** Taken either way: a sorted frame is written in its order. */
  readonly maintainOrder?: boolean | undefined;
}

/** The options of `sinkParquet`. */
export interface SinkParquetOptions {
  /** `"zstd"` (the default), `"snappy"`, `"gzip"`, `"lz4"` or `"uncompressed"`. */
  readonly compression?: "zstd" | "snappy" | "gzip" | "lz4" | "uncompressed" | undefined;
  /** Refused: komira writes each codec at its default level. */
  readonly compressionLevel?: number | undefined;
  /** Taken either way: a sorted frame is written in its order. */
  readonly maintainOrder?: boolean | undefined;
}

/** The options of `sinkNdJson`. */
export interface SinkNdJsonOptions {
  /** `"uncompressed"` (the default), `"gzip"` or `"zstd"`. */
  readonly compression?: "uncompressed" | "gzip" | "zstd" | undefined;
  /** Refused: komira writes each codec at its default level. */
  readonly compressionLevel?: number | undefined;
  /** Taken either way: a sorted frame is written in its order. */
  readonly maintainOrder?: boolean | undefined;
}

const unsupported = (verb: string, name: string, value: unknown, what: string): UnsupportedOperation =>
  new UnsupportedOperation(`${verb}(${name}: ${JSON.stringify(value)}) is not supported: ${what}`);

/** The path a sink writes to: a string or a `file:` URL, made absolute now; a string with `://` as it is, for the engine to refuse by name. */
function destination(verb: string, path: unknown): string {
  if (typeof path === "string" && path.includes("://")) {
    return path;
  }
  if (typeof path !== "string" && !(path instanceof URL)) {
    throw new TypeError(`${verb}: the path must be a string or a file: URL, not ${path === null ? "null" : typeof path}`);
  }
  return filePath(path);
}

function flag(verb: string, name: string, value: unknown, dflt: boolean): boolean {
  if (value === undefined) {
    return dflt;
  }
  if (typeof value !== "boolean") {
    throw new TypeError(`${verb}: ${name} must be a boolean`);
  }
  return value;
}

/** The options every sink takes. */
function common(verb: string, o: Record<string, unknown>): void {
  if (o["compressionLevel"] !== undefined) {
    throw unsupported(verb, "compressionLevel", o["compressionLevel"], "komira writes each codec at its default level");
  }
  flag(verb, "maintainOrder", o["maintainOrder"], true);
}

function codecOf(verb: string, value: unknown, names: readonly WriteCodec[], dflt: WriteCodec, listed: string): WriteCodec {
  if (value === undefined) {
    return dflt;
  }
  if (typeof value !== "string") {
    throw new TypeError(`${verb}: compression must be a string`);
  }
  if (!(names as readonly string[]).includes(value)) {
    throw unsupported(verb, "compression", value, `komira writes ${listed}`);
  }
  return value as WriteCodec;
}

const TEXT: readonly WriteCodec[] = ["uncompressed", "gzip", "zstd"];
const TEXT_LISTED = "'uncompressed', 'gzip' or 'zstd'";

/** The target of `sinkCSV(path, options)`. */
export function csvTarget(path: unknown, options: unknown): WriteTarget {
  const verb = "sinkCSV";
  const o = optionsOf(
    "the sinkCSV options",
    options,
    ["compression", "compressionLevel", "includeBom", "includeHeader", "lineTerminator", "maintainOrder", "nullValue", "quoteChar", "separator"],
  );
  const dest = destination(verb, path);
  if (!flag(verb, "includeHeader", o["includeHeader"], true)) {
    throw unsupported(verb, "includeHeader", false, "komira writes a header line of the column names");
  }
  const text: readonly (readonly [string, string, string])[] = [
    ["separator", ",", "komira separates cells with ','"],
    ["lineTerminator", "\n", "komira ends each line with '\\n'"],
    ["quoteChar", '"', "komira quotes a cell with '\"'"],
  ];
  for (const [name, dflt, what] of text) {
    const value = o[name];
    if (value !== undefined && value !== dflt) {
      throw unsupported(verb, name, value, what);
    }
  }
  const nullValue = o["nullValue"];
  if (nullValue !== undefined && nullValue !== "") {
    throw unsupported(verb, "nullValue", nullValue, "komira writes NULL as an empty cell");
  }
  if (flag(verb, "includeBom", o["includeBom"], false)) {
    throw unsupported(verb, "includeBom", true, "komira writes no byte order mark");
  }
  common(verb, o);
  return { path: dest, format: "csv", codec: codecOf(verb, o["compression"], TEXT, "uncompressed", TEXT_LISTED) };
}

/** The target of `sinkParquet(path, options)`. */
export function parquetTarget(path: unknown, options: unknown): WriteTarget {
  const verb = "sinkParquet";
  const o = optionsOf("the sinkParquet options", options, ["compression", "compressionLevel", "maintainOrder"]);
  const dest = destination(verb, path);
  common(verb, o);
  const names: readonly WriteCodec[] = ["zstd", "snappy", "gzip", "lz4", "uncompressed"];
  return { path: dest, format: "parquet", codec: codecOf(verb, o["compression"], names, "zstd", "'zstd', 'snappy', 'gzip', 'lz4' or 'uncompressed'") };
}

/** The target of `sinkNdJson(path, options)`. */
export function ndjsonTarget(path: unknown, options: unknown): WriteTarget {
  const verb = "sinkNdJson";
  const o = optionsOf("the sinkNdJson options", options, ["compression", "compressionLevel", "maintainOrder"]);
  const dest = destination(verb, path);
  common(verb, o);
  return { path: dest, format: "jsonl", codec: codecOf(verb, o["compression"], TEXT, "uncompressed", TEXT_LISTED) };
}

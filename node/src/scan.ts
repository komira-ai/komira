// What the readers of a lazy frame read: the arguments of `scanParquet`,
// `scanCsv` and `scanNdjson` (frame.ts) as a ScanSpec, checked at the call,
// and the `WireScanSource` a ScanSpec gives when `collect()` reads it.
//
// A reader takes a local path, a `files` source (files.ts), or the URL of an
// object store with nodejs-polars' `cloudOptions` (cloud_options.ts), which
// is the `files` source it names. The plan of each is the one komira's Python
// frame writes (python/komira/pl/_frame.py), which binds a source at the scan
// where this frame binds it at `collect()`, and which takes no URL as text:
//
// - `scanParquet` binds a `files` source on the frame's session under a name
//   of the source's own, `#frame-source-<n>`, each time the frame is
//   collected: the source's credential is sealed on the session, the library
//   reads the footers and lists a glob, and the scan names what the name is
//   bound to. For an object store the plan holds the name, the object keys
//   and the schema, and no credential, endpoint or bucket;
// - `scanCsv` and `scanNdjson` read a `files` source of a local path as that
//   path. The engine has no reader of CSV or JSON objects yet, so a source of
//   a URL is refused by name at the call, and a URL given as text is handed to
//   the library, whose refusal rejects `collect()`.

import { statSync } from "node:fs";

import { cloudFiles } from "./cloud_options.ts";
import { UnsupportedOperation } from "./errors.ts";
import { FileSource, files, sourceOf, urlOf } from "./files.ts";
import { optionsOf } from "./options.ts";
import { decode, type Message } from "./plan_wire.ts";
import { filePath, Session } from "./session.ts";

/** The `KOMIRA_HIVE_*` modes of komira_parquet_source. */
const HIVE_AUTO = 0;
const HIVE_ON = 1;
const HIVE_OFF = 2;

/** What a reader takes besides a `files` source: a local path as text, a `file:` `URL` object, or an object store's URL as either. */
export type ScanPath = string | URL;

/** nodejs-polars' `cloudOptions`: how to reach an object store, by the names its options have there (`aws_access_key_id`, ...). */
export type CloudOptions = Readonly<Record<string, string | number | boolean | undefined>>;

/** The options of `scanParquet`. */
export interface ScanParquetOptions {
  /**
   * Whether the `key=value` folders of the files' paths are columns after the
   * files' own: undefined reads them for a directory and not for a file or a
   * glob; true reads them; false does not. A `files` source and a URL take
   * undefined only.
   */
  readonly hivePartitioning?: boolean | undefined;
  /** Who reads an object store's URL and how, by nodejs-polars' option names; not read for a local path. */
  readonly cloudOptions?: CloudOptions | undefined;
  /** The session the frame runs on; the default session when undefined. */
  readonly session?: Session | undefined;
}

/** The options of `scanCsv`, in the shape of nodejs-polars. */
export interface ScanCsvOptions {
  /** Whether the first line names the columns; true when undefined. */
  readonly hasHeader?: boolean | undefined;
  /** The field separator, one ASCII character other than NUL; `,` when undefined. */
  readonly sep?: string | undefined;
  /** As `scanParquet` takes them. The engine reads no CSV object yet, so `collect()` rejects for a URL. */
  readonly cloudOptions?: CloudOptions | undefined;
  /** The session the frame runs on; the default session when undefined. */
  readonly session?: Session | undefined;
}

/** The options of `scanNdjson`. */
export interface ScanNdjsonOptions {
  /** As `scanParquet` takes them. The engine reads no JSON object yet, so `collect()` rejects for a URL. */
  readonly cloudOptions?: CloudOptions | undefined;
  /** The session the frame runs on; the default session when undefined. */
  readonly session?: Session | undefined;
}

/** What a reader reads, and how; `path` names it among the sources of one plan. */
export type ScanSpec =
  | {
      readonly format: "parquet";
      readonly path: string;
      /** polars' `hivePartitioning`; undefined for none given. */
      readonly hive: boolean | undefined;
    }
  /** Parquet files a `files` source names, bound under the name `path`. */
  | { readonly format: "files"; readonly path: string; readonly source: FileSource }
  | { readonly format: "csv"; readonly path: string; readonly delimiter: number; readonly hasHeader: boolean }
  | { readonly format: "ndjson"; readonly path: string };

/** What a reader's arguments say: what it reads, and the session it runs on (null for the default one). */
export interface Scan {
  readonly scan: ScanSpec;
  readonly session: Session | null;
}

/**
 * Where a frame's terminal gets a source's bytes: libkomira through the addon
 * on a session, or a stand-in in the tests.
 */
export interface SourceReader {
  /** The `WireSchema` bytes of one Parquet file. */
  parquetSchema(path: string): Promise<Uint8Array>;
  /** The `WireParquetSource` bytes of the files a glob or a directory names, in a `KOMIRA_HIVE_*` mode. */
  parquetSource(path: string, hive: number): Promise<Uint8Array>;
  /** The `WireParquetSource` bytes of the files `source` names, bound on the session under `name`. */
  boundSource(name: string, source: FileSource): Promise<Uint8Array>;
  /** The `WireScanBinding` bytes of a CSV file, its field delimiter a byte. */
  csvBinding(path: string, delimiter: number, hasHeader: boolean): Promise<Uint8Array>;
  /** The `WireScanBinding` bytes of a newline-delimited JSON file. */
  jsonBinding(path: string): Promise<Uint8Array>;
}

/** The characters that make a path a glob. */
const GLOB = /[*?[{]/;

/**
 * The `WireScanSource` of `spec`, read through `reader`: one file's schema,
 * the source of many files, of Hive partitions or of a `files` source, or a
 * file's binding.
 */
export async function readSource(spec: ScanSpec, reader: SourceReader): Promise<Message> {
  if (spec.format === "csv") {
    return { binding: decode("WireScanBinding", await reader.csvBinding(spec.path, spec.delimiter, spec.hasHeader)) };
  }
  if (spec.format === "ndjson") {
    return { binding: decode("WireScanBinding", await reader.jsonBinding(spec.path)) };
  }
  if (spec.format === "files") {
    return { parquet: decode("WireParquetSource", await reader.boundSource(spec.path, spec.source)) };
  }
  const found = statSync(spec.path, { throwIfNoEntry: false });
  const directory = found?.isDirectory() === true;
  const mode = spec.hive === undefined ? (directory ? HIVE_AUTO : HIVE_OFF) : spec.hive ? HIVE_ON : HIVE_OFF;
  // A file that exists is one file, whatever its name holds.
  const many = found?.isFile() !== true && (directory || GLOB.test(spec.path));
  if (mode === HIVE_OFF && !many) {
    const schema = decode("WireSchema", await reader.parquetSchema(spec.path));
    return { parquet: { paths: [spec.path], schema, fs_is_local: true } };
  }
  return { parquet: decode("WireParquetSource", await reader.parquetSource(spec.path, mode)) };
}

// ---- the arguments of the readers --------------------------------------------------

/** The name each `files` source a frame reads is bound under: one per source, so a source two frames read is bound once per plan. */
const NAMES = new WeakMap<FileSource, string>();
let named = 0;

function nameOf(source: FileSource): string {
  let name = NAMES.get(source);
  if (name === undefined) {
    named += 1;
    name = `#frame-source-${named}`;
    NAMES.set(source, name);
  }
  return name;
}

function sessionOption(value: unknown): Session | null {
  if (value !== undefined && !(value instanceof Session)) {
    throw new TypeError("session must be a Session");
  }
  return value ?? null;
}

/** The `files` source `source` is or, being a URL, names under `cloudOptions`; null for a local path. */
function sourceArgument(reader: string, source: unknown, cloudOptions: unknown): FileSource | null {
  if (source instanceof FileSource) {
    if (cloudOptions !== undefined) {
      throw new RangeError(`${reader}: cloudOptions is given beside a files source, which names its own credential and settings`);
    }
    return source;
  }
  const url = urlOf(source);
  if (cloudOptions !== undefined && (typeof cloudOptions !== "object" || cloudOptions === null || Array.isArray(cloudOptions))) {
    throw new TypeError("cloudOptions must be an object");
  }
  if (url === null) {
    return null;
  }
  return cloudOptions === undefined ? files(url) : cloudFiles(url, cloudOptions as CloudOptions);
}

/** The schemes of the object stores the library reads Parquet from. */
const OBJECT_STORES: ReadonlySet<string> = new Set(["s3", "s3a", "gs", "gcs", "az", "abfs", "abfss"]);

/**
 * The path a reader of CSV or JSON files (`kind`) reads: a local path made
 * absolute, that of a local `files` source, or a URL as it is, for the
 * library to refuse. A `files` source of a URL is refused by name
 * (`_local_files_path`, python/komira/_session.py).
 */
function textPath(reader: string, kind: "CSV" | "JSON", source: unknown, cloudOptions: unknown): string {
  const given = sourceArgument(reader, source, cloudOptions);
  if (given === null) {
    return filePath(source);
  }
  const { location, scheme } = sourceOf(given) as NonNullable<ReturnType<typeof sourceOf>>;
  if (scheme === null || source !== given) {
    return location;
  }
  if (OBJECT_STORES.has(scheme)) {
    throw new UnsupportedOperation(
      `BIND_SOURCE_UNSUPPORTED: ${reader} was given a files source of '${scheme}://', and the engine does not read ${kind} ` +
        "objects from an object store yet: that needs an object-store reader of CSV and JSON objects, which is not built. " +
        `Parquet objects of an object store are read by scanParquet, and a local ${kind} file by a files source of its path`,
      { code: "BIND_SOURCE_UNSUPPORTED" },
    );
  }
  const missing =
    scheme === "http" || scheme === "https"
      ? `an ${scheme}:// source, with its credential rules, is not built (komira-ai/komira#2345)`
      : `no store of this library reads '${scheme}://' locations`;
  throw new UnsupportedOperation(
    `STORAGE_URL_REFUSED: ${reader} was given a files source of '${scheme}://', which this library does not read: ${missing}. ` +
      `A local ${kind} file is read by a files source of its path`,
    { code: "STORAGE_URL_REFUSED" },
  );
}

/** What `scanParquet(source, options)` reads. */
export function parquetScan(source: unknown, options: unknown): Scan {
  const o = optionsOf("the scanParquet options", options, ["cloudOptions", "hivePartitioning", "session"]);
  const hive = o["hivePartitioning"];
  if (hive !== undefined && typeof hive !== "boolean") {
    throw new TypeError("hivePartitioning must be a boolean");
  }
  const session = sessionOption(o["session"]);
  const given = sourceArgument("scanParquet", source, o["cloudOptions"]);
  if (given === null) {
    return { scan: { format: "parquet", path: filePath(source), hive }, session };
  }
  if (hive !== undefined) {
    throw new UnsupportedOperation(
      `scanParquet(hivePartitioning: ${hive}) with a files source or a URL is not supported: the library reads the Hive ` +
        "columns of a source's files as it binds them; leave hivePartitioning out",
    );
  }
  return { scan: { format: "files", path: nameOf(given), source: given }, session };
}

/** What `scanCsv(source, options)` reads. */
export function csvScan(source: unknown, options: unknown): Scan {
  const o = optionsOf("the scanCsv options", options, ["cloudOptions", "hasHeader", "sep", "session"]);
  const header = o["hasHeader"];
  if (header !== undefined && typeof header !== "boolean") {
    throw new TypeError("hasHeader must be a boolean");
  }
  const sep = o["sep"] ?? ",";
  if (typeof sep !== "string") {
    throw new TypeError("sep must be a string");
  }
  if (!/^[\x01-\x7f]$/.test(sep)) {
    throw new RangeError(`sep must be one ASCII character other than NUL, not ${JSON.stringify(sep)}`);
  }
  const session = sessionOption(o["session"]);
  const path = textPath("scanCsv", "CSV", source, o["cloudOptions"]);
  return { scan: { format: "csv", path, delimiter: sep.charCodeAt(0), hasHeader: header ?? true }, session };
}

/** What `scanNdjson(source, options)` reads. */
export function ndjsonScan(source: unknown, options: unknown): Scan {
  const o = optionsOf("the scanNdjson options", options, ["cloudOptions", "session"]);
  const session = sessionOption(o["session"]);
  return { scan: { format: "ndjson", path: textPath("scanNdjson", "JSON", source, o["cloudOptions"]) }, session };
}

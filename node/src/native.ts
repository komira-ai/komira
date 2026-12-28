// The Node addon over libkomira (node/komira_addon.c, node/README.md), loaded
// once per JavaScript environment, and the conversion of its errors into the
// package's own.
//
// `load` finds the platform package (platform.ts), picks the libkomira file of
// its native directory and checks the CPU (cpu.ts), and only then opens
// anything: the addon with require, then the library with the addon's `load`,
// which checks the ABI major version and resolves the functions the addon
// calls. Every failure is a LibraryLoadError (or UnsupportedCpuError) that
// names the file. Importing the package loads nothing; the first call that
// needs the library does. A refused library stays mapped (the Mojo runtime
// cannot be unloaded), and the next call tries again.
//
// The addon's own error codes (KOMIRA_ARG, KOMIRA_LOAD_FAILED, ...) and the
// KOMIRA_ERR_* names of the statuses stay in this module: `fromAddon` turns
// an error the addon threw, or a session call's rejection, into a KomiraError
// of the class the engine's code picks. A session's calls run on a native thread of
// its own (node/README.md, "The session thread") and return Promises.

import { createRequire } from "node:module";
import path from "node:path";

import type { ArrowAddon } from "./arrow_import.ts";
import type { Definition } from "./credentials.ts";
import { isFile, libraryPath, type Host } from "./cpu.ts";
import { KomiraError, LibraryLoadError, errorClass, stepOf } from "./errors.ts";
import { ADDON, NATIVE, defaultHost, platformPackage, platformPackageDir } from "./platform.ts";

/** A session of the addon: an external it made, opaque to JavaScript. */
export type Handle = object;

/** The calls of the addon this package makes (node/README.md, "The calls"). */
export interface Addon extends ArrowAddon {
  load(path: string): void;
  abiVersion(): number;
  /**
   * A context: `komira_ctx_new`, or `komira_ctx_new_with_options` when an
   * option is given and not 0 (0 or undefined is the engine's own value).
   */
  newSession(threads?: number, memoryLimit?: number): Handle;
  /** Refuses later calls at once; the Promise settles once the context is freed, after the calls made before it. */
  freeSession(session: Handle): Promise<void>;
  /** Runs on the session's own thread; the Promise rejects with the call's status. */
  registerParquet(session: Handle, name: string, path: string): Promise<void>;
  /**
   * On the session's thread: seals `credential` (komira_credential_add, _set
   * for each field, _seal) unless it is null, then komira_add_sql_binding of
   * `source`, the WireBoundSource bytes. The Promise rejects with the status
   * of the first call that failed.
   */
  addSqlBinding(session: Handle, name: string, source: Uint8Array, credential: Definition | null): Promise<void>;
  /**
   * On the session's thread, as one call: seals `credential` and binds
   * `source` as addSqlBinding does, then komira_bound_source (ABI 1.15) of
   * `name`: the `WireParquetSource` bytes a scan names what it bound by.
   */
  bindSource(session: Handle, name: string, source: Uint8Array, credential: Definition | null): Promise<Uint8Array>;
  /** komira_sql_stream on the session's thread, its stream drained there: a result the Arrow calls read. */
  sql(session: Handle, query: string): Promise<object>;
  /** komira_parquet_schema: the `WireSchema` bytes of the Parquet file at `path`. */
  parquetSchema(session: Handle, path: string): Promise<Uint8Array>;
  /** komira_parquet_source (ABI 1.11): the `WireParquetSource` bytes of the files `path` names, in the `KOMIRA_HIVE_*` mode `hive`. */
  parquetSource(session: Handle, path: string, hive: number): Promise<Uint8Array>;
  /** komira_csv_binding: the `WireScanBinding` bytes of a CSV file; `delimiter` is a byte. */
  csvBinding(session: Handle, path: string, delimiter: number, hasHeader: boolean, allVarchar: boolean): Promise<Uint8Array>;
  /** komira_json_binding: the `WireScanBinding` bytes of a newline-delimited JSON file. */
  jsonBinding(session: Handle, path: string): Promise<Uint8Array>;
  /** komira_plan_stream (ABI 1.8): the plan bytes run, the stream drained, as `sql`'s result. */
  planStream(session: Handle, plan: Uint8Array): Promise<object>;
  /**
   * komira_plan_stream_run (ABI 1.12): the plan run under a run handle that
   * `signal` cancels and whose progress `onProgress` is given, as `sql`'s result.
   */
  planStreamRun(
    session: Handle,
    plan: Uint8Array,
    signal: AbortSignal | null,
    onProgress: ((done: number, total: number) => void) | null,
  ): Promise<object>;
  sessionStats(): { created: number; freed: number };
}

/** The addon with the library it loaded, and where both came from. */
export interface Native {
  readonly addon: Addon;
  /** The addon file. */
  readonly addonFile: string;
  /** The native directory (absolute). */
  readonly dir: string;
  /** The libkomira file of `dir` the addon opened. */
  readonly library: string;
}

let loaded: Native | undefined;
let hostOf: () => Host = defaultHost;

/**
 * Sets the host `load` reads in place of this process's (`defaultHost`), so
 * a test plants the platform and the cpuinfo.
 */
export function setHost(h: Host): void {
  hostOf = () => h;
}

/** Makes `load` read this process's host again. */
export function resetHost(): void {
  hostOf = defaultHost;
}

/**
 * The loaded library of this environment, loading it from the platform
 * package on the first call.
 */
export function load(): Native {
  if (loaded !== undefined) {
    return loaded;
  }
  const h = hostOf();
  const dir = platformPackageDir(platformPackage(h));
  return loadFrom(path.join(dir, ADDON), path.join(dir, NATIVE), h);
}

/** The message of an error a loader threw. */
function messageOf(e: unknown): string {
  return e instanceof Error ? e.message : String(e);
}

/**
 * Loads the addon `addonFile` and, with it, libkomira from the native
 * directory `nativeDir` on `host`. A second load of the same directory in
 * this environment returns the first without reading the CPU again; another
 * directory is refused.
 */
export function loadFrom(addonFile: string, nativeDir: string, h: Host): Native {
  const dir = path.resolve(nativeDir);
  if (loaded !== undefined) {
    if (loaded.dir === dir) {
      return loaded;
    }
    throw new LibraryLoadError(`libkomira is already loaded from ${loaded.dir}, so it cannot be loaded from ${dir}`);
  }
  const library = libraryPath(dir, h);
  if (!isFile(addonFile)) {
    throw new LibraryLoadError(
      `the Node addon ${addonFile} is missing, so the platform package is damaged: install it again`,
    );
  }
  let addon: Addon;
  try {
    addon = createRequire(import.meta.url)(addonFile) as Addon;
  } catch (e) {
    throw new LibraryLoadError(`cannot load the Node addon ${addonFile}: ${messageOf(e)}`);
  }
  try {
    addon.load(library);
  } catch (e) {
    // The addon says "cannot load libkomira: <the loader's message>" when the
    // file does not open, and names the version or the symbol otherwise.
    const message = messageOf(e).replace(/^cannot load libkomira: /, "");
    throw new LibraryLoadError(`cannot load libkomira from ${library}: ${message}`);
  }
  loaded = { addon, addonFile, dir, library };
  return loaded;
}

/**
 * The KomiraError for an error the addon threw. A failed C call carries its
 * status and the context's last error: its text becomes the message unchanged
 * (the addon's own message when the library gave no text), its named code the
 * error's `code` (null when empty) and its step number the error's `step`
 * (null for none or a number this package does not know). The status and the
 * code pick the class (`errorClass`). A stream `sql` could not drain keeps
 * its message with no status: its status is the stream callback's errno
 * value, not the ABI's. Anything else is the addon refusing its own use, a
 * session the library could not make, or a call the library is too old for,
 * and keeps its message with no status. A KomiraError (UnsupportedOperation
 * from the Arrow import) is returned as it is.
 */
export function fromAddon(e: unknown): KomiraError {
  if (e instanceof KomiraError) {
    return e;
  }
  const fields = (typeof e === "object" && e !== null ? e : {}) as {
    status?: unknown;
    code?: unknown;
    lastError?: unknown;
    lastErrorCode?: unknown;
    lastErrorStep?: unknown;
  };
  if (typeof fields.status !== "number" || fields.code === "KOMIRA_ARROW_STREAM") {
    return new KomiraError(messageOf(e));
  }
  const text = typeof fields.lastError === "string" && fields.lastError !== "" ? fields.lastError : messageOf(e);
  const code = typeof fields.lastErrorCode === "string" && fields.lastErrorCode !== "" ? fields.lastErrorCode : null;
  const cls = errorClass(fields.status, code);
  return new cls(text, { status: fields.status, code, step: stepOf(fields.lastErrorStep) });
}

/** `f()`, with an error the addon throws turned into a KomiraError. */
export function call<T>(f: () => T): T {
  try {
    return f();
  } catch (e) {
    throw fromAddon(e);
  }
}

/**
 * The value of the addon's Promise `f()`, with what it throws (a misuse,
 * before anything is queued) or rejects with (a failed C call, from the
 * session's thread) turned into a KomiraError.
 */
export async function callAsync<T>(f: () => Promise<T>): Promise<T> {
  try {
    return await f();
  } catch (e) {
    throw fromAddon(e);
  }
}

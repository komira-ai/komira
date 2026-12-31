// Session: one engine context (docs/design/typescript_package.md, "Public
// names" and "Behaviour"), and the default session of this JavaScript
// environment. The lazy frames (frame.ts) read and run on a session.
//
// Arguments are checked before the library is called: a wrong type is a
// TypeError and a wrong value of the right type a RangeError. The addon runs
// each session's library calls in order on a native thread of the session's
// own, so the event loop never waits on the engine.

import path from "node:path";
import { fileURLToPath } from "node:url";

import { KomiraError } from "./errors.ts";
import { call, load, type Handle, type Native } from "./native.ts";
import { optionsOf } from "./options.ts";

/**
 * The options of a session, passed to `komira_ctx_new_with_options` as
 * arguments (never read from the environment) and fixed for the life of the
 * session. An option left out, or undefined, takes the engine's default.
 */
export interface SessionOptions {
  /** The engine's worker threads, a positive integer. */
  readonly threads?: number | undefined;
  /**
   * The bytes the operators of one query may hold in total, a positive
   * integer. A query that needs more is refused at the execute step with the
   * code `MEMORY_BUDGET_EXCEEDED`.
   */
  readonly memoryLimit?: number | undefined;
}

/** A positive integer option that may be left out (undefined). */
function positiveInteger(name: string, value: unknown): number | undefined {
  if (value === undefined) {
    return undefined;
  }
  if (typeof value !== "number") {
    throw new TypeError(`${name} must be a number`);
  }
  if (!Number.isSafeInteger(value) || value < 1) {
    throw new RangeError(`${name} must be a positive integer, not ${value}`);
  }
  return value;
}

/**
 * The absolute path of a file argument, as Node's `fs` resolves it: a
 * relative path against the working directory when the call is made, and `~`
 * not expanded. A URL must be a `file:` URL of this host.
 */
export function filePath(value: unknown): string {
  let p: string;
  if (typeof value === "string") {
    p = value;
  } else if (value instanceof URL) {
    if (value.protocol !== "file:") {
      throw new RangeError(`the path must be a file: URL, not a ${value.protocol} one`);
    }
    try {
      p = fileURLToPath(value);
    } catch (e) {
      throw new RangeError(`the path ${value.href} is not a file of this host: ${(e as Error).message}`);
    }
  } else {
    throw new TypeError("the path must be a string or a file: URL");
  }
  if (p === "") {
    throw new RangeError("the path is empty");
  }
  if (p.includes("\0")) {
    throw new RangeError("the path holds a NUL byte");
  }
  if (!p.isWellFormed()) {
    throw new RangeError("the path holds a lone surrogate, which UTF-8 cannot spell");
  }
  return path.resolve(p);
}

/** What a frame's terminal calls on a session: the addon and the open session's handle. */
export interface SessionCalls {
  readonly native: Native;
  readonly handle: Handle;
}

let callsOf: (session: Session) => SessionCalls;

/**
 * The addon and handle of `session`, for the frames of frame.ts; a
 * KomiraError when the session is closed.
 */
export function sessionCalls(session: Session): SessionCalls {
  return callsOf(session);
}

/** One engine context (`komira_ctx_new`). */
export class Session {
  #native: Native;
  #handle: Handle | null;
  /** The addon's free of the context, once `close` has asked for it. */
  #freed: Promise<void> | undefined;

  static {
    callsOf = (session) => ({ native: session.#native, handle: session.#open() });
  }

  /**
   * A new session. An option of the wrong type or value throws TypeError or
   * RangeError before the library is loaded. Loads libkomira on the first
   * session or call of this environment, so it throws LibraryLoadError when
   * the library cannot be loaded. With an option, it throws KomiraError when
   * the library is older than ABI 1.4, which cannot take options, or when the
   * engine cannot start with them.
   */
  constructor(options?: SessionOptions) {
    const o = optionsOf("the session options", options, ["threads", "memoryLimit"]);
    const threads = positiveInteger("threads", o["threads"]);
    const memoryLimit = positiveInteger("memoryLimit", o["memoryLimit"]);
    this.#native = load();
    const native = this.#native;
    this.#handle = call(() => native.addon.newSession(threads, memoryLimit));
  }

  /** Whether `close` was called. */
  get closed(): boolean {
    return this.#handle === null;
  }

  /**
   * Refuses every later call at once, and frees the session's context once
   * the calls already made have run: never under a running call. Calling it
   * again does nothing.
   */
  close(): void {
    const handle = this.#handle;
    if (handle !== null) {
      this.#handle = null;
      this.#freed = this.#native.addon.freeSession(handle);
    }
  }

  /** The open session's handle, or the refusal of a closed one. */
  #open(): Handle {
    if (this.#handle === null) {
      throw new KomiraError("the session is closed");
    }
    return this.#handle;
  }

  /** `close()`, for `using`. */
  [Symbol.dispose](): void {
    this.close();
  }

  /** `close()`, for `await using`, settled once the context is freed. */
  async [Symbol.asyncDispose](): Promise<void> {
    this.close();
    await this.#freed;
  }
}

// A module is evaluated once per JavaScript environment, so a worker thread
// has its own default session: an addon external cannot cross environments.
let defaultSession: Session | undefined;

/**
 * The session the frames of this environment use when none is given: made with default options at the
 * first call of this environment, and never closed.
 */
export function defaultSessionOf(): Session {
  defaultSession ??= new Session();
  return defaultSession;
}

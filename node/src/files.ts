// File sources: `files(location, options?)`, what Session.addSqlBinding binds and a lazy frame's readers (scan.ts) read
// (docs/design/credentials_and_writes.md, decision 1), as the Python
// package's `komira.files` (python/komira/_sources.py).
//
// A source says where data is and who reads it. Building one does no I/O and
// calls no library. Its bytes are a `komira.plan.v1.WireBoundSource`
// (src/plan_proto/bound_source.proto): the location, the credential's NAME
// and the store's settings, never a value. A secret reaches the library only
// through komira_credential_set, when the session seals the source's
// credential.
//
// `location` is a local path, a glob, or a URL. A string that starts with a
// scheme (`<letters>://`) is a URL and is kept as written; anything else is a
// local path, resolved against the working directory now, as Node's `fs`
// resolves it (`~` is not expanded). A `file:` URL object is a local path,
// and another URL object is its text. Arguments are checked when the source
// is built: a wrong type is a TypeError, and a wrong value a RangeError: an
// empty location or setting, a `urlStyle` other than the two, a credential of
// another store than the location's, and any credential but AMBIENT or any
// setting on a local path, and a user name or password in a location or an
// endpoint (refused without quoting it). What the library does not read yet (ANONYMOUS on
// `s3://`, AMBIENT on any store, an `https://` location) is refused by the
// library when the source is bound, with its named code.

import path from "node:path";
import { fileURLToPath } from "node:url";
import { inspect } from "node:util";

import {
  AMBIENT,
  ANONYMOUS,
  AwsKeys,
  AwsProfile,
  AzureKey,
  AzureSas,
  GcpServiceAccount,
  GcpToken,
  isCredential,
  kindOf,
  type Credential,
} from "./credentials.ts";
import { optionsOf } from "./options.ts";

/** A URL: a scheme, then `://` (RFC 3986's scheme grammar). */
const URL_TEXT = /^([A-Za-z][A-Za-z0-9+.-]*):\/\//;

/** A URL whose authority holds a user name or password (`scheme://user:pass@host`). */
const USERINFO = /^[A-Za-z][A-Za-z0-9+.-]*:\/\/[^/?#]*@/;

/** `urlStyle`: DuckDB's URL_STYLE values, and the `AddressingStyleWire` number each is on the wire. */
const URL_STYLES: Readonly<Record<string, number>> = { vhost: 1, path: 2 };

/** A store's credential kinds, beside AMBIENT and ANONYMOUS (decision 1: a credential must fit its source). */
type Kind = abstract new (...args: never[]) => Credential;

/** The kinds each scheme takes. A scheme not listed is checked by the library alone. */
const FITS: Readonly<Record<string, readonly Kind[]>> = {
  s3: [AwsKeys, AwsProfile],
  s3a: [AwsKeys, AwsProfile],
  gs: [GcpServiceAccount, GcpToken],
  gcs: [GcpServiceAccount, GcpToken],
  az: [AzureKey, AzureSas],
  abfs: [AzureKey, AzureSas],
  abfss: [AzureKey, AzureSas],
};

/** The options of `files`: who reads the location, and how to reach its store. */
export interface FilesOptions {
  /** Who reads it: a credential of the location's store, ANONYMOUS, or AMBIENT (the default). */
  readonly credential?: Credential | undefined;
  /** The store's address when it is not the provider's, as `http://127.0.0.1:9000`. */
  readonly endpoint?: string | undefined;
  /** The S3 region requests are signed for. */
  readonly region?: string | undefined;
  /** `"vhost"` (the bucket in the host name) or `"path"` (the bucket as the first path segment). */
  readonly urlStyle?: "vhost" | "path" | undefined;
}

/** A text that UTF-8 can spell and that holds no NUL byte; the message never quotes it. */
function utf8(what: string, value: string): string {
  if (value.includes("\0")) {
    throw new RangeError(`${what} holds a NUL byte`);
  }
  if (!value.isWellFormed()) {
    throw new RangeError(`${what} holds a lone surrogate, which UTF-8 cannot spell`);
  }
  return value;
}

/** An optional text setting: undefined, or a non-empty string. */
function setting(what: string, value: unknown): string | undefined {
  if (value === undefined) {
    return undefined;
  }
  if (typeof value !== "string") {
    throw new TypeError(`${what} must be a string`);
  }
  if (value === "") {
    throw new RangeError(`${what} is empty`);
  }
  return utf8(what, value);
}

/** The location as the library is given it, and its scheme in lower case, or null for a local path. */
function locationOf(location: unknown): [string, string | null] {
  let text: string;
  if (location instanceof URL) {
    if (location.protocol === "file:") {
      let local: string;
      try {
        local = fileURLToPath(location);
      } catch (e) {
        throw new RangeError(`the location is not a file of this host: ${(e as Error).message}`);
      }
      return [path.resolve(utf8("the location", local)), null];
    }
    text = location.href;
  } else if (typeof location === "string") {
    text = location;
  } else {
    throw new TypeError("the location must be a string or a URL");
  }
  if (text === "") {
    throw new RangeError("the location is empty");
  }
  utf8("the location", text);
  if (USERINFO.test(text)) {
    throw new RangeError("the location holds a user name or password; give a credential instead");
  }
  const scheme = schemeOf(text);
  return scheme === null ? [path.resolve(text), null] : [text, scheme];
}

/** The scheme of the URL `text` in lower case, or null for a local path. */
export function schemeOf(text: string): string | null {
  const url = URL_TEXT.exec(text);
  return url === null ? null : (url[1] as string).toLowerCase();
}

/** The text of `source` when it is a URL, a `file:` URL object being a local path; null for anything else. */
export function urlOf(source: unknown): string | null {
  if (source instanceof URL) {
    return source.protocol === "file:" ? null : source.href;
  }
  return typeof source === "string" && schemeOf(source) !== null ? source : null;
}

/** What a source holds: its location as the library is given it, its scheme (null for a local path), its credential and its bytes. */
export interface SourceParts {
  readonly location: string;
  readonly scheme: string | null;
  readonly credential: Credential;
  readonly wire: Uint8Array;
}

/** Each source `files` made. */
const SOURCES = new WeakMap<object, SourceParts>();

/** Makes a FileSource, whose constructor is private: set by the class's static block. */
let makeSource: (shown: string) => FileSource;

/**
 * Data files at a location, how to reach their store, and the credential that
 * reads them: what `files` makes, and Session.addSqlBinding binds or
 * `scanParquet` reads. It has no
 * own property; its toString() shows a secret of its credential as `<set>`.
 */
export class FileSource {
  readonly #shown: string;

  /** Only `files` makes one. */
  private constructor(shown: string) {
    this.#shown = shown;
  }

  /** The call that made it: `files("s3://lake/t.parquet", { credential: AwsKeys(...), region: "eu-west-1" })`. */
  toString(): string {
    return this.#shown;
  }

  /** `toString()`, for console.log and util.inspect. */
  [inspect.custom](): string {
    return this.#shown;
  }

  static {
    makeSource = (shown) => new FileSource(shown);
  }
}

/**
 * Parquet files at `location`, a source `scanParquet` reads and
 * Session.addSqlBinding binds to a SQL name.
 *
 * `location` is a local path or glob, or the URL of an object store:
 * `s3://bucket/key` (`s3a://` too), `gs://bucket/object` (`gcs://` too), or
 * `az://container/blob` (`abfs://`, `abfss://`). The key may be a glob (`*`,
 * `?`, `[...]`, one `**`), listed when the source is bound. `credential`
 * reads it: AwsKeys or AwsProfile for `s3://`, GcpServiceAccount or GcpToken
 * for `gs://`, AzureKey or AzureSas for Azure, ANONYMOUS for an unsigned
 * read, and AMBIENT, the default, for the process's own identity.
 * `endpoint` is the store's address when it is not the provider's (`http://`
 * reaches an S3 or Azure emulator in plaintext; a `gs://` endpoint is
 * `https://host[:port]`), `region` the S3 region requests are signed for,
 * and `urlStyle` how a bucket is addressed; each left out is the store's own.
 *
 * Throws TypeError for an argument of the wrong type and RangeError for a
 * wrong value, before any library call; no message quotes a credential's
 * value.
 */
export function files(location: string | URL, options?: FilesOptions): FileSource {
  const [where, scheme] = locationOf(location);
  const o = optionsOf("the files options", options, ["credential", "endpoint", "region", "urlStyle"]);
  const given = o["credential"];
  const credential = given === undefined ? AMBIENT : given;
  if (!isCredential(credential)) {
    throw new TypeError("credential must be a komira credential: AwsKeys, AzureKey, ..., AMBIENT or ANONYMOUS");
  }
  const endpoint = setting("endpoint", o["endpoint"]);
  if (endpoint !== undefined && USERINFO.test(endpoint)) {
    throw new RangeError("endpoint holds a user name or password; give a credential instead");
  }
  const region = setting("region", o["region"]);
  const urlStyle = setting("urlStyle", o["urlStyle"]);
  if (urlStyle !== undefined && !Object.hasOwn(URL_STYLES, urlStyle)) {
    throw new RangeError(`urlStyle must be "vhost" or "path", not ${JSON.stringify(urlStyle)}`);
  }
  if (scheme === null) {
    if (credential !== AMBIENT) {
      throw new RangeError(
        `a local path is read under the process's own identity: credential takes only AMBIENT, not ${kindOf(credential)}`,
      );
    }
    if (endpoint !== undefined || region !== undefined || urlStyle !== undefined) {
      throw new RangeError("a local path takes no endpoint, region or urlStyle");
    }
  } else {
    const fits = FITS[scheme];
    if (fits !== undefined && credential !== AMBIENT && credential !== ANONYMOUS && !fits.some((k) => credential instanceof k)) {
      throw new RangeError(`credential is ${kindOf(credential)}, which does not read ${scheme}:// locations`);
    }
  }
  const shown = [JSON.stringify(where), `credential: ${String(credential)}`];
  for (const [name, value] of [["endpoint", endpoint], ["region", region], ["urlStyle", urlStyle]] as const) {
    if (value !== undefined) {
      shown.push(`${name}: ${JSON.stringify(value)}`);
    }
  }
  const source = makeSource(`files(${shown[0]}, { ${shown.slice(1).join(", ")} })`);
  SOURCES.set(source, { location: where, scheme, credential, wire: wire(where, credential.name, endpoint, region, urlStyle) });
  return source;
}

/** What `source` holds, or null when `source` is not one `files` made. */
export function sourceOf(source: unknown): SourceParts | null {
  return typeof source === "object" && source !== null ? (SOURCES.get(source) ?? null) : null;
}

// ---- The protobuf wire (proto3), for the three field kinds the message uses

function varint(n: number): number[] {
  const out: number[] = [];
  while (n > 0x7f) {
    out.push((n & 0x7f) | 0x80);
    n >>>= 7;
  }
  out.push(n);
  return out;
}

/** A length-delimited field: an embedded message, or UTF-8 text. */
function message(field: number, body: readonly number[]): number[] {
  return [...varint((field << 3) | 2), ...varint(body.length), ...body];
}

function text(field: number, value: string): number[] {
  return message(field, [...Buffer.from(value, "utf8")]);
}

/**
 * The `WireBoundSource` bytes of a source: its `files` arm (field 1), with the
 * location (1) and the access (2): the credential's name (1), the endpoint
 * (2), the region (3) and the addressing style (4, a varint). No secret is in
 * them.
 */
function wire(location: string, credential: string, endpoint?: string, region?: string, urlStyle?: string): Uint8Array {
  let access = text(1, credential);
  if (endpoint !== undefined) {
    access = access.concat(text(2, endpoint));
  }
  if (region !== undefined) {
    access = access.concat(text(3, region));
  }
  if (urlStyle !== undefined) {
    access = access.concat(varint(4 << 3), varint(URL_STYLES[urlStyle] as number));
  }
  return Uint8Array.from(message(1, [...text(1, location), ...message(2, access)]));
}

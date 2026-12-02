// Credentials: who reads a source (docs/design/credentials_and_writes.md,
// decision 1), the Python package's kinds with their options in camelCase
// (python/komira/_credentials.py).
//
// A credential is a value the user builds and holds; building one does no I/O
// and calls no library. Every credential has a name, which is what a source's
// bytes carry; its fields are what Session.addSqlBinding hands the addon, which
// copies them into the session's secret store through komira_credential_add,
// _set and _seal on the session's thread (node/README.md, "The calls").
//
// Arguments are checked when the credential is built: a wrong type is a
// TypeError and a wrong value a RangeError. No message quotes a name it
// refuses or any value, since either may be a pasted secret. A credential
// keeps its fields in a module-private WeakMap, so it has no own property: its
// toString() and util.inspect show its kind, its name and the settings that
// are not secret, and each secret as <set>; JSON.stringify and
// structuredClone give an empty object. A secret is a JavaScript string until
// the addon copies it; the package cannot wipe V8's heap and does not claim
// to. The addon zeroes its own copy once the library has it.

import path from "node:path";
import { fileURLToPath } from "node:url";
import { inspect } from "node:util";

import { optionsOf } from "./options.ts";

// The kinds and the fields of ABI 1.2 (src/so/abi/komira.tsv).
const KOMIRA_CRED_AWS_KEYS = 1;
const KOMIRA_CRED_AWS_PROFILE = 2;
const KOMIRA_CRED_GCP_SERVICE_ACCOUNT = 3;
const KOMIRA_CRED_GCP_TOKEN = 4;
const KOMIRA_CRED_AZURE_KEY = 5;
const KOMIRA_CRED_AZURE_SAS = 6;

const KOMIRA_FIELD_KEY_ID = 1;
const KOMIRA_FIELD_SECRET = 2;
const KOMIRA_FIELD_SESSION_TOKEN = 3;
const KOMIRA_FIELD_PROFILE = 4;
const KOMIRA_FIELD_FILE = 5;
const KOMIRA_FIELD_TOKEN = 6;
const KOMIRA_FIELD_ACCOUNT = 7;
const KOMIRA_FIELD_KEY = 8;
const KOMIRA_FIELD_SAS = 9;

/** The longest value a field takes, in UTF-8 bytes: the library's `SecretValue` bound. */
const MAX_VALUE_BYTES = 4096;

/** A name: 1 to 128 ASCII letters, digits, `_`, `.` and `-`. */
const NAME = /^[A-Za-z0-9_.-]{1,128}$/;

/** The built-in names, in any case: AMBIENT and ANONYMOUS are their only spellings. */
const RESERVED = ["ambient", "anonymous"];

/** What the addon is given to seal a credential: its kind, its name, and each set field with its value. */
export interface Definition {
  readonly kind: number;
  readonly name: string;
  readonly fields: readonly (readonly [number, string])[];
}

/** One field of a credential: the option that sets it, its `KOMIRA_FIELD_*`, its value, and whether it is a secret. */
interface Field {
  readonly option: string;
  readonly field: number;
  readonly value: string;
  readonly secret: boolean;
}

/** A field as a kind's constructor lists it: its value is unchecked, and undefined for an optional one leaves it unset. */
type FieldSpec = readonly [option: string, field: number, value: unknown, secret: boolean, optional?: boolean];

/** A defined credential's kind and fields. */
interface Defined {
  readonly kind: number;
  readonly fields: readonly Field[];
}

/** Each defined credential's kind and fields, by the credential: never an own property of it. */
const DEFINED = new WeakMap<object, Defined>();

function checkName(name: unknown): string {
  if (typeof name !== "string") {
    throw new TypeError("a credential name must be a string");
  }
  if (!NAME.test(name)) {
    throw new RangeError("a credential name must be 1 to 128 ASCII letters, digits, '_', '.' or '-'");
  }
  if (RESERVED.includes(name.toLowerCase())) {
    throw new RangeError("the credential names ambient and anonymous are reserved: use AMBIENT or ANONYMOUS");
  }
  return name;
}

/** `value` of the option `option`, checked as the library checks it: a non-empty string of at most MAX_VALUE_BYTES bytes of UTF-8. */
function checkValue(option: string, value: unknown): string {
  if (typeof value !== "string") {
    throw new TypeError(`${option} must be a string`);
  }
  if (value === "") {
    throw new RangeError(`${option} is empty`);
  }
  if (!value.isWellFormed()) {
    throw new RangeError(`${option} holds a lone surrogate, which UTF-8 cannot spell`);
  }
  if (Buffer.byteLength(value, "utf8") > MAX_VALUE_BYTES) {
    throw new RangeError(`${option} is longer than ${MAX_VALUE_BYTES} bytes of UTF-8`);
  }
  return value;
}

/**
 * A credential: who reads a source. Each kind (AwsKeys, AzureKey, ...) is
 * one, as are AMBIENT and ANONYMOUS; only this package makes them. Its
 * `name` is what a source's bytes carry; the session's value of a name is the
 * one sealed last.
 */
export abstract class Credential {
  readonly #name: string;

  /** A credential named `name`, which its kind has checked. */
  protected constructor(name: string) {
    this.#name = name;
  }

  /** The name a source's bytes carry. */
  get name(): string {
    return this.#name;
  }

  /** The kind, the name, and each setting, a secret one shown as `<set>`: `AwsKeys("lake", { keyId: <set>, secret: <set> })`. */
  toString(): string {
    const defined = DEFINED.get(this) as Defined;
    const shown = defined.fields.map((f) => `${f.option}: ${f.secret ? "<set>" : JSON.stringify(f.value)}`);
    return `${this.constructor.name}(${JSON.stringify(this.#name)}, { ${shown.join(", ")} })`;
  }

  /** `toString()`, for console.log and util.inspect. */
  [inspect.custom](): string {
    return this.toString();
  }
}

/** Records the kind and the fields of `credential`; `specs` lists each field of the kind, and an optional field left undefined is not set. */
function define(credential: Credential, kind: number, specs: readonly FieldSpec[]): void {
  const fields: Field[] = [];
  for (const [option, field, value, secret, optional] of specs) {
    if (value !== undefined || optional !== true) {
      fields.push({ option, field, value: checkValue(option, value), secret });
    }
  }
  DEFINED.set(credential, { kind, fields });
}

/** The options of AwsKeys. */
export interface AwsKeysOptions {
  /** The access key id. */
  readonly keyId: string;
  /** The secret access key. */
  readonly secret: string;
  /** The session token of temporary keys. */
  readonly sessionToken?: string | undefined;
}

/** Static AWS keys, for `s3://`: `keyId` and `secret`, and a `sessionToken` for temporary keys. */
export class AwsKeys extends Credential {
  /** Static AWS keys named `name`; throws TypeError or RangeError for a wrong name or option. */
  constructor(name: string, options: AwsKeysOptions) {
    const o = optionsOf("the AwsKeys options", options ?? null, ["keyId", "secret", "sessionToken"]);
    super(checkName(name));
    define(this, KOMIRA_CRED_AWS_KEYS, [
      ["keyId", KOMIRA_FIELD_KEY_ID, o["keyId"], true],
      ["secret", KOMIRA_FIELD_SECRET, o["secret"], true],
      ["sessionToken", KOMIRA_FIELD_SESSION_TOKEN, o["sessionToken"], true, true],
    ]);
  }
}

/** The options of AwsProfile. */
export interface AwsProfileOptions {
  /** The profile of the shared AWS files. */
  readonly profile: string;
}

/**
 * A profile of the shared AWS files, for `s3://`: the library finds them
 * through `AWS_CONFIG_FILE`, `AWS_SHARED_CREDENTIALS_FILE` and `HOME` when a
 * source first needs them, never through `AWS_PROFILE`.
 */
export class AwsProfile extends Credential {
  /** The profile `options.profile` of the shared AWS files, named `name`; throws TypeError or RangeError for a wrong name or option. */
  constructor(name: string, options: AwsProfileOptions) {
    const o = optionsOf("the AwsProfile options", options ?? null, ["profile"]);
    super(checkName(name));
    define(this, KOMIRA_CRED_AWS_PROFILE, [["profile", KOMIRA_FIELD_PROFILE, o["profile"], false]]);
  }
}

/** The options of GcpServiceAccount. */
export interface GcpServiceAccountOptions {
  /** The credentials file: a path, or a `file:` URL. */
  readonly file: string | URL;
}

/**
 * A Google credentials file of the kind `GOOGLE_APPLICATION_CREDENTIALS`
 * names, for `gs://`. A relative path is resolved against the working
 * directory now, as Node's `fs` resolves it (`~` is not expanded), and the
 * file is read when a source first needs it.
 */
export class GcpServiceAccount extends Credential {
  /** The Google credentials file `options.file`, named `name`; throws TypeError or RangeError for a wrong name or option. */
  constructor(name: string, options: GcpServiceAccountOptions) {
    const o = optionsOf("the GcpServiceAccount options", options ?? null, ["file"]);
    const given = o["file"];
    let file: string;
    if (given instanceof URL) {
      if (given.protocol !== "file:") {
        throw new RangeError(`file must be a file: URL, not a ${given.protocol} one`);
      }
      try {
        file = fileURLToPath(given);
      } catch (e) {
        throw new RangeError(`file ${given.href} is not a file of this host: ${(e as Error).message}`);
      }
    } else if (typeof given === "string") {
      file = given;
    } else {
      throw new TypeError("file must be a string or a file: URL");
    }
    if (file !== "") {
      if (file.includes("\0")) {
        throw new RangeError("file holds a NUL byte");
      }
      file = path.resolve(file);
    }
    super(checkName(name));
    define(this, KOMIRA_CRED_GCP_SERVICE_ACCOUNT, [["file", KOMIRA_FIELD_FILE, file, false]]);
  }
}

/** The options of GcpToken. */
export interface GcpTokenOptions {
  /** The OAuth access token. */
  readonly token: string;
}

/** A Google OAuth access token, for `gs://`. */
export class GcpToken extends Credential {
  /** A Google OAuth access token named `name`; throws TypeError or RangeError for a wrong name or option. */
  constructor(name: string, options: GcpTokenOptions) {
    const o = optionsOf("the GcpToken options", options ?? null, ["token"]);
    super(checkName(name));
    define(this, KOMIRA_CRED_GCP_TOKEN, [["token", KOMIRA_FIELD_TOKEN, o["token"], true]]);
  }
}

/** The options of AzureKey. */
export interface AzureKeyOptions {
  /** The storage account. */
  readonly account: string;
  /** Its Shared Key. */
  readonly key: string;
}

/** An Azure storage account and its Shared Key, for `az://`, `abfs://` and `abfss://`. */
export class AzureKey extends Credential {
  /** An Azure account and its Shared Key, named `name`; throws TypeError or RangeError for a wrong name or option. */
  constructor(name: string, options: AzureKeyOptions) {
    const o = optionsOf("the AzureKey options", options ?? null, ["account", "key"]);
    super(checkName(name));
    define(this, KOMIRA_CRED_AZURE_KEY, [
      ["account", KOMIRA_FIELD_ACCOUNT, o["account"], false],
      ["key", KOMIRA_FIELD_KEY, o["key"], true],
    ]);
  }
}

/** The options of AzureSas. */
export interface AzureSasOptions {
  /** The storage account. */
  readonly account: string;
  /** A shared access signature. */
  readonly sas: string;
}

/** An Azure storage account and a shared access signature, for `az://`, `abfs://` and `abfss://`. */
export class AzureSas extends Credential {
  /** An Azure account and a shared access signature, named `name`; throws TypeError or RangeError for a wrong name or option. */
  constructor(name: string, options: AzureSasOptions) {
    const o = optionsOf("the AzureSas options", options ?? null, ["account", "sas"]);
    super(checkName(name));
    define(this, KOMIRA_CRED_AZURE_SAS, [
      ["account", KOMIRA_FIELD_ACCOUNT, o["account"], false],
      ["sas", KOMIRA_FIELD_SAS, o["sas"], true],
    ]);
  }
}

/** A built-in credential: a reserved name and no definition, so nothing is sealed for it. */
class BuiltIn extends Credential {
  readonly #shown: string;

  constructor(name: string, shown: string) {
    super(name);
    this.#shown = shown;
    Object.freeze(this);
  }

  /** The constant's name: `AMBIENT` or `ANONYMOUS`. */
  override toString(): string {
    return this.#shown;
  }
}

/**
 * Whatever identity runs the query: locally, the process's own. The default
 * credential of `files`, and the only one a local path takes.
 */
export const AMBIENT: Credential = new BuiltIn("ambient", "AMBIENT");

/** No credential: requests are not signed. */
export const ANONYMOUS: Credential = new BuiltIn("anonymous", "ANONYMOUS");

/** Whether `value` is a credential this package made: a kind's, AMBIENT or ANONYMOUS. */
export function isCredential(value: unknown): value is Credential {
  return (typeof value === "object" && value !== null && DEFINED.has(value)) || value === AMBIENT || value === ANONYMOUS;
}

/** What the addon is given to seal `credential`, or null for AMBIENT and ANONYMOUS, which need no definition. */
export function definitionOf(credential: Credential): Definition | null {
  const defined = DEFINED.get(credential);
  if (defined === undefined) {
    return null;
  }
  return { kind: defined.kind, name: credential.name, fields: defined.fields.map((f) => [f.field, f.value] as const) };
}

/** The name of a credential's kind as a message gives it: `AwsKeys`, or `AMBIENT`. */
export function kindOf(credential: Credential): string {
  return DEFINED.has(credential) ? credential.constructor.name : credential.toString();
}

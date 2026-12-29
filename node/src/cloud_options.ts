// nodejs-polars' `cloudOptions` as a `files` source (files.ts): the options
// of an object store by the names nodejs-polars takes them under, those of
// Rust's `object_store` configuration keys, in any case.
//
// Only what is given is read: no environment variable, no profile and no
// metadata service. Options with no credential among them are AMBIENT, and
// `*_skip_signature` is ANONYMOUS; what the library does not read yet of
// either it refuses by name when the frame is collected. An option komira
// has no setting for is refused by name here. No message quotes a value.
// Between options that say two things the rules are `object_store`'s:
// `*_skip_signature` leaves out any credential, an account key is used before
// a shared access signature, and `aws_region` before `aws_default_region`.
//
// A credential sealed on a session has a name. The one made here is derived
// from the credential's own values under a key of this process, so equal
// options are one credential (a session reads a bucket under one), other
// values never replace it, and the name tells nothing of the values.

import { createHmac, randomBytes } from "node:crypto";

import { AMBIENT, ANONYMOUS, AwsKeys, AzureKey, AzureSas, GcpServiceAccount, type Credential } from "./credentials.ts";
import { UnsupportedOperation } from "./errors.ts";
import { files, schemeOf, type FileSource, type FilesOptions } from "./files.ts";

/** Each setting of a store and the option names that give it. */
type Names = Readonly<Record<string, readonly string[]>>;

const AWS: Names = {
  keyId: ["aws_access_key_id", "access_key_id"],
  secret: ["aws_secret_access_key", "secret_access_key"],
  sessionToken: ["aws_session_token", "aws_token", "session_token", "token"],
  region: ["aws_region", "region"],
  defaultRegion: ["aws_default_region", "default_region"],
  endpoint: ["aws_endpoint_url", "aws_endpoint", "endpoint_url", "endpoint"],
  vhost: ["aws_virtual_hosted_style_request", "virtual_hosted_style_request"],
  skipSignature: ["aws_skip_signature", "skip_signature"],
};

const AZURE: Names = {
  account: ["azure_storage_account_name", "account_name"],
  key: [
    "azure_storage_account_key",
    "azure_storage_access_key",
    "azure_storage_master_key",
    "account_key",
    "access_key",
    "master_key",
  ],
  sas: ["azure_storage_sas_token", "azure_storage_sas_key", "sas_token", "sas_key"],
  endpoint: ["azure_storage_endpoint", "azure_endpoint", "endpoint"],
  skipSignature: ["azure_skip_signature", "skip_signature"],
};

const GOOGLE: Names = {
  file: ["google_service_account", "google_service_account_path", "service_account", "service_account_path"],
  skipSignature: ["google_skip_signature", "skip_signature"],
};

/** The settings of the store each scheme names. */
const STORES: Readonly<Record<string, Names>> = {
  s3: AWS,
  s3a: AWS,
  az: AZURE,
  abfs: AZURE,
  abfss: AZURE,
  gs: GOOGLE,
  gcs: GOOGLE,
};

const TRUE = ["1", "true", "on", "yes", "y"];
const FALSE = ["0", "false", "off", "no", "n"];

/** The options given, by the setting each names, with the name it was given under. */
class Given {
  readonly #values = new Map<string, readonly [name: string, value: string]>();

  constructor(scheme: string, names: Names, options: Readonly<Record<string, unknown>>) {
    for (const [name, value] of Object.entries(options)) {
      if (value === undefined) {
        continue;
      }
      const setting = Object.keys(names).find((s) => (names[s] as readonly string[]).includes(name.toLowerCase()));
      if (setting === undefined) {
        const known = Object.values(names).map((n) => n[0]);
        throw new UnsupportedOperation(
          `cloudOptions: the option ${JSON.stringify(name)} is not supported for ${scheme}:// locations; komira reads ${known.join(", ")}`,
        );
      }
      if (typeof value !== "string" && typeof value !== "number" && typeof value !== "boolean") {
        throw new TypeError(`cloudOptions: ${name} must be a string, a number or a boolean`);
      }
      if (value === "") {
        throw new RangeError(`cloudOptions: ${name} is empty`);
      }
      const before = this.#values.get(setting);
      if (before !== undefined) {
        throw new RangeError(`cloudOptions: ${before[0]} and ${name} give one setting twice`);
      }
      this.#values.set(setting, [name, String(value)]);
    }
  }

  text(setting: string): string | undefined {
    return this.#values.get(setting)?.[1];
  }

  /** The value of `setting`, which `other` needs beside it. */
  needed(names: Names, setting: string, other: string): string {
    const value = this.text(setting);
    if (value === undefined) {
      const [beside] = this.#values.get(other) as readonly [string, string];
      throw new RangeError(`cloudOptions: ${beside} is given without ${(names[setting] as readonly string[])[0]}`);
    }
    return value;
  }

  flag(setting: string): boolean | undefined {
    const entry = this.#values.get(setting);
    if (entry === undefined) {
      return undefined;
    }
    const value = entry[1].toLowerCase();
    if (!TRUE.includes(value) && !FALSE.includes(value)) {
      throw new RangeError(`cloudOptions: ${entry[0]} must be true or false`);
    }
    return TRUE.includes(value);
  }
}

const NAMING_KEY = randomBytes(32);

/** The name of the credential of `values`: the same for the same values, and told by none of them. */
function credentialName(...values: readonly (string | undefined)[]): string {
  const digest = createHmac("sha256", NAMING_KEY).update(JSON.stringify(values.map((v) => v ?? null))).digest("hex");
  return `cloud-options-${digest.slice(0, 32)}`;
}

/** The access keys of `given`, or AMBIENT when it holds none. */
function awsCredential(given: Given): Credential {
  const part = ["keyId", "secret", "sessionToken"].find((s) => given.text(s) !== undefined);
  if (part === undefined) {
    return AMBIENT;
  }
  const keyId = given.needed(AWS, "keyId", part);
  const secret = given.needed(AWS, "secret", part);
  const sessionToken = given.text("sessionToken");
  return new AwsKeys(credentialName("aws", keyId, secret, sessionToken), { keyId, secret, sessionToken });
}

/** The account key of `given`, else its shared access signature, or AMBIENT when it holds none. */
function azureCredential(given: Given): Credential {
  const part = ["key", "sas", "account"].find((s) => given.text(s) !== undefined);
  if (part === undefined) {
    return AMBIENT;
  }
  const account = given.needed(AZURE, "account", part);
  const key = given.text("key");
  if (key !== undefined) {
    return new AzureKey(credentialName("azure-key", account, key), { account, key });
  }
  // An account alone names no credential.
  const sas = given.needed(AZURE, "sas", "account");
  return new AzureSas(credentialName("azure-sas", account, sas), { account, sas });
}

function googleCredential(given: Given): Credential {
  const file = given.text("file");
  return file === undefined ? AMBIENT : new GcpServiceAccount(credentialName("google", file), { file });
}

/**
 * The `files` source of the URL `location` under nodejs-polars'
 * `cloudOptions`. A URL of no object store is a source of no credential,
 * which the library refuses by its scheme.
 */
export function cloudFiles(location: string, options: Readonly<Record<string, unknown>>): FileSource {
  const scheme = schemeOf(location) as string;
  const names = Object.hasOwn(STORES, scheme) ? (STORES[scheme] as Names) : undefined;
  if (names === undefined) {
    return files(location);
  }
  const given = new Given(scheme, names, options);
  const signed = names === AWS ? awsCredential : names === AZURE ? azureCredential : googleCredential;
  const credential = given.flag("skipSignature") === true ? ANONYMOUS : signed(given);
  const vhost = given.flag("vhost");
  const settings: FilesOptions = {
    credential,
    endpoint: given.text("endpoint"),
    region: given.text("region") ?? given.text("defaultRegion"),
    urlStyle: vhost === undefined ? undefined : vhost ? "vhost" : "path",
  };
  return files(location, settings);
}

// The package's declarations as a user's TypeScript reads them: the .d.ts
// files :dist compiles from src/, which the main package ships, imported by
// the package's name (node/BUCK, :types_test, checks this file with the pinned
// tsc under strict). The calls a user writes type-check, and each line under
// a `@ts-expect-error` must fail to: a type loosened so that the line
// type-checks makes the directive unused, which tsc reports as an error.

import {
  AMBIENT,
  ANONYMOUS,
  AwsKeys,
  AwsProfile,
  AzureKey,
  AzureSas,
  GcpServiceAccount,
  GcpToken,
  Session,
  files,
  type Credential,
  type FileSource,
  type FilesOptions,
} from "@komira-ai/komira";

const keys = new AwsKeys("lake", { keyId: "AKID", secret: "s" });
export const credentials: Credential[] = [
  keys,
  new AwsKeys("tmp", { keyId: "AKID", secret: "s", sessionToken: "t" }),
  new AwsProfile("p", { profile: "etl" }),
  new GcpServiceAccount("g", { file: "keys/sa.json" }),
  new GcpServiceAccount("u", { file: new URL("file:///keys/sa.json") }),
  new GcpToken("t", { token: "x" }),
  new AzureKey("k", { account: "acct", key: "k" }),
  new AzureSas("s", { account: "acct", sas: "sig=x" }),
  AMBIENT,
  ANONYMOUS,
];
export const name: string = keys.name;
export const shown: string = String(keys);
const options: FilesOptions = { credential: keys, endpoint: "http://127.0.0.1:9000", region: "eu-west-1", urlStyle: "path" };
export const remote: FileSource = files("s3://lake/*.parquet", options);
export const local: FileSource = files(new URL("file:///data/t.parquet"));
export const vhost: FileSource = files("s3://lake/t.parquet", { credential: ANONYMOUS, urlStyle: "vhost" });

export async function bind(s: Session): Promise<void> {
  const bound: Promise<void> = s.addSqlBinding("t", remote);
  await bound;
  // @ts-expect-error: a source is what files() made, not a location.
  await s.addSqlBinding("t", "s3://lake/t.parquet");
  // @ts-expect-error: a source is what files() made, not a credential.
  await s.addSqlBinding("t", keys);
}

// @ts-expect-error: AwsKeys needs its secret.
new AwsKeys("lake", { keyId: "AKID" });
// @ts-expect-error: AwsKeys takes no region.
new AwsKeys("lake", { keyId: "AKID", secret: "s", region: "eu-west-1" });
// @ts-expect-error: a kind needs its options.
new GcpToken("t");
// @ts-expect-error: a value is a string.
new AzureKey("k", { account: "acct", key: 7 });
// @ts-expect-error: a name is a string.
new AzureSas(1, { account: "acct", sas: "sig=x" });
// @ts-expect-error: a GcpServiceAccount file is a path or a URL.
new GcpServiceAccount("g", { file: 7 });
// @ts-expect-error: a credential's name is read-only.
keys.name = "other";
// @ts-expect-error: a plain object with a name is not a credential.
files("s3://lake/t.parquet", { credential: { name: "lake" } });
// @ts-expect-error: a credential's kind is not interchangeable with a string.
files("s3://lake/t.parquet", { credential: "lake" });
// @ts-expect-error: urlStyle is "vhost" or "path".
files("s3://lake/t.parquet", { urlStyle: "virtual" });
// @ts-expect-error: files takes no secret of its own.
files("s3://lake/t.parquet", { secret: "s" });
// @ts-expect-error: a location is a string or a URL.
files(7);
// @ts-expect-error: a FileSource is made by files() only.
export const made: FileSource = { toString: () => "files()" };

// Credentials, `files` sources and Session.addSqlBinding
// (src/credentials.ts, src/files.ts), on the real library from the platform
// package. Every argument the package refuses is refused before any library
// call, with a TypeError or RangeError whose whole message is checked and
// never quotes a value; a credential and a source show each secret as <set>
// and have no own property, so JSON and structuredClone carry none; the
// bytes a source is bound with are the WireBoundSource the Python package
// writes, and hold no secret. On the library: a local Parquet file bound
// with `files` answers as the same file registered; refusals reject with the
// library's status, step, code and class, naming no secret. Object stores
// are read in the installed package's test (install/objectstore.test.ts),
// and by the rank-31 task example, which README.md shows byte for byte.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { pathToFileURL } from "node:url";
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
  type Credential,
} from "../src/credentials.ts";
import { KomiraError, UnsupportedOperation } from "../src/errors.ts";
import { files, sourceOf } from "../src/files.ts";
import { setHost } from "../src/native.ts";
import { Session } from "../src/session.ts";
import { LINUX_X64, ROOT, fixture, refused, rejected, scratch } from "./helpers.ts";

setHost(LINUX_X64);

const PARQUET = fixture("two_columns.parquet");
const SECRET = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY";
const TOKEN = "ya29.a0-komira-test-token";

/** A credential of each kind, and how each shows itself. */
const SHOWN: [Credential, string][] = [
  [new AwsKeys("lake", { keyId: "AKID", secret: SECRET }), 'AwsKeys("lake", { keyId: <set>, secret: <set> })'],
  [
    new AwsKeys("tmp", { keyId: "AKID", secret: SECRET, sessionToken: "tok" }),
    'AwsKeys("tmp", { keyId: <set>, secret: <set>, sessionToken: <set> })',
  ],
  [new AwsKeys("u", { keyId: "AKID", secret: SECRET, sessionToken: undefined }), 'AwsKeys("u", { keyId: <set>, secret: <set> })'],
  [new AwsProfile("p", { profile: "etl" }), 'AwsProfile("p", { profile: "etl" })'],
  [new GcpServiceAccount("g", { file: "/keys/sa.json" }), 'GcpServiceAccount("g", { file: "/keys/sa.json" })'],
  [new GcpToken("t", { token: TOKEN }), 'GcpToken("t", { token: <set> })'],
  [new AzureKey("k", { account: "acct", key: SECRET }), 'AzureKey("k", { account: "acct", key: <set> })'],
  [new AzureSas("s", { account: "acct", sas: "sig=abc" }), 'AzureSas("s", { account: "acct", sas: <set> })'],
  [AMBIENT, "AMBIENT"],
  [ANONYMOUS, "ANONYMOUS"],
];

test("a credential shows its kind, its name and its settings, each secret as <set>, and carries no own property", () => {
  for (const [credential, shown] of SHOWN) {
    assert.equal(String(credential), shown);
    assert.equal(inspect(credential), shown);
    assert.deepEqual(Object.keys(credential), []);
    assert.equal(JSON.stringify(credential), "{}");
    assert.deepEqual(structuredClone(credential), {});
  }
  assert.deepEqual(SHOWN.map(([c]) => c.name), ["lake", "tmp", "u", "p", "g", "t", "k", "s", "ambient", "anonymous"]);
  assert.ok(Object.isFrozen(AMBIENT));
});

test("a credential's name and options are refused by type and by value, naming no value", () => {
  const key = (name: unknown, options: unknown) => () => new AwsKeys(name as string, options as never);
  const long = "x".repeat(4097);
  const cases: [() => unknown, ErrorConstructor, string][] = [
    [key(1, { keyId: "a", secret: "b" }), TypeError, "a credential name must be a string"],
    [key("", { keyId: "a", secret: "b" }), RangeError, "a credential name must be 1 to 128 ASCII letters, digits, '_', '.' or '-'"],
    [key("x".repeat(129), { keyId: "a", secret: "b" }), RangeError, "a credential name must be 1 to 128 ASCII letters, digits, '_', '.' or '-'"],
    [key("my key", { keyId: "a", secret: "b" }), RangeError, "a credential name must be 1 to 128 ASCII letters, digits, '_', '.' or '-'"],
    [key("Ambient", { keyId: "a", secret: "b" }), RangeError, "the credential names ambient and anonymous are reserved: use AMBIENT or ANONYMOUS"],
    [key("anonymous", { keyId: "a", secret: "b" }), RangeError, "the credential names ambient and anonymous are reserved: use AMBIENT or ANONYMOUS"],
    [key("n", undefined), TypeError, "the AwsKeys options must be an object"],
    [key("n", "AKID"), TypeError, "the AwsKeys options must be an object"],
    [key("n", { keyId: "a", secret: "b", region: "r" }), TypeError, 'the AwsKeys options has no option "region"; its options are keyId, secret, sessionToken'],
    [key("n", { secret: SECRET }), TypeError, "keyId must be a string"],
    [key("n", { keyId: "a", secret: 7 }), TypeError, "secret must be a string"],
    [key("n", { keyId: "a", secret: "" }), RangeError, "secret is empty"],
    [key("n", { keyId: "a", secret: "\ud800" }), RangeError, "secret holds a lone surrogate, which UTF-8 cannot spell"],
    [key("n", { keyId: "a", secret: long }), RangeError, "secret is longer than 4096 bytes of UTF-8"],
    [key("n", { keyId: "a", secret: "é".repeat(2049) }), RangeError, "secret is longer than 4096 bytes of UTF-8"],
    [key("n", { keyId: "a", secret: "b", sessionToken: null }), TypeError, "sessionToken must be a string"],
    [() => new AwsProfile("n", undefined as never), TypeError, "the AwsProfile options must be an object"],
    [() => new AwsProfile("n", {} as never), TypeError, "profile must be a string"],
    [() => new AzureKey("n", undefined as never), TypeError, "the AzureKey options must be an object"],
    [() => new AzureSas("n", undefined as never), TypeError, "the AzureSas options must be an object"],
    [() => new GcpServiceAccount("n", undefined as never), TypeError, "the GcpServiceAccount options must be an object"],
    [() => new GcpToken("n", undefined as never), TypeError, "the GcpToken options must be an object"],
    [() => new GcpToken("n", { token: "" }), RangeError, "token is empty"],
    [() => new AzureKey("n", { account: "a" } as never), TypeError, "key must be a string"],
    [() => new AzureSas("n", { sas: "s" } as never), TypeError, "account must be a string"],
    [() => new GcpServiceAccount("n", { file: 7 } as never), TypeError, "file must be a string or a file: URL"],
    [() => new GcpServiceAccount("n", { file: "" }), RangeError, "file is empty"],
    [() => new GcpServiceAccount("n", { file: "a\0b" }), RangeError, "file holds a NUL byte"],
    [() => new GcpServiceAccount("n", { file: new URL("https://example.com/sa.json") }), RangeError, "file must be a file: URL, not a https: one"],
    [
      () => new GcpServiceAccount("n", { file: new URL("file://host/sa.json") }),
      RangeError,
      "file is not a file of this host: File URL host must be \"localhost\" or empty on linux",
    ],
  ];
  for (const [f, cls, message] of cases) {
    assert.equal(refused(f, cls), message);
  }
  // The longest value is 4096 bytes of UTF-8, and is taken.
  assert.equal(new AwsKeys("n", { keyId: "a", secret: "x".repeat(4096) }).name, "n");
  assert.equal(new AwsKeys("a".repeat(128), { keyId: "a", secret: "b" }).name, "a".repeat(128));
});

test("a GcpServiceAccount file is a path resolved now against the working directory, or a file: URL", () => {
  assert.equal(String(new GcpServiceAccount("g", { file: "sa.json" })), `GcpServiceAccount("g", { file: ${JSON.stringify(path.resolve("sa.json"))} })`);
  assert.equal(String(new GcpServiceAccount("g", { file: "~/sa.json" })), `GcpServiceAccount("g", { file: ${JSON.stringify(path.resolve("~/sa.json"))} })`);
  assert.equal(String(new GcpServiceAccount("g", { file: pathToFileURL("/keys/sa.json") })), 'GcpServiceAccount("g", { file: "/keys/sa.json" })');
});

test("files: a URL is kept as written, a local path is resolved now, and the source shows its secrets as <set>", () => {
  const keys = new AwsKeys("lake", { keyId: "AKID", secret: SECRET });
  const cases: [ReturnType<typeof files>, string][] = [
    [
      files("s3://lake/t/*.parquet", { credential: keys, endpoint: "http://127.0.0.1:9000", region: "eu-west-1", urlStyle: "path" }),
      'files("s3://lake/t/*.parquet", { credential: AwsKeys("lake", { keyId: <set>, secret: <set> }), endpoint: "http://127.0.0.1:9000", region: "eu-west-1", urlStyle: "path" })',
    ],
    [files("S3A://lake/t.parquet", { credential: ANONYMOUS, urlStyle: "vhost" }), 'files("S3A://lake/t.parquet", { credential: ANONYMOUS, urlStyle: "vhost" })'],
    [files(new URL("gs://raw/t.parquet"), { credential: new GcpToken("g", { token: TOKEN }) }), 'files("gs://raw/t.parquet", { credential: GcpToken("g", { token: <set> }) })'],
    [files("abfss://box/t.parquet", { credential: new AzureSas("s", { account: "acct", sas: "sig=abc" }) }), 'files("abfss://box/t.parquet", { credential: AzureSas("s", { account: "acct", sas: <set> }) })'],
    // A scheme this package does not map to a store is the library's to check.
    [files("https://example.com/t.parquet", { credential: keys }), 'files("https://example.com/t.parquet", { credential: AwsKeys("lake", { keyId: <set>, secret: <set> }) })'],
    [files("data/t.parquet"), `files(${JSON.stringify(path.resolve("data/t.parquet"))}, { credential: AMBIENT })`],
    [files(pathToFileURL("/data/t.parquet"), {}), 'files("/data/t.parquet", { credential: AMBIENT })'],
    [files("/data/*.parquet", { credential: undefined, region: undefined }), 'files("/data/*.parquet", { credential: AMBIENT })'],
  ];
  for (const [source, shown] of cases) {
    assert.equal(String(source), shown);
    assert.equal(inspect(source), shown);
    assert.deepEqual(Object.keys(source), []);
    assert.equal(JSON.stringify(source), "{}");
  }
});

test("files refuses a wrong location, option, credential or setting by type and by value", () => {
  const keys = new AwsKeys("lake", { keyId: "AKID", secret: SECRET });
  const cases: [() => unknown, ErrorConstructor, string][] = [
    [() => files(7 as never), TypeError, "the location must be a string or a URL"],
    [() => files(""), RangeError, "the location is empty"],
    [() => files("s3://lake/a\0b"), RangeError, "the location holds a NUL byte"],
    [() => files("s3://lake/\udc00"), RangeError, "the location holds a lone surrogate, which UTF-8 cannot spell"],
    [() => files(new URL("file:///data/a%00b")), RangeError, "the location holds a NUL byte"],
    [
      () => files(new URL("file://host/t.parquet")),
      RangeError,
      "the location is not a file of this host: File URL host must be \"localhost\" or empty on linux",
    ],
    [() => files("s3://user:pw@lake/t"), RangeError, "the location holds a user name or password; give a credential instead"],
    [() => files(new URL("s3://user@lake/t")), RangeError, "the location holds a user name or password; give a credential instead"],
    [() => files("s3://lake/t", { endpoint: "http://user:pw@127.0.0.1:9000" }), RangeError, "endpoint holds a user name or password; give a credential instead"],
    [() => files("s3://lake/t", "AMBIENT" as never), TypeError, "the files options must be an object"],
    [() => files("s3://lake/t", { secret: SECRET } as never), TypeError, 'the files options has no option "secret"; its options are credential, endpoint, region, urlStyle'],
    [() => files("s3://lake/t", { credential: { name: "lake" } } as never), TypeError, "credential must be a komira credential: AwsKeys, AzureKey, ..., AMBIENT or ANONYMOUS"],
    [() => files("s3://lake/t", { credential: null } as never), TypeError, "credential must be a komira credential: AwsKeys, AzureKey, ..., AMBIENT or ANONYMOUS"],
    [() => files("s3://lake/t", { endpoint: 9000 } as never), TypeError, "endpoint must be a string"],
    [() => files("s3://lake/t", { region: "" }), RangeError, "region is empty"],
    [() => files("s3://lake/t", { endpoint: "http://example.com\0" }), RangeError, "endpoint holds a NUL byte"],
    [() => files("s3://lake/t", { urlStyle: "virtual" } as never), RangeError, 'urlStyle must be "vhost" or "path", not "virtual"'],
    [() => files("s3://lake/t", { urlStyle: "toString" } as never), RangeError, 'urlStyle must be "vhost" or "path", not "toString"'],
    [() => files("/data/t.parquet", { credential: keys }), RangeError, "a local path is read under the process's own identity: credential takes only AMBIENT, not AwsKeys"],
    [() => files("/data/t.parquet", { credential: ANONYMOUS }), RangeError, "a local path is read under the process's own identity: credential takes only AMBIENT, not ANONYMOUS"],
    [() => files("/data/t.parquet", { region: "eu-west-1" }), RangeError, "a local path takes no endpoint, region or urlStyle"],
    [() => files("/data/t.parquet", { endpoint: "http://example.com" }), RangeError, "a local path takes no endpoint, region or urlStyle"],
    [() => files("/data/t.parquet", { urlStyle: "path" }), RangeError, "a local path takes no endpoint, region or urlStyle"],
    [() => files("s3://lake/t", { credential: new AzureKey("k", { account: "a", key: SECRET }) }), RangeError, "credential is AzureKey, which does not read s3:// locations"],
    [() => files("GS://raw/t", { credential: keys }), RangeError, "credential is AwsKeys, which does not read gs:// locations"],
    [() => files("az://box/t", { credential: new GcpToken("g", { token: TOKEN }) }), RangeError, "credential is GcpToken, which does not read az:// locations"],
  ];
  for (const [f, cls, message] of cases) {
    assert.equal(refused(f, cls), message);
  }
});

test("a source's bytes are its WireBoundSource: the location, the credential's name and the settings, and no secret", () => {
  const keys = new AwsKeys("lake", { keyId: "AKID", secret: SECRET });
  const source = sourceOf(files("s3://b/k", { credential: keys, endpoint: "e", region: "r", urlStyle: "path" }));
  assert.ok(source !== null);
  assert.equal(source.credential, keys);
  // files { location "s3://b/k", access { credential "lake", endpoint "e", region "r", url_style 2 } }
  const access = [0x0a, 4, ...Buffer.from("lake"), 0x12, 1, 0x65, 0x1a, 1, 0x72, 0x20, 2];
  const filesArm = [0x0a, 8, ...Buffer.from("s3://b/k"), 0x12, access.length, ...access];
  assert.deepEqual([...source.wire], [0x0a, filesArm.length, ...filesArm]);
  // A location of 200 bytes takes a two-byte length; AMBIENT is its reserved name.
  const long = "s3://b/" + "k".repeat(193);
  const wire = sourceOf(files(long))?.wire ?? new Uint8Array();
  assert.deepEqual([...wire.subarray(0, 6)], [0x0a, 0xd6, 0x01, 0x0a, 0xc8, 0x01]);
  assert.equal(Buffer.from(wire).subarray(6, 206).toString(), long);
  assert.deepEqual([...wire.subarray(206)], [0x12, 9, 0x0a, 7, ...Buffer.from("ambient")]);
  assert.equal(Buffer.from(sourceOf(files("s3://b/k", { credential: keys }))?.wire ?? []).includes(SECRET), false);
  assert.equal(sourceOf({}), null);
  assert.equal(sourceOf("s3://b/k"), null);
});

test("a local Parquet file bound with files answers as the same file registered, with the same column types", async () => {
  await using s = new Session();
  const parquet = path.join(scratch(), "rows.parquet");
  await s.sql(`COPY (SELECT 7 AS i, 'x' AS s, 1.5 AS d UNION ALL SELECT 8, 'y', 2.5) TO '${parquet}' (FORMAT parquet)`);
  await s.registerParquet("registered", parquet);
  await s.addSqlBinding("bound", files(parquet));
  const want = await (await s.sql("SELECT * FROM registered")).toArrow();
  const got = await (await s.sql("SELECT * FROM bound")).toArrow();
  assert.ok(want.numRows > 0, "the fixture is empty, so it proves nothing");
  assert.deepEqual(got.schema.fields.map((f) => [f.name, String(f.type), f.nullable]), want.schema.fields.map((f) => [f.name, String(f.type), f.nullable]));
  assert.deepEqual(got.toArray().map((r) => r.toJSON()), want.toArray().map((r) => r.toJSON()));
  // A relative path is resolved against the working directory when files is called; a name bound again is replaced.
  const cwd = process.cwd();
  try {
    process.chdir(path.dirname(parquet));
    const relative = files(path.basename(parquet));
    process.chdir(scratch());
    await s.addSqlBinding("bound", relative);
  } finally {
    process.chdir(cwd);
  }
  assert.equal((await (await s.sql("SELECT count(*) AS n FROM bound")).toArrow()).getChild("n")?.get(0), BigInt(want.numRows));
});

test("addSqlBinding refuses a wrong name or source before the library is called, and a closed session", async () => {
  const s = new Session();
  const source = files(PARQUET);
  const cases: [Promise<unknown>, ErrorConstructor, string][] = [
    [s.addSqlBinding(7 as never, source), TypeError, "the table name must be a string"],
    [s.addSqlBinding("", source), RangeError, "the table name is empty"],
    [s.addSqlBinding("a\0b", source), RangeError, "the table name holds a NUL byte"],
    [s.addSqlBinding("t", PARQUET as never), TypeError, "the source must be a source that files() made"],
    [s.addSqlBinding("t", {} as never), TypeError, "the source must be a source that files() made"],
    [s.addSqlBinding("t", null as never), TypeError, "the source must be a source that files() made"],
  ];
  for (const [p, cls, message] of cases) {
    assert.equal(await rejected(p, cls), message);
  }
  s.close();
  assert.equal(await rejected(s.addSqlBinding("t", source), KomiraError), "the session is closed");
});

test("the library's refusals reject with its status, step, code and class, and name no secret", async () => {
  await using s = new Session();
  const token = new GcpToken("gcs-reader", { token: TOKEN });
  // A plaintext endpoint for gs:// is refused before any dial.
  const plain = await s.addSqlBinding("readings", files("gs://lake/r.parquet", { credential: token, endpoint: "http://127.0.0.1:1" })).catch((e: unknown) => e);
  assert.ok(plain instanceof UnsupportedOperation);
  assert.deepEqual([plain.message, plain.status, plain.code, plain.step], [
    "STORAGE_URL_REFUSED: add_sql_binding name=readings: a gs:// endpoint must start with https://: Cloud Storage is read over gRPC on TLS, with no plaintext route",
    -3,
    "STORAGE_URL_REFUSED",
    "bind",
  ]);
  // AMBIENT is not resolved for a store yet.
  const ambient = await s.addSqlBinding("t", files("s3://lake/t.parquet", { region: "eu-west-1" })).catch((e: unknown) => e);
  assert.ok(ambient instanceof KomiraError);
  assert.deepEqual([ambient.constructor, ambient.status, ambient.code, ambient.step], [KomiraError, -3, "CREDENTIALS_NOT_FOUND", "bind"]);
  assert.match(ambient.message, /^CREDENTIALS_NOT_FOUND: add_sql_binding name=t: /);
  // A location no store of the library reads, with a credential sealed first: the credential stays sealed, nothing is bound.
  const keys = new AwsKeys("lake", { keyId: "AKIDEXAMPLE", secret: SECRET });
  const https = await s.addSqlBinding("t", files("https://example.com/t.parquet", { credential: keys })).catch((e: unknown) => e);
  assert.ok(https instanceof UnsupportedOperation);
  assert.deepEqual([https.status, https.code, https.step], [-3, "STORAGE_URL_REFUSED", "bind"]);
  for (const e of [plain, ambient, https]) {
    for (const secret of [SECRET, TOKEN, "AKIDEXAMPLE"]) {
      assert.equal(e.message.includes(secret), false, e.message);
    }
  }
  assert.equal((await rejected(s.sql("SELECT * FROM t"), KomiraError)).startsWith("bind: "), true);
});

test("README.md shows the S3 task example, which the check runs from the installed package, byte for byte", () => {
  const readme = readFileSync(path.join(ROOT, "README.md"), "utf8");
  const example = readFileSync(path.join(ROOT, "docs", "tasks", "31-read-parquet-csv-files-s3", "example.ts"), "utf8");
  assert.ok(example.length > 0 && readme.includes("\n```typescript\n" + example + "```\n"), "README.md's object-store example differs from the task example");
});

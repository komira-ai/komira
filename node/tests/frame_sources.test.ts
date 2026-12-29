// The readers of a lazy frame given a `files` source, or an object store's
// URL with nodejs-polars' `cloudOptions`: the source each URL and options
// name, every refusal by its class and full text at the call, and on the real
// library a local `files` source read as its path is and each URL the library
// refuses, rejecting `collect()` with its KomiraError. No message quotes a
// credential's value. The objects of a store are read by
// install/objectstore.test.ts, over loopback stand-ins.

import assert from "node:assert/strict";
import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";

import { AMBIENT, ANONYMOUS, AwsKeys, AzureKey, AzureSas, GcpServiceAccount, definitionOf } from "../src/credentials.ts";
import { KomiraError, UnsupportedOperation } from "../src/errors.ts";
import { files, sourceOf, type FileSource } from "../src/files.ts";
import { planOf } from "../src/frame.ts";
import { Session, col, concat, scanCsv, scanNdjson, scanParquet, type CloudOptions, type LazyDataFrame } from "../src/index.ts";
import { setHost } from "../src/native.ts";
import { arrowId, encode } from "../src/plan_wire.ts";
import { field } from "../src/plan_tree.ts";
import type { SourceReader } from "../src/scan.ts";
import { LINUX_X64, refused, rejected, scratch, standInReader } from "./helpers.ts";

setHost(LINUX_X64);

const SECRET = "s3cr3t-value-0123";

/** A reader whose bound sources have one column `id`, recording the name and source of each. */
function binding(): SourceReader & { bound: [string, FileSource][] } {
  const bound: [string, FileSource][] = [];
  return {
    ...standInReader([]),
    bound,
    boundSource: (name, source) => {
      bound.push([name, source]);
      const schema = { fields: [field("id", arrowId("int64"), true)] };
      return Promise.resolve(encode("WireParquetSource", { paths: ["t.parquet"], schema, fs_is_local: false, bound_source: name }));
    },
  };
}

/** What `scanParquet(url, { cloudOptions })` binds. */
async function sourceFor(url: string | URL, cloudOptions?: CloudOptions): Promise<NonNullable<ReturnType<typeof sourceOf>>> {
  const reader = binding();
  await planOf(scanParquet(url, { cloudOptions }), reader);
  assert.equal(reader.bound.length, 1);
  return sourceOf((reader.bound[0] as [string, FileSource])[1]) as NonNullable<ReturnType<typeof sourceOf>>;
}

/** The fields of the credential `source` is sealed with, by value. */
const values = (source: { credential: Parameters<typeof definitionOf>[0] }): string[] | undefined =>
  definitionOf(source.credential)?.fields.map(([, v]) => v);

test("a files source and a URL are bound under a name of their own, the same at each collect, which their scan names", async () => {
  const source = files("s3://lake/t.parquet");
  const reader = binding();
  const [a, b] = [scanParquet(source), scanParquet("s3://lake/t.parquet")];
  const first = await planOf(a, reader);
  await planOf(a, reader);
  // Two frames of one source are one read.
  await planOf(concat([a, scanParquet(source).filter(col("id").gt(1))]), reader);
  await planOf(b, reader);
  const names = reader.bound.map(([name]) => name);
  assert.match(names[0] as string, /^#frame-source-[1-9][0-9]*$/);
  assert.deepEqual(names.slice(0, 3), [names[0], names[0], names[0]]);
  assert.equal(names.length, 4);
  assert.notEqual(names[3], names[0]);
  assert.equal(reader.bound[0]?.[1], source);
  assert.ok(first.k === "scan");
  assert.equal((first.source.parquet as { bound_source?: string }).bound_source, names[0]);
});

test("a URL is its files source under AMBIENT, whether text or a URL object", async () => {
  for (const url of ["s3://lake/t.parquet", new URL("s3://lake/t.parquet")]) {
    const source = await sourceFor(url);
    assert.deepEqual([source.location, source.scheme, source.credential], ["s3://lake/t.parquet", "s3", AMBIENT]);
  }
  assert.deepEqual((await sourceFor("s3://lake/t.parquet", {})).wire, (await sourceFor("s3://lake/t.parquet")).wire);
});

test("cloudOptions of S3, under each name and in any case, are its access keys, region, endpoint and url style", async () => {
  const full = await sourceFor("s3://lake/t.parquet", {
    aws_access_key_id: "AKID",
    AWS_SECRET_ACCESS_KEY: SECRET,
    aws_session_token: "tok",
    aws_region: "eu-west-1",
    aws_endpoint_url: "http://127.0.0.1:1",
    aws_virtual_hosted_style_request: "false",
  });
  assert.ok(full.credential instanceof AwsKeys);
  assert.deepEqual(values(full), ["AKID", SECRET, "tok"]);
  const same = files("s3://lake/t.parquet", { credential: full.credential, region: "eu-west-1", endpoint: "http://127.0.0.1:1", urlStyle: "path" });
  assert.deepEqual(full.wire, sourceOf(same)?.wire);
  assert.equal(Buffer.from(full.wire).includes(SECRET), false);
  const short = await sourceFor("s3a://lake/t.parquet", {
    access_key_id: "AKID",
    secret_access_key: SECRET,
    default_region: "eu-west-1",
    virtual_hosted_style_request: true,
    session_token: undefined,
  });
  assert.deepEqual(values(short), ["AKID", SECRET]);
  // The region of its own is used before the default one.
  const regions = await sourceFor("s3://lake/t.parquet", { aws_default_region: "us-east-1", aws_region: "eu-west-1" });
  assert.deepEqual(regions.wire, sourceOf(files("s3://lake/t.parquet", { region: "eu-west-1" }))?.wire);
  const styled = files("s3a://lake/t.parquet", { credential: short.credential, region: "eu-west-1", urlStyle: "vhost" });
  assert.deepEqual(short.wire, sourceOf(styled)?.wire);
});

test("cloudOptions of Azure are an account's key, or its shared access signature, and of Cloud Storage a service account's file", async () => {
  const key = await sourceFor("az://box/t.parquet", { account_name: "acct", account_key: SECRET, azure_storage_endpoint: "http://127.0.0.1:1" });
  assert.ok(key.credential instanceof AzureKey);
  assert.deepEqual(values(key), ["acct", SECRET]);
  const sas = await sourceFor("abfs://box/t.parquet", { azure_storage_account_name: "acct", azure_storage_sas_token: `sig=${SECRET}` });
  assert.ok(sas.credential instanceof AzureSas);
  // An account key is used before a signature given beside it.
  const both = await sourceFor("az://box/t.parquet", { account_name: "acct", sas_token: "sig=x", account_key: SECRET });
  assert.deepEqual([both.credential.constructor, values(both)], [AzureKey, ["acct", SECRET]]);
  const google = await sourceFor("gs://raw/t.parquet", { service_account: "/keys/sa.json" });
  assert.ok(google.credential instanceof GcpServiceAccount);
  for (const url of ["az://box/t.parquet", "gs://raw/t.parquet"]) {
    assert.equal((await sourceFor(url, {})).credential, AMBIENT);
  }
});

test("skip_signature true is ANONYMOUS, whatever else is given, and false is not", async () => {
  assert.equal((await sourceFor("s3://lake/t", { aws_skip_signature: true, aws_access_key_id: "AKID" })).credential, ANONYMOUS);
  assert.equal((await sourceFor("gs://raw/t", { skip_signature: "YES" })).credential, ANONYMOUS);
  assert.equal((await sourceFor("az://box/t", { azure_skip_signature: 0 })).credential, AMBIENT);
});

test("equal credentials have one name and others another, and a name holds no value", async () => {
  const of = async (secret: string, key = "k.parquet"): Promise<string> =>
    (await sourceFor(`s3://lake/${key}`, { aws_access_key_id: "AKID", aws_secret_access_key: secret })).credential.name;
  const name = await of(SECRET);
  assert.match(name, /^cloud-options-[0-9a-f]{32}$/);
  assert.equal(await of(SECRET, "other.parquet"), name);
  assert.notEqual(await of(SECRET + "x"), name);
  assert.equal(name.includes(SECRET) || name.includes("AKID"), false);
});

test("cloudOptions are refused at the call by name, quoting no value", () => {
  const s3 = (cloudOptions: unknown) => () => scanParquet("s3://lake/t", { cloudOptions } as never);
  const az = (cloudOptions: CloudOptions) => () => scanParquet("az://box/t", { cloudOptions });
  const cases: [() => unknown, new (...args: never[]) => Error, string][] = [
    [
      s3({ aws_role_arn: SECRET }),
      UnsupportedOperation,
      'cloudOptions: the option "aws_role_arn" is not supported for s3:// locations; komira reads aws_access_key_id, aws_secret_access_key, ' +
        "aws_session_token, aws_region, aws_default_region, aws_endpoint_url, aws_virtual_hosted_style_request, aws_skip_signature",
    ],
    [s3({ aws_region: [SECRET] }), TypeError, "cloudOptions: aws_region must be a string, a number or a boolean"],
    [s3({ aws_region: "" }), RangeError, "cloudOptions: aws_region is empty"],
    [s3({ region: "a", aws_region: "b" }), RangeError, "cloudOptions: region and aws_region give one setting twice"],
    [s3({ aws_skip_signature: SECRET }), RangeError, "cloudOptions: aws_skip_signature must be true or false"],
    [s3({ access_key_id: "AKID" }), RangeError, "cloudOptions: access_key_id is given without aws_secret_access_key"],
    [s3({ aws_secret_access_key: SECRET }), RangeError, "cloudOptions: aws_secret_access_key is given without aws_access_key_id"],
    [s3({ aws_token: SECRET }), RangeError, "cloudOptions: aws_token is given without aws_access_key_id"],
    [s3("x"), TypeError, "cloudOptions must be an object"],
    [s3(null), TypeError, "cloudOptions must be an object"],
    [s3([]), TypeError, "cloudOptions must be an object"],
    [az({ account_key: SECRET }), RangeError, "cloudOptions: account_key is given without azure_storage_account_name"],
    [az({ account_name: "acct" }), RangeError, "cloudOptions: account_name is given without azure_storage_sas_token"],
    [
      () => scanParquet(files("s3://lake/t"), { cloudOptions: {} }),
      RangeError,
      "scanParquet: cloudOptions is given beside a files source, which names its own credential and settings",
    ],
  ];
  for (const [f, cls, message] of cases) {
    assert.equal(refused(f, cls), message);
  }
});

test("hivePartitioning is refused with a files source and with a URL", () => {
  for (const [source, hive] of [[files("/data/*.parquet"), true], ["s3://lake/t", false]] as const) {
    assert.equal(
      refused(() => scanParquet(source, { hivePartitioning: hive }), UnsupportedOperation),
      `scanParquet(hivePartitioning: ${hive}) with a files source or a URL is not supported: the library reads the Hive columns of ` +
        "a source's files as it binds them; leave hivePartitioning out",
    );
  }
});

test("scanCsv and scanNdjson refuse a files source of a URL at the call, with its code: an object store's as not read yet, any other as refused", () => {
  const readers: [string, string, (source: FileSource) => LazyDataFrame][] = [
    ["scanCsv", "CSV", (source) => scanCsv(source)],
    ["scanNdjson", "JSON", (source) => scanNdjson(source)],
  ];
  const caught = (f: () => unknown): KomiraError => {
    try {
      f();
    } catch (e) {
      assert.equal((e as Error).constructor, UnsupportedOperation);
      return e as KomiraError;
    }
    return assert.fail("nothing was refused");
  };
  for (const [reader, kind, scan] of readers) {
    for (const scheme of ["s3", "gs", "az"]) {
      const e = caught(() => scan(files(`${scheme}://lake/t`)));
      assert.equal(e.code, "BIND_SOURCE_UNSUPPORTED");
      assert.equal(
        e.message,
        `BIND_SOURCE_UNSUPPORTED: ${reader} was given a files source of '${scheme}://', and the engine does not read ${kind} objects ` +
          "from an object store yet: that needs an object-store reader of CSV and JSON objects, which is not built. Parquet objects of " +
          `an object store are read by scanParquet, and a local ${kind} file by a files source of its path`,
      );
    }
    for (const [scheme, missing] of [
      ["https", "an https:// source, with its credential rules, is not built (komira-ai/komira#2345)"],
      ["http", "an http:// source, with its credential rules, is not built (komira-ai/komira#2345)"],
      ["ftp", "no store of this library reads 'ftp://' locations"],
    ]) {
      const e = caught(() => scan(files(`${scheme}://example.com/t`)));
      assert.equal(e.code, "STORAGE_URL_REFUSED");
      assert.equal(
        e.message,
        `STORAGE_URL_REFUSED: ${reader} was given a files source of '${scheme}://', which this library does not read: ${missing}. ` +
          `A local ${kind} file is read by a files source of its path`,
      );
    }
  }
});

/** The ids of a frame's rows, in order. */
async function ids(lf: LazyDataFrame): Promise<number[]> {
  return [...((await (await lf.sort("id").collect()).toArrow()).getChild("id") ?? [])].map(Number);
}

test("on the library, a local files source is read as its path is: a Parquet file, a glob collected twice, a CSV and an NDJSON file", async () => {
  await using s = new Session();
  const dir = scratch();
  const csv = path.join(dir, "t.csv");
  const ndjson = path.join(dir, "t.ndjson");
  writeFileSync(csv, "id,g\n2,b\n1,\n");
  writeFileSync(ndjson, '{"id": 4}\n{"id": 3}\n');
  assert.deepEqual(await ids(scanCsv(files(csv), { session: s })), [1, 2]);
  assert.deepEqual(await ids(scanNdjson(files(ndjson), { session: s })), [3, 4]);
  mkdirSync(path.join(dir, "parts"));
  assert.equal(await scanCsv(csv, { session: s }).select("id").sinkParquet(path.join(dir, "parts", "a.parquet")), 2);
  assert.equal(await scanNdjson(ndjson, { session: s }).select("id").sinkParquet(path.join(dir, "parts", "b.parquet")), 2);
  assert.deepEqual(await ids(scanParquet(files(path.join(dir, "parts", "a.parquet")), { session: s })), [1, 2]);
  const glob = scanParquet(files(path.join(dir, "parts", "*.parquet")), { session: s });
  assert.deepEqual(await ids(glob), [1, 2, 3, 4]);
  // A frame holds no rows: it reads the files there are at each collect.
  assert.equal(await scanCsv(csv, { session: s }).select("id").sinkParquet(path.join(dir, "parts", "c.parquet")), 2);
  assert.deepEqual(await ids(glob), [1, 1, 2, 2, 3, 4]);
});

test("a URL the library does not read rejects collect with STORAGE_URL_REFUSED by its whole text, and the session takes its next call", async () => {
  await using s = new Session();
  const cases: [LazyDataFrame, RegExp][] = [
    [
      scanParquet("https://example.com/t.parquet", { session: s, cloudOptions: { token: SECRET } }),
      /^STORAGE_URL_REFUSED: add_sql_binding name=#frame-source-[0-9]+: no store of this library reads 'https:\/\/' locations; s3:\/\/, gs:\/\/ and az:\/\/ \(abfs:\/\/, abfss:\/\/\) are read$/,
    ],
    [scanCsv("https://example.com/t.csv", { session: s }), /^STORAGE_URL_REFUSED: 'https:\/\/example\.com\/t\.csv' is a URL, and a local file path is read here; .*$/],
    [scanNdjson("s3://lake/t.ndjson", { session: s, cloudOptions: {} }), /^STORAGE_URL_REFUSED: 's3:\/\/lake\/t\.ndjson' is a URL, and a local file path is read here; .*$/],
  ];
  for (const [lf, message] of cases) {
    const e = await lf.collect().then(
      () => assert.fail("nothing was refused"),
      (err: unknown) => err as KomiraError,
    );
    assert.equal(e.constructor, UnsupportedOperation, String(e));
    assert.match(e.message, message);
    assert.deepEqual([e.status, e.code, e.step], [-3, "STORAGE_URL_REFUSED", "bind"]);
  }
  const csv = path.join(scratch(), "t.csv");
  writeFileSync(csv, "id\n1\n");
  assert.deepEqual(await ids(scanCsv(csv, { session: s })), [1]);
});

test("an s3:// URL with no credential rejects collect with CREDENTIALS_NOT_FOUND: no environment is read", async () => {
  await using s = new Session();
  const text = await rejected(scanParquet("s3://lake/t.parquet", { session: s, cloudOptions: { aws_region: "eu-west-1" } }).collect(), KomiraError);
  assert.match(text, /^CREDENTIALS_NOT_FOUND: add_sql_binding name=#frame-source-[0-9]+: /);
});

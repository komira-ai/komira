// Object-store sources read through the installed package, as
// python/tests/test_objectstore_installed.py reads them through the wheel: a
// Node.js caller binds Parquet objects on the loopback stand-ins of S3 and
// Azure Blob (store_fakes.ts: HTTP servers on 127.0.0.1, port 0, in this
// process, each checking every request's SigV4 or Shared Key signature, or
// its SAS) with `files` and Session.addSqlBinding, from @komira-ai/komira as
// npm laid it out (install.test.ts says how). In order:
//
// - S3 with AwsKeys and a region: one object and a glob of two answer every
//   row, with the same column names and types, and an aggregate, exactly as
//   the same bytes read from local files do; every request is signed for the
//   key id, and no request carries a secret;
// - Azure Blob with AzureKey (one blob) and AzureSas (a glob of two): the
//   same; the Shared Key never reaches the store, and a SAS request carries no
//   Authorization header;
// - wrong credentials, each in a new session: a wrong S3 secret
//   (SignatureDoesNotMatch), a wrong access key id (InvalidAccessKeyId), a
//   wrong Shared Key and a SAS with another signature (both
//   AuthenticationFailed) are refused at bind as the store's refusal,
//   `StoreError[PERMISSION_DENIED]`, naming the location and no secret in the
//   message, the stack or the inspected error; the store refused for that one
//   code only; the name stays unbound; and the same credential name sealed
//   again with the right value then reads the local file's rows;
// - the lazy frame's scanParquet of the same objects, by a `files` source and
//   by a URL with nodejs-polars' `cloudOptions`: every row and an aggregate
//   as the local files give them, a frame of two objects and one collected
//   again after another was; each wrong credential rejects `collect()` by its
//   whole text; and an https:// URL is refused with no request made.

import assert from "node:assert/strict";
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { inspect } from "node:util";

import * as komira from "@komira-ai/komira";
import type * as arrow from "apache-arrow";

import { FakeAzure, FakeS3 } from "./store_fakes.ts";

const KEY_ID = "AKIDEXAMPLE";
const SECRET = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY";
const WRONG_SECRET = "not-the-secret-0123456789";
const WRONG_KEY_ID = "AKIDOTHERKEY";
const REGION = "eu-west-1";
const ACCOUNT = "acct";
const AZURE_KEY = "a29taXJhLWZha2UtYXp1cmUta2V5LWJ5dGVz";
const WRONG_AZURE_KEY = "b3RoZXIta29taXJhLWZha2UtYXp1cmUta2V5";
const SAS = "sv=2026-10-01&sr=c&sp=rl&sig=c2lnbmF0dXJl";
const WRONG_SAS = "sv=2026-10-01&sr=c&sp=rl&sig=b3RoZXJzaWc";
const SECRETS = [SECRET, WRONG_SECRET, AZURE_KEY, WRONG_AZURE_KEY, "c2lnbmF0dXJl", "b3RoZXJzaWc"];

/** The eight sales rows (install.test.ts), one object; and two copies of them under parts/, the glob's two objects. */
const SALES = path.join(import.meta.dirname, "fixtures", "sales.parquet");
const BODY = readFileSync(SALES);
const LOCAL = mkdtempSync(path.join(tmpdir(), "komira-objectstore-"));
mkdirSync(path.join(LOCAL, "parts"));
for (const k of [0, 1]) {
  copyFileSync(SALES, path.join(LOCAL, "parts", `part-${k}.parquet`));
}
const PARTS = path.join(LOCAL, "parts", "*.parquet");
after(() => rmSync(LOCAL, { recursive: true, force: true }));

/** What every table is asked: all rows in a fixed order, and an aggregate. */
const QUERIES = [
  (t: string) => `SELECT * FROM ${t} ORDER BY region, amount`,
  (t: string) => `SELECT region, count(*) AS n, sum(amount) AS total FROM ${t} GROUP BY region ORDER BY region`,
];

/** A Table's columns, each its name, its type and whether it is nullable, and its rows. */
function answerOf(table: arrow.Table): { columns: string[]; rows: unknown[][] } {
  const fields = table.schema.fields;
  const values = fields.map((f) => [...(table.getChild(f.name) ?? [])]);
  return {
    columns: fields.map((f) => `${f.name} ${String(f.type)}${f.nullable ? "" : " NOT NULL"}`),
    rows: Array.from({ length: table.numRows }, (_, i) => values.map((c) => c[i])),
  };
}

async function answer(s: komira.Session, query: string): Promise<{ columns: string[]; rows: unknown[][] }> {
  return answerOf(await (await s.sql(query)).toArrow());
}

/** `remote` answers every query as `local`, the same bytes bound from local files, does. */
async function sameAsLocal(s: komira.Session, remote: string, local: komira.FileSource | string): Promise<void> {
  const name = `${remote}_local`;
  if (typeof local === "string") {
    await s.registerParquet(name, local);
  } else {
    await s.addSqlBinding(name, local);
  }
  for (const query of QUERIES) {
    const want = await answer(s, query(name));
    assert.ok(want.rows.length > 0, "the data is empty, so it proves nothing");
    assert.deepEqual(await answer(s, query(remote)), want, query(remote));
  }
}

/** The error `p` rejects with. */
async function rejection(p: Promise<unknown>): Promise<unknown> {
  return p.then(
    () => assert.fail("the call was not refused"),
    (e: unknown) => e,
  );
}

/** A store with the sales object at `<bucket>/sales.parquet` and its two copies under `<bucket>/parts/`, listening. */
async function stocked<T extends FakeS3 | FakeAzure>(fake: T, bucket: string): Promise<T> {
  fake.put(bucket, "sales.parquet", BODY);
  fake.put(bucket, "parts/part-0.parquet", BODY);
  fake.put(bucket, "parts/part-1.parquet", BODY);
  return fake.start();
}

/** No request head the store received holds a secret. */
function noSecretOnTheWire(fake: FakeS3 | FakeAzure): void {
  assert.ok(fake.requests.length > 0, "the store got no request");
  for (const req of fake.requests) {
    for (const secret of SECRETS) {
      assert.equal(req.head.includes(secret), false, req.head);
    }
  }
}

function s3Source(fake: FakeS3, location: string, keyId = KEY_ID, secret = SECRET): komira.FileSource {
  const credential = new komira.AwsKeys("lake-reader", { keyId, secret });
  return komira.files(location, { credential, endpoint: fake.endpoint, region: REGION });
}

function azureKeySource(fake: FakeAzure, location: string, key = AZURE_KEY): komira.FileSource {
  return komira.files(location, { credential: new komira.AzureKey("box-key", { account: ACCOUNT, key }), endpoint: fake.endpoint });
}

function azureSasSource(fake: FakeAzure, location: string, sas = SAS): komira.FileSource {
  return komira.files(location, { credential: new komira.AzureSas("box-sas", { account: ACCOUNT, sas }), endpoint: fake.endpoint });
}

test("S3 with AwsKeys: one object and a glob of two answer as the local files, every request signed and no secret sent", async () => {
  const fake = await stocked(new FakeS3(KEY_ID, SECRET, REGION), "lake");
  const s = new komira.Session();
  try {
    await s.addSqlBinding("sales", s3Source(fake, "s3://lake/sales.parquet"));
    await sameAsLocal(s, "sales", SALES);
    await s.addSqlBinding("parts", s3Source(fake, "s3://lake/parts/*.parquet"));
    await sameAsLocal(s, "parts", komira.files(PARTS));
    assert.deepEqual(fake.refusals, []);
    for (const req of fake.requests) {
      assert.ok((req.headers["authorization"] ?? "").startsWith(`AWS4-HMAC-SHA256 Credential=${KEY_ID}/`), req.head);
    }
    noSecretOnTheWire(fake);
  } finally {
    await s[Symbol.asyncDispose]();
    await fake[Symbol.asyncDispose]();
  }
});

test("Azure with AzureKey and with AzureSas: a blob and a glob of two answer as the local files, and no secret is sent", async () => {
  const keyed = await stocked(new FakeAzure(ACCOUNT, { key: AZURE_KEY }), "box");
  const signed = await stocked(new FakeAzure(ACCOUNT, { sas: SAS }), "box");
  // One session reads a container one way, so each credential has its own session.
  const s = new komira.Session();
  const t = new komira.Session();
  try {
    await s.addSqlBinding("sales", azureKeySource(keyed, "az://box/sales.parquet"));
    await sameAsLocal(s, "sales", SALES);
    assert.deepEqual(keyed.refusals, []);
    noSecretOnTheWire(keyed);
    await t.addSqlBinding("parts", azureSasSource(signed, "az://box/parts/*.parquet"));
    await sameAsLocal(t, "parts", komira.files(PARTS));
    assert.deepEqual(signed.refusals, []);
    // A SAS travels in the query string by design; no header carries it.
    assert.ok(signed.requests.length > 0);
    for (const req of signed.requests) {
      assert.equal(req.headers["authorization"], undefined, req.head);
    }
  } finally {
    await s[Symbol.asyncDispose]();
    await t[Symbol.asyncDispose]();
    await keyed[Symbol.asyncDispose]();
    await signed[Symbol.asyncDispose]();
  }
});

/** A store that refuses `wrong`, the code it refuses it for, and `right`, the same credential name with the right value. */
interface WrongCase {
  readonly what: string;
  readonly location: string;
  readonly store: () => Promise<FakeS3 | FakeAzure>;
  readonly wrong: (fake: never) => komira.FileSource;
  readonly right: (fake: never) => komira.FileSource;
  readonly code: string;
}

const WRONG: WrongCase[] = [
  {
    what: "a wrong S3 secret",
    location: "s3://lake/sales.parquet",
    store: () => stocked(new FakeS3(KEY_ID, SECRET, REGION), "lake"),
    wrong: (fake: FakeS3) => s3Source(fake, "s3://lake/sales.parquet", KEY_ID, WRONG_SECRET),
    right: (fake: FakeS3) => s3Source(fake, "s3://lake/sales.parquet"),
    code: "SignatureDoesNotMatch",
  },
  {
    what: "a wrong access key id",
    location: "s3://lake/sales.parquet",
    store: () => stocked(new FakeS3(KEY_ID, SECRET, REGION), "lake"),
    wrong: (fake: FakeS3) => s3Source(fake, "s3://lake/sales.parquet", WRONG_KEY_ID),
    right: (fake: FakeS3) => s3Source(fake, "s3://lake/sales.parquet"),
    code: "InvalidAccessKeyId",
  },
  {
    what: "a wrong Shared Key",
    location: "az://box/sales.parquet",
    store: () => stocked(new FakeAzure(ACCOUNT, { key: AZURE_KEY }), "box"),
    wrong: (fake: FakeAzure) => azureKeySource(fake, "az://box/sales.parquet", WRONG_AZURE_KEY),
    right: (fake: FakeAzure) => azureKeySource(fake, "az://box/sales.parquet"),
    code: "AuthenticationFailed",
  },
  {
    what: "a SAS of another signature",
    location: "az://box/sales.parquet",
    store: () => stocked(new FakeAzure(ACCOUNT, { sas: SAS }), "box"),
    wrong: (fake: FakeAzure) => azureSasSource(fake, "az://box/sales.parquet", WRONG_SAS),
    right: (fake: FakeAzure) => azureSasSource(fake, "az://box/sales.parquet"),
    code: "AuthenticationFailed",
  },
];

for (const c of WRONG) {
  test(`${c.what} is refused at bind by the store, naming the location and no secret, and binds nothing`, async () => {
    const fake = await c.store();
    const s = new komira.Session();
    try {
      const e = await rejection(s.addSqlBinding("sales", c.wrong(fake as never)));
      assert.ok(e instanceof komira.KomiraError, String(e));
      // The library names a store's refusal by the store's word in its
      // message; the call's code is null, as the Python package reads it.
      assert.equal(e.constructor, komira.KomiraError);
      assert.deepEqual([e.status, e.code, e.step], [-3, null, "bind"], e.message);
      assert.ok(e.message.startsWith("StoreError[PERMISSION_DENIED] "), e.message);
      assert.ok(e.message.includes(c.location), e.message);
      for (const shown of [e.message, String(e.stack), inspect(e)]) {
        for (const secret of SECRETS) {
          assert.equal(shown.includes(secret), false, shown);
        }
      }
      assert.ok(fake.refusals.length > 0);
      assert.deepEqual([...new Set(fake.refusals.map(([code]) => code))], [c.code]);
      const unbound = await rejection(s.sql("SELECT * FROM sales"));
      assert.ok(unbound instanceof komira.KomiraError && unbound.step === "bind", String(unbound));
      const before = fake.refusals.length;
      await s.addSqlBinding("sales", c.right(fake as never));
      await sameAsLocal(s, "sales", SALES);
      assert.equal(fake.refusals.length, before);
    } finally {
      await s[Symbol.asyncDispose]();
      await fake[Symbol.asyncDispose]();
    }
  });
}

// ---- the lazy frame ----------------------------------------------------------------------

const S3_OPTIONS: komira.CloudOptions = { aws_access_key_id: KEY_ID, aws_secret_access_key: SECRET, aws_region: REGION };

/** The rows of `lf` in a fixed order, and its total by region: what each frame is asked. */
async function frameAnswers(lf: komira.LazyDataFrame): Promise<unknown[]> {
  const { col } = komira;
  const frames = [
    lf.sort(["region", "amount"]),
    lf.filter(col("amount").gt(0)).groupBy("region").agg(col("amount").sum().alias("total")).sort("region"),
  ];
  const out = [];
  for (const f of frames) {
    out.push(answerOf(await (await f.collect()).toArrow()));
  }
  return out;
}

/** `remote` answers as `local` does, and not with no rows. */
async function framesEqual(remote: komira.LazyDataFrame, local: komira.LazyDataFrame): Promise<void> {
  const want = await frameAnswers(local);
  assert.ok((want[0] as { rows: unknown[] }).rows.length > 0, "the data is empty, so it proves nothing");
  assert.deepEqual(await frameAnswers(remote), want);
}

test("scanParquet of S3, by a files source and by cloudOptions: an object, a glob and a concat of both answer as the local files", async () => {
  const fake = await stocked(new FakeS3(KEY_ID, SECRET, REGION), "lake");
  const session = new komira.Session();
  // One session reads a bucket under one credential's name, so the two forms have a session each.
  const other = new komira.Session();
  try {
    const one = komira.scanParquet(s3Source(fake, "s3://lake/sales.parquet"), { session });
    const parts = komira.scanParquet(s3Source(fake, "s3://lake/parts/*.parquet"), { session });
    const local = komira.scanParquet(SALES, { session });
    const localParts = komira.scanParquet(PARTS, { session });
    await framesEqual(one, local);
    await framesEqual(parts, localParts);
    await framesEqual(komira.concat([one, parts]), komira.concat([local, localParts]));
    await framesEqual(one, local);
    const cloudOptions = { ...S3_OPTIONS, aws_endpoint_url: fake.endpoint };
    const at = (key: string) => komira.scanParquet(`s3://lake/${key}`, { session: other, cloudOptions });
    await framesEqual(at("sales.parquet"), komira.scanParquet(SALES, { session: other }));
    await framesEqual(at("parts/*.parquet"), komira.scanParquet(PARTS, { session: other }));
    const none = await (await at("sales.parquet").filter(komira.col("amount").lt(-1)).collect()).toArrow();
    const all = await (await komira.scanParquet(SALES, { session: other }).collect()).toArrow();
    assert.deepEqual(answerOf(none), { columns: answerOf(all).columns, rows: [] });
    assert.deepEqual(fake.refusals, []);
    noSecretOnTheWire(fake);
  } finally {
    await session[Symbol.asyncDispose]();
    await other[Symbol.asyncDispose]();
    await fake[Symbol.asyncDispose]();
  }
});

test("scanParquet of Azure by cloudOptions, an account key and a SAS, answers as the local files", async () => {
  const keyed = await stocked(new FakeAzure(ACCOUNT, { key: AZURE_KEY }), "box");
  const signed = await stocked(new FakeAzure(ACCOUNT, { sas: SAS }), "box");
  const cases: [FakeAzure, komira.CloudOptions][] = [
    [keyed, { account_name: ACCOUNT, account_key: AZURE_KEY, endpoint: keyed.endpoint }],
    [signed, { account_name: ACCOUNT, sas_token: SAS, endpoint: signed.endpoint }],
  ];
  try {
    for (const [fake, cloudOptions] of cases) {
      const session = new komira.Session();
      const at = (key: string) => komira.scanParquet(`az://box/${key}`, { session, cloudOptions });
      await framesEqual(at("sales.parquet"), komira.scanParquet(SALES, { session }));
      await framesEqual(at("parts/*.parquet"), komira.scanParquet(PARTS, { session }));
      assert.deepEqual(fake.refusals, []);
      await session[Symbol.asyncDispose]();
    }
    noSecretOnTheWire(keyed);
  } finally {
    await keyed[Symbol.asyncDispose]();
    await signed[Symbol.asyncDispose]();
  }
});

/** The text of each refusal: the store's, naming the object and no secret. */
const REFUSALS: Readonly<Record<string, string>> = {
  "a wrong S3 secret":
    "StoreError[PERMISSION_DENIED] GetObject s3://lake/sales.parquet status=403 s3_code=SignatureDoesNotMatch s3_message=fake",
  "a wrong access key id":
    "StoreError[PERMISSION_DENIED] GetObject s3://lake/sales.parquet status=403 s3_code=InvalidAccessKeyId s3_message=fake",
  "a wrong Shared Key": "StoreError[PERMISSION_DENIED] HEAD az://box/sales.parquet status=403",
  "a SAS of another signature": "StoreError[PERMISSION_DENIED] HEAD az://box/sales.parquet status=403",
};

for (const c of WRONG) {
  test(`scanParquet with ${c.what} rejects collect as the store's refusal, by its whole text, and the right value then reads`, async () => {
    const fake = await c.store();
    const session = new komira.Session();
    try {
      const e = await rejection(komira.scanParquet(c.wrong(fake as never), { session }).collect());
      assert.ok(e instanceof komira.KomiraError, String(e));
      assert.deepEqual([e.constructor, e.status, e.code, e.step], [komira.KomiraError, -3, null, "bind"], e.message);
      assert.equal(e.message, REFUSALS[c.what]);
      assert.deepEqual([...new Set(fake.refusals.map(([code]) => code))], [c.code]);
      await framesEqual(komira.scanParquet(c.right(fake as never), { session }), komira.scanParquet(SALES, { session }));
    } finally {
      await session[Symbol.asyncDispose]();
      await fake[Symbol.asyncDispose]();
    }
  });
}

test("scanParquet of an https:// URL rejects collect with STORAGE_URL_REFUSED by its whole text, and asks nothing of the host", async () => {
  const fake = await stocked(new FakeS3(KEY_ID, SECRET, REGION), "lake");
  const session = new komira.Session();
  try {
    const url = `${fake.endpoint.replace("http://", "https://")}/lake/sales.parquet`;
    const e = await rejection(komira.scanParquet(url, { session }).collect());
    assert.ok(e instanceof komira.UnsupportedOperation, String(e));
    assert.deepEqual([e.status, e.code, e.step], [-3, "STORAGE_URL_REFUSED", "bind"]);
    assert.equal(
      e.message.replace(/#frame-source-[0-9]+/g, "#frame-source-N"),
      "STORAGE_URL_REFUSED: add_sql_binding name=#frame-source-N: no store of this library reads 'https://' locations; " +
        "s3://, gs:// and az:// (abfs://, abfss://) are read",
    );
    assert.deepEqual(fake.requests, []);
  } finally {
    await session[Symbol.asyncDispose]();
    await fake[Symbol.asyncDispose]();
  }
});

# How do I read Parquet or CSV files from S3?

Bind a SQL name to the objects with `s.addSqlBinding(name, files("s3://bucket/key-or-glob", { credential: new AwsKeys(...), region }))` and query the name with `s.sql`; Parquet is read, CSV on S3 is not yet.

<!-- include example.ts -->
```typescript
import { readFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";

import { ANONYMOUS, AwsKeys, KomiraError, Session, files, type Result } from "@komira-ai/komira";

// Prints a result: a line of its column names, then a line per row, the
// values separated by a tab.
async function print(result: Result): Promise<void> {
  const table = await result.toArrow();
  const names = table.schema.fields.map((f) => f.name);
  console.log(names.join("\t"));
  for (const row of table) {
    console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
  }
}

const s = new Session();

// Two small Parquet files, made by COPY over a query of literal rows.
await s.sql("COPY (SELECT 'east' AS region, 120 AS amount UNION ALL SELECT 'east', 45) TO 'east.parquet' (FORMAT parquet)");
await s.sql("COPY (SELECT 'west' AS region, 80 AS amount UNION ALL SELECT 'west', 150) TO 'west.parquet' (FORMAT parquet)");

// A stand-in for S3 on this machine, so the program runs with no account and
// no network: it serves the two files by path, as an S3 emulator does.
// Against real S3, leave it out and drop endpoint below.
const objects = new Map([
  ["/sales/2026/east.parquet", readFileSync("east.parquet")],
  ["/sales/2026/west.parquet", readFileSync("west.parquet")],
]);
const server = createServer((req, res) => {
  const [path = "", query = ""] = (req.url ?? "").split("?");
  const whole = objects.get(path);
  let status = 200;
  let body = whole ?? Buffer.from("<Error><Code>NoSuchKey</Code></Error>");
  const headers: Record<string, string> = { Connection: "close" };
  if (query.includes("list-type=2")) { // ListObjectsV2: every key; the client filters
    const keys = [...objects].map(([k, v]) => `<Contents><Key>${k.slice("/sales/".length)}</Key><Size>${v.length}</Size></Contents>`);
    body = Buffer.from(`<ListBucketResult><IsTruncated>false</IsTruncated>${keys.join("")}</ListBucketResult>`);
  } else if (whole === undefined) {
    status = 404;
  } else {
    headers["ETag"] = `"${whole.length.toString(16)}"`;
    const range = /^bytes=(\d*)-(\d*)$/.exec(req.headers.range ?? ""); // bytes=a-b, bytes=a-, bytes=-n
    if (req.method === "GET" && range !== null) {
      const [, a = "", b = ""] = range;
      const first = a === "" ? Math.max(whole.length - Number(b), 0) : Number(a);
      const last = a === "" || b === "" ? whole.length - 1 : Math.min(Number(b), whole.length - 1);
      [status, body] = [206, whole.subarray(first, last + 1)];
      headers["Content-Range"] = `bytes ${first}-${last}/${whole.length}`;
    }
  }
  res.writeHead(status, { ...headers, "Content-Length": String(body.length) });
  res.end(req.method === "HEAD" ? undefined : body);
});
await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
const endpoint = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;

// The credential: its name is yours to choose; its values come from where you
// keep secrets (these are the stand-in's, which checks none).
const keys = new AwsKeys("sales-reader", { keyId: "AKIDEXAMPLE", secret: "stand-in-secret" });
console.log(String(keys));

// One object, or a glob of objects, under a SQL name.
await s.addSqlBinding("east", files("s3://sales/2026/east.parquet", { credential: keys, region: "eu-west-1", endpoint }));
await s.addSqlBinding("sales", files("s3://sales/2026/*.parquet", { credential: keys, region: "eu-west-1", endpoint }));
await print(await s.sql("SELECT count(*) AS orders, sum(amount) AS total FROM east"));
await print(await s.sql("SELECT region, sum(amount) AS total FROM sales GROUP BY region ORDER BY region"));

// What komira does not read yet is refused by name when you bind it.
try {
  await s.addSqlBinding("events", files("https://example.com/sales/2026.parquet", { credential: ANONYMOUS }));
} catch (e) {
  if (!(e instanceof KomiraError)) throw e;
  console.log(e.name, e.code);
}

s.close();
server.close();
```

Output:

<!-- include expected_output.txt -->
```text
AwsKeys("sales-reader", { keyId: <set>, secret: <set> })
orders	total
2	165
region	total
east	165
west	230
UnsupportedOperation STORAGE_URL_REFUSED
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `files` takes one object (`s3://sales/2026/east.parquet`) or a glob of objects (`*`, `?`, `[...]`, one `**`; not `{a,b}`), which is listed when the source is bound. `s3a://` is the same scheme. The footers are read when the source is bound, so a missing object or a refused credential rejects at `addSqlBinding`, not at the query.
- The credential is a value with a name you choose: `new AwsKeys(name, { keyId, secret, sessionToken? })`. Binding seals its value on the session under that name, and the engine is given only the name, so no secret is in an error message, in `String(keys)` or in what `console.log` shows (`<set>`), and `JSON.stringify(keys)` is `{}`. Binding another source with a credential of the same name replaces the value for every table bound under it. Read the values from where you keep secrets, never from the program text.
- `region` is required for `s3://`: a source without one is refused with `STORAGE_REGION_UNKNOWN`. `endpoint` reaches a store that is not AWS's own (an emulator, as here, or another S3-compatible store; `http://` is plaintext), and is addressed by path; `urlStyle: "vhost"` or `"path"` chooses, as DuckDB's `URL_STYLE` does.
- The program above runs a stand-in for S3 in the same process, so that it needs no account: the engine reads it from a thread of its own while the stand-in answers on Node's event loop. Against real S3, leave the stand-in and `endpoint` out.
- Azure Blob and Google Cloud Storage are read the same way, with `AzureKey` or `AzureSas`, and with `GcpToken`.
- Not read yet, each refused by name when the source is bound: CSV and JSON objects, `https://` locations (`STORAGE_URL_REFUSED`, as the last line shows), the process's own AWS identity (`AMBIENT`, the default credential: `CREDENTIALS_NOT_FOUND`), unsigned reads (`ANONYMOUS`) and `AwsProfile` on `s3://`. A URL written in the SQL text (`FROM 's3://...'`) does not read object stores yet. komira-ai/komira#2337 tracks them.
- `toArrow()` gives an `apache-arrow` `Table`; `String` writes each total as its digits.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)

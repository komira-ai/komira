import { readFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";

import { AwsKeys, KomiraError, col, files, lit, scanCsv, scanParquet, type Result } from "@komira-ai/komira";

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

// Two small Parquet files to serve.
writeFileSync("orders.csv", "region,amount\neast,120\neast,45\nwest,80\nwest,150\n");
const orders = scanCsv("orders.csv");
await orders.filter(col("region").eq(lit("east"))).sinkParquet("east.parquet");
await orders.filter(col("region").eq(lit("west"))).sinkParquet("west.parquet");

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

// One object, or a glob of objects.
const total = col("amount").sum().alias("total");
const east = scanParquet(files("s3://sales/2026/east.parquet", { credential: keys, region: "eu-west-1", endpoint }));
await print(await east.select(col("amount").count().alias("orders"), total).collect());
const sales = scanParquet(files("s3://sales/2026/*.parquet", { credential: keys, region: "eu-west-1", endpoint }));
await print(await sales.groupBy("region").agg(total).sort("region").collect());

// What komira does not read yet is refused by name when you collect it.
try {
  await scanParquet("https://example.com/sales/2026.parquet").collect();
} catch (e) {
  if (!(e instanceof KomiraError)) throw e;
  console.log(e.name, e.code);
}

server.close();

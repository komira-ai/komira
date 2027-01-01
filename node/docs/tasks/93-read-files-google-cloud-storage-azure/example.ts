import { readFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";

import { ANONYMOUS, AzureSas, KomiraError, col, files, scanCsv, scanParquet, type Result } from "@komira-ai/komira";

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
writeFileSync("q1.csv", "product,units\ntea,30\ncake,12\n");
writeFileSync("q2.csv", "product,units\ntea,41\ncake,9\n");
await scanCsv("q1.csv").sinkParquet("q1.parquet");
await scanCsv("q2.csv").sinkParquet("q2.parquet");

// A stand-in for Azure Blob Storage on this machine, so the program runs with
// no account and no network: it serves the blobs by path
// (/<account>/<container>/<blob>), as the Azurite emulator does. Against
// Azure, leave it out and drop endpoint below.
const blobs = new Map([
  ["2026/q1.parquet", readFileSync("q1.parquet")],
  ["2026/q2.parquet", readFileSync("q2.parquet")],
]);
const root = "/salesacct/reports/";
const server = createServer((req, res) => {
  const [path = "", query = ""] = (req.url ?? "").split("?");
  const whole = path.startsWith(root) ? blobs.get(path.slice(root.length)) : undefined;
  let status = 200;
  let body = whole ?? Buffer.from("<Error><Code>BlobNotFound</Code></Error>");
  const headers: Record<string, string> = { Connection: "close" };
  if (query.includes("comp=list")) { // List Blobs: every blob; the client filters
    const names = [...blobs].map(([k, v]) => `<Blob><Name>${k}</Name><Properties><Content-Length>${v.length}</Content-Length></Properties></Blob>`);
    body = Buffer.from(`<EnumerationResults><Blobs>${names.join("")}</Blobs><NextMarker /></EnumerationResults>`);
  } else if (whole === undefined) {
    status = 404;
  } else {
    headers["ETag"] = `"${whole.length.toString(16)}"`;
    headers["x-ms-blob-type"] = "BlockBlob";
    const asked = req.headers["x-ms-range"] ?? req.headers.range;
    const range = /^bytes=(\d*)-(\d*)$/.exec(typeof asked === "string" ? asked : ""); // bytes=a-b or bytes=a-
    if (req.method === "GET" && range !== null) {
      const [, a = "", b = ""] = range;
      const first = Number(a);
      const last = b === "" ? whole.length - 1 : Math.min(Number(b), whole.length - 1);
      [status, body] = [206, whole.subarray(first, last + 1)];
      headers["Content-Range"] = `bytes ${first}-${last}/${whole.length}`;
    }
  }
  res.writeHead(status, { ...headers, "Content-Length": String(body.length) });
  res.end(req.method === "HEAD" ? undefined : body);
});
await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
const endpoint = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;

// A shared access signature for the container (AzureKey takes the account key
// instead). Its name is yours to choose; its value comes from where you keep
// secrets (this one is the stand-in's, which checks none).
const sas = new AzureSas("reports-reader", { account: "salesacct", sas: "sv=2024-08-04&sr=c&sp=rl&sig=stand-in" });
console.log(String(sas));

// A glob of blobs, then one blob.
const reports = scanParquet(files("az://reports/2026/*.parquet", { credential: sas, endpoint }));
await print(await reports.groupBy("product").agg(col("units").sum().alias("units")).sort("product").collect());
const q1 = scanParquet(files("az://reports/2026/q1.parquet", { credential: sas, endpoint }));
await print(await q1.sort("units").collect());

// Google Cloud Storage is read with GcpToken, an OAuth access token; an
// unsigned read of a gs:// location is refused by name when you collect it.
try {
  await scanParquet(files("gs://events/2026/*.parquet", { credential: ANONYMOUS })).collect();
} catch (e) {
  if (!(e instanceof KomiraError)) throw e;
  console.log(e.name, e.code);
}

server.close();

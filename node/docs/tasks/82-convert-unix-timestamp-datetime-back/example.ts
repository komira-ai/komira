import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// The same three instants as Unix seconds and as Unix milliseconds.
writeFileSync(
  "events.csv",
  "unix_s,unix_ms\n" +
    "1788220800,1788220800123\n" +
    "1788224461,1788224461500\n" +
    "1788438896,1788438896007\n",
);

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

// A row gives a timestamp as its milliseconds since the Unix epoch, which
// a Date holds as they are; toISOString writes it in UTC.
function iso(v: unknown): string {
  return new Date(Number(v)).toISOString();
}

const s = new Session();

// To a timestamp: make_timestamp counts microseconds since the Unix epoch,
// make_timestamp_ms milliseconds.
const rows = await (await s.sql(
  "SELECT unix_s, make_timestamp(unix_s * 1000000) AS ts," +
    " unix_ms, make_timestamp_ms(unix_ms) AS ts_ms" +
    " FROM read_csv('events.csv') ORDER BY unix_s",
)).toArrow();
console.log("unix_s\tts\tunix_ms\tts_ms");
for (const row of rows) {
  console.log([String(row["unix_s"]), iso(row["ts"]), String(row["unix_ms"]), iso(row["ts_ms"])].join("\t"));
}

// Back, in the query: the units from the Unix epoch, make_timestamp(0) kept
// in a column, to the timestamp.
await print(await s.sql(
  "SELECT unix_s, date_diff('second', origin, ts) AS back_s," +
    " unix_ms, date_diff('millisecond', origin, ts_ms) AS back_ms" +
    " FROM (SELECT unix_s, unix_ms, make_timestamp(0) AS origin," +
    " make_timestamp(unix_s * 1000000) AS ts, make_timestamp_ms(unix_ms) AS ts_ms" +
    " FROM read_csv('events.csv')) AS e ORDER BY unix_s",
));

// Back, in TypeScript: the number a row gives is the Unix milliseconds,
// and the whole seconds are its thousandths, rounded down.
console.log("ts_ms\tunix_s");
for (const row of rows) {
  const ms = Number(row["ts_ms"]);
  console.log(`${String(ms)}\t${String(Math.floor(ms / 1000))}`);
}

s.close();

import { writeFileSync } from "node:fs";
import { DatabaseSync, type SQLInputValue } from "node:sqlite";

import { Session } from "@komira-ai/komira";

// A log of daily snapshots: the tier each customer was on, as the day's
// export saw it (days are YYYYMMDD integers). A customer who has not changed
// tier appears again with the same tier.
writeFileSync(
  "snapshots.csv",
  "customer,tier,day_key\n" +
    "1,1,20260901\n" +
    "1,1,20260902\n" +
    "1,2,20260903\n" +
    "1,2,20260904\n" +
    "1,3,20260905\n" +
    "2,1,20260901\n" +
    "2,1,20260903\n" +
    "3,2,20260902\n" +
    "3,1,20260904\n",
);

// Each tier a customer was on becomes one row with the day it began and the
// day the next one began (NULL while it is the current one). lag() finds the
// days the tier changed; the WHERE keeps only those, and lead() then reads
// the start of the next kept row.
const HISTORY = `
SELECT customer, tier, day_key AS valid_from,
       lead(day_key) OVER (PARTITION BY customer ORDER BY day_key) AS valid_to
FROM (
    SELECT customer, tier, day_key,
           lag(tier) OVER (PARTITION BY customer ORDER BY day_key) AS prev_tier
    FROM read_csv('snapshots.csv')
) AS s
WHERE prev_tier IS NULL OR prev_tier <> tier
ORDER BY customer, valid_from
`;

// A value of an Arrow row as SQLite binds it: an integer column gives a
// bigint, and a missing value null.
function sqlValue(v: unknown): SQLInputValue {
  return v == null ? null : typeof v === "bigint" || typeof v === "number" ? v : String(v);
}

// Prints what a SQLite query returns: a line of its column names, then a line
// per row, the values separated by a tab.
function show(db: DatabaseSync, sql: string, ...params: SQLInputValue[]): void {
  const rows = db.prepare(sql).all(...params);
  console.log(Object.keys(rows[0] ?? {}).join("\t"));
  for (const row of rows) {
    console.log(Object.values(row).map((v) => (v === null ? "NULL" : String(v))).join("\t"));
  }
}

const s = new Session();
const history = await (await s.sql(HISTORY)).toArrow();
s.close();

// komira hands back Arrow; node:sqlite stores the history table.
const db = new DatabaseSync("history.db");
db.exec("CREATE TABLE tier_history (customer INTEGER, tier INTEGER, valid_from INTEGER, valid_to INTEGER)");
const insert = db.prepare("INSERT INTO tier_history VALUES (?, ?, ?, ?)");
db.exec("BEGIN");
for (const row of history) {
  insert.run(sqlValue(row["customer"]), sqlValue(row["tier"]), sqlValue(row["valid_from"]), sqlValue(row["valid_to"]));
}
db.exec("COMMIT");

show(db, "SELECT * FROM tier_history ORDER BY customer, valid_from");
console.log("current:");
show(db, "SELECT customer, tier FROM tier_history WHERE valid_to IS NULL ORDER BY customer");
const asOf = 20260903;
console.log("as of", asOf);
show(
  db,
  "SELECT customer, tier FROM tier_history WHERE valid_from <= ? AND (valid_to IS NULL OR ? < valid_to) ORDER BY customer",
  asOf,
  asOf,
);
db.close();

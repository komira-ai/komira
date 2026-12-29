import { readFileSync, writeFileSync } from "node:fs";

import { col, lit, scanCsv } from "@komira-ai/komira";

// A small CSV file: an empty cell reads as null.
writeFileSync("sales.csv", "id,region,qty,amount\n1,north,2,25\n2,south,5,\n3,north,3,45\n4,east,1,10\n");

const sales = scanCsv("sales.csv");

// sinkCSV writes the frame's rows to a CSV file and resolves with how many it
// wrote.
const written = await sales
  .filter(col("region").neq(lit("east")))
  .select("id", "region", "amount")
  .sort("id")
  .sinkCSV("out.csv");
console.log(`Count\n${written}`);
process.stdout.write(readFileSync("out.csv", "utf8"));

// Any frame can be written: here the totals of each region.
const totals = await sales
  .groupBy("region")
  .agg(col("qty").sum().alias("qty"))
  .sort("region")
  .sinkCSV("totals.csv");
console.log(`Count\n${totals}`);
process.stdout.write(readFileSync("totals.csv", "utf8"));

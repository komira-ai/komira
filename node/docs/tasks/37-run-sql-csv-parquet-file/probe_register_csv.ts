import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

// Register a CSV file as a table by name, as registerParquet does a Parquet file.
writeFileSync("sales.csv", "id,region,amount\n1,east,120\n");
const s = new Session();
await s.registerCsv("sales", "sales.csv");
await (await s.sql("SELECT count(*) AS n FROM sales")).toArrow();
s.close();

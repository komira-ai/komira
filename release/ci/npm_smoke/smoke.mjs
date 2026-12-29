import { writeFileSync } from "node:fs";
import { scanCsv, version } from "@komira-ai/komira";

writeFileSync("n.csv", "n\n1\n");
const table = await (await scanCsv("n.csv").collect()).toArrow();
const names = table.schema.fields.map((f) => f.name).join(",");
console.log(`${version} ${names} ${table.getChild("n")?.get(0)}`);

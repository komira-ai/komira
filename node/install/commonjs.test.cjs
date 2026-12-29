// @komira-ai/komira required from CommonJS, in the project npm installed it
// into (install.test.ts says how): Node's require() of an ES module, which
// the package's engines floor, Node 22.12, has without a flag, gives a `.cjs`
// file its public names and the engine. Its own process, so this require() is
// the first load of the package and of libkomira.
"use strict";

const assert = require("node:assert/strict");
const path = require("node:path");
const { test } = require("node:test");

const PUBLIC_NAMES = [
  "AMBIENT",
  "ANONYMOUS",
  "AwsKeys",
  "AwsProfile",
  "AzureKey",
  "AzureSas",
  "DataType",
  "Expr",
  "GcpServiceAccount",
  "GcpToken",
  "KomiraError",
  "LazyDataFrame",
  "LazyGroupBy",
  "LibraryLoadError",
  "Result",
  "Session",
  "UnsupportedCpuError",
  "UnsupportedOperation",
  "abiVersion",
  "coalesce",
  "col",
  "concat",
  "concatString",
  "date",
  "files",
  "len",
  "lit",
  "scanCsv",
  "scanNdjson",
  "scanParquet",
  "version",
  "when",
];

test("require() of the package by its name gives its public names, and its frames run", async () => {
  const komira = require("@komira-ai/komira");
  assert.deepEqual(Object.keys(komira).sort(), PUBLIC_NAMES);
  assert.equal(komira.version, require("@komira-ai/komira/package.json").version);
  const frame = komira.scanCsv(path.join(__dirname, "fixtures", "sales.csv")).select(komira.col("amount").max().alias("hi"));
  const table = await (await frame.collect()).toArrow();
  assert.deepEqual([...(table.getChild("hi") ?? [])], [12n]);
});

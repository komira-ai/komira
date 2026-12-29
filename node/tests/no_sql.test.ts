// The package runs frames only: no name of it takes SQL text or binds a table
// for SQL, and the addon resolves no call of the library that does. A query in
// SQL goes to the SQL shell, a separate program.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { test } from "node:test";

import { ADDON_FILE } from "./helpers.ts";

/** The SQL names the package once had, each absent now. */
const MODULE_NAMES = ["registerParquet", "sql"];
const SESSION_METHODS = ["addSqlBinding", "registerCsv", "registerNdjson", "registerParquet", "sql"];

test("the package exports no SQL entry", async () => {
  const km: Record<string, unknown> = await import("../src/index.ts");
  for (const name of MODULE_NAMES) {
    assert.equal(name in km, false, name);
  }
});

test("a Session has no method that takes SQL text or binds a table for it", async () => {
  const { Session } = await import("../src/index.ts");
  const proto = Session.prototype as unknown as Record<string, unknown>;
  for (const name of SESSION_METHODS) {
    assert.equal(name in proto, false, name);
  }
});

test("the addon exports no SQL call", async () => {
  const names = Object.keys(createRequire(import.meta.url)(ADDON_FILE) as object);
  assert.ok(names.includes("planStreamRun"), "the addon was loaded");
  for (const name of ["addSqlBinding", "registerParquet", "sql"]) {
    assert.equal(names.includes(name), false, name);
  }
});

test("the addon resolves no SQL call of the library", () => {
  // A symbol dlsym looks up is named by a string the addon holds. The names
  // are joined here so that no source of the package spells the SQL binding call.
  const addon = readFileSync(ADDON_FILE).toString("latin1");
  assert.ok(addon.includes("komira_bind_source"), "the addon names the call that binds a source");
  for (const name of [["komira", "add", "sql", "binding"].join("_"), "komira_sql"]) {
    assert.equal(addon.includes(name), false, name);
  }
});

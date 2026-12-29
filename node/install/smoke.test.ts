// The npm smoke's program (release/ci/npm_smoke/smoke.mjs), the file
// npm.yml's smoke job runs after a publish in a project installed from the
// registry, run here in the project the offline install test made from this
// build's tarballs (node/BUCK, :install_test): the pinned Node.js runs the same
// bytes the smoke embeds, they import the package by its name from what npm
// laid out, and the output is the line the smoke holds them to.

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";

/** The project npm installed into: this file's directory, where the install test put smoke.mjs too. */
const PROJECT = import.meta.dirname;

/** The version of the package npm installed, as its package.json says. */
const VERSION = (
  JSON.parse(readFileSync(path.join(PROJECT, "node_modules", "@komira-ai", "komira", "package.json"), "utf8")) as {
    version: string;
  }
).version;

test("the smoke's program exits 0 and prints the installed version, the column name and the value of its one-row CSV", () => {
  // The program writes n.csv into its working directory: a fresh one inside
  // the project, so nothing it writes meets another test's files.
  const cwd = mkdtempSync(path.join(PROJECT, "smoke-"));
  const run = spawnSync(process.execPath, [path.join(PROJECT, "smoke.mjs")], { cwd, encoding: "utf8" });
  assert.equal(run.error, undefined);
  assert.equal(run.status, 0, run.stderr);
  assert.equal(run.stdout, `${VERSION} n 1\n`);
});

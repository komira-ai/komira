// What reaches komira_parquet_schema: against a stand-in whose last error is
// the path the C call received (node/BUCK, :fake_echo_schema), the refusal of
// each frame's collect() reads back its own argument. The path is the
// absolute file: a string as given, a file: URL as its path, and a relative
// path resolved against the working directory when the frame is made.

import assert from "node:assert/strict";
import { mkdirSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { pathToFileURL } from "node:url";

import { KomiraError } from "../src/errors.ts";
import { scanParquet, type LazyDataFrame } from "../src/index.ts";
import { loadFrom, setHost } from "../src/native.ts";
import { Session } from "../src/session.ts";
import { ADDON_FILE, LINUX_X64, fake, rejected, scratch } from "./helpers.ts";

setHost(LINUX_X64);
loadFrom(ADDON_FILE, fake("echo_schema"), LINUX_X64);

/** The path the C call received, read from the refusal of the frame's collect(). */
async function received(frame: LazyDataFrame): Promise<string> {
  return rejected(frame.collect(), KomiraError);
}

test("each frame passes its own absolute path", async () => {
  const s = new Session();
  const file = path.join(scratch(), "trips.parquet");
  assert.equal(await received(scanParquet(file, { session: s })), file);
  // A second path on the same session is that call's, not the first's.
  const other = path.join(scratch(), "other.parquet");
  assert.equal(await received(scanParquet(other, { session: s })), other);
  // Paths are passed as written: case, spaces, dots and non-ASCII kept.
  const odd = path.join(scratch(), "Trips 2.é.parquet");
  assert.equal(await received(scanParquet(odd, { session: s })), odd);
  s.close();
});

test("a file: URL is passed as its path, decoded", async () => {
  const s = new Session();
  const file = path.join(scratch(), "a b%.parquet");
  assert.equal(await received(scanParquet(pathToFileURL(file), { session: s })), file);
  assert.equal(await received(scanParquet(new URL("file:///x/a%20b.parquet"), { session: s })), "/x/a b.parquet");
  s.close();
});

test("a relative path is resolved against the working directory when the frame is made", async () => {
  const s = new Session();
  const first = scratch();
  const second = scratch();
  mkdirSync(path.join(second, "sub"));
  const here = process.cwd();
  try {
    process.chdir(first);
    const early = scanParquet("trips.parquet", { session: s });
    process.chdir(path.join(second, "sub"));
    // The frame made in the first directory keeps its path when the working directory changes.
    assert.equal(await received(early), path.join(first, "trips.parquet"));
    assert.equal(await received(scanParquet("trips.parquet", { session: s })), path.join(second, "sub", "trips.parquet"));
    assert.equal(await received(scanParquet("../x/./y.parquet", { session: s })), path.join(second, "x", "y.parquet"));
    // `~` is not expanded: it is a directory name like any other.
    assert.equal(await received(scanParquet("~/y.parquet", { session: s })), path.join(second, "sub", "~", "y.parquet"));
  } finally {
    process.chdir(here);
    s.close();
  }
});

test("a frame given no session passes the same path through the default session", async () => {
  const file = path.join(scratch(), "d.parquet");
  assert.equal(await received(scanParquet(file)), file);
});

/**
 * The TypeScript API reference's builder (reference.mts), on the fixture packages of fixtures/,
 * with the pinned TypeDoc (BUCK, `reference_test`):
 *
 * - the command line: an unknown flag, a flag with no value or given twice, and a missing flag are
 *   refused by name;
 * - a package whose every export, member and property has a doc comment builds: the pages, the
 *   examples link on each, no source link and no generator line, the same bytes on a second build;
 * - an export, a constructor, an accessor or an interface with no doc comment fails the build, each
 *   named, and nothing that has one is;
 * - a `{@link}` that resolves to nothing fails it, and so do an entry point that does not exist and a
 *   tsconfig that does not;
 * - the command: a pass is status 0 with nothing written, a failure status 1 with each warning and
 *   the summary line last (an undocumented package's, a bad link's), a refused command
 *   line status 1 with its reason.
 */

import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readdirSync, readFileSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, relative } from "node:path";
import { test } from "node:test";

import { build, main, parseArgs, Refused, TITLE } from "./reference.mts";

const TSCONFIG = "fixtures/tsconfig.json";

/** The scratch directory every build of these tests writes below: the action's TMPDIR. */
const SCRATCH = mkdtempSync(join(tmpdir(), "reference-"));

function fixture(name: string, out: string): string[] {
  return ["--entry", `fixtures/${name}/index.d.ts`, "--tsconfig", TSCONFIG, "--out", join(SCRATCH, out)];
}

/** {relative path: bytes} of every file below `dir`. */
function tree(dir: string): Map<string, string> {
  const out = new Map<string, string>();
  const walk = (d: string): void => {
    for (const name of readdirSync(d).sort()) {
      const full = join(d, name);
      if (statSync(full).isDirectory()) {
        walk(full);
      } else {
        out.set(relative(dir, full), readFileSync(full, "latin1"));
      }
    }
  };
  walk(dir);
  return out;
}

function refused(argv: string[]): string {
  try {
    parseArgs(argv);
  } catch (e) {
    assert.ok(e instanceof Refused);
    return e.message;
  }
  assert.fail(`${argv.join(" ")} was not refused`);
}

/** A stream that keeps what is written to it. */
function sink(): { text: string; write(t: string): boolean } {
  return {
    text: "",
    write(t: string): boolean {
      this.text += t;
      return true;
    },
  };
}

test("the command line is refused by name", () => {
  assert.equal(refused(["--colour", "x"]), "unknown flag --colour");
  assert.equal(refused(["--entry"]), "flag --entry needs a value");
  assert.equal(refused(["--out", "a", "--out", "b"]), "flag --out given twice");
  assert.equal(refused(["--entry", "e", "--out", "o"]), "--entry, --tsconfig and --out are required");
  assert.equal(refused(["--tsconfig", "t", "--out", "o"]), "--entry, --tsconfig and --out are required");
  assert.equal(refused(["--entry", "e", "--tsconfig", "t"]), "--entry, --tsconfig and --out are required");
  assert.deepEqual(parseArgs(["--out", "o", "--entry", "e", "--tsconfig", "t"]), { entry: "e", tsconfig: "t", out: "o" });
});

test("a documented package builds, every page links the examples, and a second build is the same bytes", async () => {
  assert.deepEqual(await build(parseArgs(fixture("documented", "html_a"))), []);
  const files = tree(join(SCRATCH, "html_a"));
  for (const page of ["index.html", "classes/Frame.html", "functions/make.html", "interfaces/FrameOptions.html", "variables/LIMIT.html"]) {
    assert.ok(files.has(page), [...files.keys()].join(" "));
  }
  assert.ok(!files.has(".nojekyll"), "githubPages is off");
  for (const [path, text] of files) {
    if (!path.endsWith(".html")) {
      continue;
    }
    // From the site's root, so a page in classes/ links the same page as index.html.
    assert.ok(text.includes('href="/examples/"'), `${path} does not link the examples page`);
    assert.ok(text.includes(TITLE), path);
    assert.ok(!text.includes("typedoc.org"), `${path} names the generator`);
  }
  assert.deepEqual(await build(parseArgs(fixture("documented", "html_b"))), []);
  assert.deepEqual(tree(join(SCRATCH, "html_b")), files);
});

test("each declaration with no doc comment fails the build, named", async () => {
  const said = await build(parseArgs(fixture("undocumented", "html_undocumented")));
  const named = said.map((line) => line.split(" ")[0]).sort();
  assert.deepEqual(named, ["Frame.constructor", "Frame.width", "FrameOptions", "silent"], said.join("\n"));
  for (const line of said) {
    assert.match(line, /^\S+ \(\w+\), defined in \S+, does not have any documentation$/);
  }
  assert.ok(!existsSync(join(SCRATCH, "html_undocumented")), "a failed build writes no pages");
});

test("a link that resolves to nothing fails the build", async () => {
  const said = await build(parseArgs(fixture("bad_link", "html_bad_link")));
  assert.deepEqual(said, ['Failed to resolve link to "nowhere" in comment for make']);
});

test("an entry point or a tsconfig that does not exist fails the build", async () => {
  const gone = await build(parseArgs(["--entry", "fixtures/documented/gone.d.ts", "--tsconfig", TSCONFIG, "--out", join(SCRATCH, "html_gone")]));
  assert.equal(gone.at(-1), "TypeDoc converted nothing", gone.join("\n"));
  assert.ok(gone.length >= 2, gone.join("\n"));
  const options = await build(parseArgs(["--entry", "fixtures/documented/index.d.ts", "--tsconfig", "fixtures/gone.json", "--out", join(SCRATCH, "html_gone")]));
  assert.deepEqual(options, ["TypeDoc refused its options"]);
});

test("the command's status and what it writes", async () => {
  const ok = sink();
  assert.equal(await main(fixture("documented", "html_main"), ok), 0);
  assert.equal(ok.text, "");
  const bad = sink();
  assert.equal(await main(fixture("bad_link", "html_main_bad"), bad), 1);
  assert.equal(
    bad.text,
    'Failed to resolve link to "nowhere" in comment for make\n' +
      "reference: TypeDoc gave 1 warning(s) or error(s), and each fails the reference\n",
  );
  const undocumented = sink();
  assert.equal(await main(fixture("undocumented", "html_main_undocumented"), undocumented), 1);
  assert.equal(
    undocumented.text.split("\n").at(-2),
    "reference: TypeDoc gave 4 warning(s) or error(s), and each fails the reference",
  );
  const usage = sink();
  assert.equal(await main(["--entry", "x"], usage), 1);
  assert.equal(usage.text, "reference: --entry, --tsconfig and --out are required\n");
});

// The plan bytes of each frame program (frame_programs.ts) with a golden equal
// its golden, tests/fixtures/frame_plans/<program>.hex, byte for byte. The
// same file holds komira's polars-shaped Python frame to the same program
// (python/tests/test_frame_plan_goldens.py), so a program written in either
// language is the same plan. The source is a stand-in, at a path no test
// opens, so no library is loaded: the trips table's schema as libkomira's
// komira_parquet_schema writes it, or, for a program of its CSV or NDJSON
// copy, a binding of TEXT_COLUMNS of the kind komira_csv_binding and
// komira_json_binding write.

import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";

import { planBytes, type SourceReader } from "../src/frame.ts";
import * as k from "../src/index.ts";
import { field } from "../src/plan_tree.ts";
import { arrowId, decode, encode, type ArrowName, type Message } from "../src/plan_wire.ts";
import { CSV_SEPARATOR, PROGRAMS, TEXT_COLUMNS, TRIPS_COLUMNS } from "./frame_programs.ts";
import { ROOT } from "./helpers.ts";

const GOLDEN = path.join(ROOT, "fixtures", "frame_plans");

/** The trips table's path in every golden; never opened. */
const PATH = "/stand-in/trips.parquet";
/** The paths of its CSV and NDJSON copies; never opened. */
const CSV_PATH = "/stand-in/trips.csv";
const NDJSON_PATH = "/stand-in/trips.ndjson";

/** `SourceVariantTag` and `SourceOrientation` (plan_vocabulary.proto): a CSV binding is of rows, an NDJSON one of columns. */
const VARIANT = { json: 3, csv: 4 } as const;
const LAYOUT = { columnar: 1, row: 2 } as const;

/** A stand-in binding of the file at `path` of the kind `kind`: TEXT_COLUMNS, each nullable. */
function binding(path: string, kind: "csv" | "json", orientation: number): Uint8Array {
  const fields = TEXT_COLUMNS.map(([name, type]) => field(name, arrowId(type as ArrowName), true));
  return encode("WireScanBinding", { kind_name: kind, name: path, schema: { fields }, variant_tag: VARIANT[kind], orientation });
}

/** komira_parquet_schema's answer for PATH: each column nullable, as a Parquet file's optional columns are. */
const READER: SourceReader = {
  parquetSchema: (p) => {
    assert.equal(p, PATH);
    const fields = TRIPS_COLUMNS.map(([name, type]) => field(name, arrowId(type as ArrowName), true));
    return Promise.resolve(encode("WireSchema", { fields }));
  },
  parquetSource: () => assert.fail("a scan of one file reads no many-file source"),
  csvBinding: (p, delimiter, hasHeader) => {
    assert.deepEqual([p, delimiter, hasHeader], [CSV_PATH, CSV_SEPARATOR.charCodeAt(0), true]);
    return Promise.resolve(binding(p, "csv", LAYOUT.row));
  },
  jsonBinding: (p) => {
    assert.equal(p, NDJSON_PATH);
    return Promise.resolve(binding(p, "json", LAYOUT.columnar));
  },
};

const hex = (bytes: Uint8Array): string => Buffer.from(bytes).toString("hex");

/** The plan bytes of the program `name`. */
function bytesOf(name: string): Promise<Uint8Array> {
  const program = PROGRAMS[name];
  assert.ok(program !== undefined, name);
  const trips =
    program.source === "csv"
      ? k.scanCsv(CSV_PATH, { sep: CSV_SEPARATOR })
      : program.source === "ndjson"
        ? k.scanNdjson(NDJSON_PATH)
        : k.scanParquet(PATH);
  return planBytes(program.build(k, trips), READER);
}

const GOLDEN_PROGRAMS = Object.keys(PROGRAMS).filter((name) => PROGRAMS[name]?.golden === true);

test("the golden files are exactly the programs with a golden, one file each", () => {
  const files = readdirSync(GOLDEN).sort();
  assert.deepEqual(files, GOLDEN_PROGRAMS.map((name) => `${name}.hex`).sort());
});

for (const name of GOLDEN_PROGRAMS) {
  test(`${name}: the plan bytes equal the golden`, async () => {
    const want = readFileSync(path.join(GOLDEN, `${name}.hex`), "utf8").trim();
    const got = hex(await bytesOf(name));
    assert.equal(got, want, `the plan of ${name} is ${got}`);
  });
}

test("each golden is a plan envelope of format version 4 that decodes with no field the encoder does not know", () => {
  const unknown = (m: Message): boolean =>
    m.$unknown !== undefined ||
    Object.values(m).some((v) =>
      Array.isArray(v) ? v.some((e) => typeof e === "object" && e !== null && unknown(e as Message)) : typeof v === "object" && v !== null && !(v instanceof Uint8Array) && unknown(v as Message),
    );
  for (const name of GOLDEN_PROGRAMS) {
    const bytes = Buffer.from(readFileSync(path.join(GOLDEN, `${name}.hex`), "utf8").trim(), "hex");
    const envelope = decode("WirePlanEnvelope", bytes);
    assert.equal(envelope.format_version, 4, name);
    assert.equal(unknown(envelope), false, name);
    assert.deepEqual(encode("WirePlanEnvelope", envelope), new Uint8Array(bytes), `${name} re-encodes to its own bytes`);
  }
});

test("the design's example is a filter under a grouped sum, its 0 for no values projected over it, over a scan of the file's columns", async () => {
  const plan = decode("WirePlanEnvelope", await bytesOf("design_example")).plan as Message;
  const aggregate = ((plan.project as Message).child as Message).aggregate as Message;
  const filter = (aggregate.child as Message).filter as Message;
  const scan = (filter.child as Message).scan as Message;
  assert.deepEqual(
    ((plan.output_schema as Message).fields as Message[]).map((f) => [f.name, f.arrow_type_id]),
    [
      ["zone", arrowId("string")],
      ["fare", arrowId("float64")],
    ],
  );
  assert.deepEqual(((scan.source as Message).parquet as Message).paths, [PATH]);
  assert.equal(((filter.predicate as Message).binary_op as Message).op, 15);
});

test("a CSV and an NDJSON copy are scans of their bindings, laid out as each binding declares", async () => {
  for (const [name, path, kind, layout] of [
    ["scan_csv", CSV_PATH, "csv", LAYOUT.row],
    ["scan_ndjson", NDJSON_PATH, "json", LAYOUT.columnar],
  ] as const) {
    const plan = decode("WirePlanEnvelope", await bytesOf(name)).plan as Message;
    const scan = plan.scan as Message;
    assert.deepEqual(scan.source, { binding: decode("WireScanBinding", binding(path, kind, layout)) }, name);
    assert.equal(scan.source_kind, layout, name);
    assert.deepEqual(
      ((plan.output_schema as Message).fields as Message[]).map((f) => f.name),
      TEXT_COLUMNS.map(([n]) => n),
      name,
    );
  }
});

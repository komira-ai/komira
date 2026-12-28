// The plan wire's codec (src/plan_wire.ts): every field it knows is the field
// plan.proto declares, by name, number, type, label and oneof; the engine's
// golden plans whose every field it knows decode and re-encode to protoc's
// bytes; and the encoding rules, the reading of what libkomira writes, and
// every refusal, each with its message.

import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";

import {
  arrowId,
  arrowName,
  decode,
  encode,
  fieldsOf,
  messageNames,
  type Message,
  type MessageName,
} from "../src/plan_wire.ts";
import { ROOT, refused } from "./helpers.ts";

const PROTO_DIR = path.join(ROOT, "fixtures", "plan_proto");
const GOLDEN_DIR = path.join(ROOT, "fixtures", "plan_wire_golden");

const bytes = (...b: number[]): Uint8Array => new Uint8Array(b);
const hex = (b: Uint8Array): string => Buffer.from(b).toString("hex");

// ---- the descriptors against plan.proto -------------------------------------------

/** A field as the proto's text declares it. */
interface ProtoField {
  type: string;
  number: number;
  repeated: boolean;
  oneof: string | null;
}

/** The text of the .proto files, comments removed. */
function protoText(): string {
  return ["plan.proto", "plan_vocabulary.proto"]
    .map((f) => readFileSync(path.join(PROTO_DIR, f), "utf8").replace(/\/\/[^\n]*/g, ""))
    .join("\n");
}

/** The fields of the message `name` in `text`, by field name. */
function protoFields(text: string, name: string): Map<string, ProtoField> {
  const start = new RegExp(`\\bmessage\\s+${name}\\s*\\{`).exec(text);
  assert.ok(start, `plan.proto declares no message ${name}`);
  const out = new Map<string, ProtoField>();
  let depth = 1;
  let oneof: string | null = null;
  let at = start.index + start[0].length;
  const statement = /\s*(?:oneof\s+(\w+)\s*\{|\}|(?:(repeated|optional)\s+)?([\w.]+)\s+(\w+)\s*=\s*(\d+)[^;]*;|reserved[^;]*;|[^;{}]*;)/y;
  while (depth > 0) {
    statement.lastIndex = at;
    const m = statement.exec(text);
    assert.ok(m, `message ${name}: cannot read the text at ${JSON.stringify(text.slice(at, at + 40))}`);
    at = statement.lastIndex;
    if (m[1] !== undefined) {
      oneof = m[1];
      depth += 1;
    } else if (m[0].trim() === "}") {
      depth -= 1;
      oneof = null;
    } else if (m[4] !== undefined) {
      out.set(m[4], { type: m[3] as string, number: Number(m[5]), repeated: m[2] === "repeated", oneof: m[2] === "optional" ? `_${m[4]}` : oneof });
    }
  }
  return out;
}

const SCALARS = new Set(["bool", "double", "int32", "int64", "string", "uint32", "uint64"]);

test("every field the codec knows is plan.proto's field of that name: its number, type, label and oneof", () => {
  const text = protoText();
  const enums = new Set([...text.matchAll(/\benum\s+(\w+)\s*\{/g)].map((m) => m[1]));
  let checked = 0;
  for (const message of messageNames()) {
    const declared = protoFields(text, message);
    for (const spec of fieldsOf(message)) {
      const where = `${message}.${spec.name}`;
      const proto = declared.get(spec.name);
      assert.ok(proto, `${where}: plan.proto declares no such field`);
      assert.equal(spec.number, proto.number, `${where}: the number`);
      assert.equal(spec.repeated, proto.repeated, `${where}: repeated`);
      assert.equal(spec.oneof, proto.oneof, `${where}: the oneof`);
      if (spec.type === "enum") {
        assert.ok(enums.has(proto.type), `${where}: ${proto.type} is no enum of the plan wire`);
      } else if (SCALARS.has(spec.type)) {
        assert.equal(spec.type, proto.type, `${where}: the type`);
      } else {
        assert.equal(spec.type, proto.type, `${where}: the message type`);
      }
      checked += 1;
    }
  }
  assert.ok(checked > 0);
});

test("the check of the descriptors refuses a message plan.proto does not declare", () => {
  refused(() => protoFields("message A { int32 x = 1; }", "WireField"), assert.AssertionError);
  assert.deepEqual(
    [...protoFields("message A { reserved 2; oneof n { B b = 3; } repeated int64 r = 4 [packed = true]; optional string s = 5; }", "A")],
    [
      ["b", { type: "B", number: 3, repeated: false, oneof: "n" }],
      ["r", { type: "int64", number: 4, repeated: true, oneof: null }],
      // An optional field is protoc's oneof of one.
      ["s", { type: "string", number: 5, repeated: false, oneof: "_s" }],
    ],
  );
});

// ---- the engine's goldens ---------------------------------------------------------

/** Whether a decoded message holds a field the codec does not know, at any depth. */
function holdsUnknown(m: Message): boolean {
  if (m.$unknown !== undefined) {
    return true;
  }
  return Object.values(m).some((v) => {
    if (Array.isArray(v)) {
      return v.some((e) => typeof e === "object" && e !== null && holdsUnknown(e as Message));
    }
    return typeof v === "object" && v !== null && holdsUnknown(v as Message);
  });
}

test("each engine golden whose every field the codec knows re-encodes to protoc's bytes; any other keeps its bytes", () => {
  const files = readdirSync(GOLDEN_DIR).filter((f) => f.endsWith(".canonical.hex"));
  let known = 0;
  for (const file of files) {
    const canonical = Buffer.from(readFileSync(path.join(GOLDEN_DIR, file), "utf8").replace(/\s/g, ""), "hex");
    const envelope = decode("WirePlanEnvelope", canonical);
    const again = encode("WirePlanEnvelope", envelope);
    if (!holdsUnknown(envelope)) {
      assert.equal(hex(again), hex(canonical), file);
      known += 1;
    } else {
      // Unknown fields come back after the known ones: the same fields, maybe in another order.
      assert.equal(again.length, canonical.length, file);
    }
  }
  assert.ok(known > 0, "no golden is made only of fields the codec knows");
});

// ---- encoding -------------------------------------------------------------------

test("a scalar holding its default is left out, -0.0 is not, and a oneof member is written when set", () => {
  assert.equal(hex(encode("WireField", { name: "", arrow_type_id: 0, nullable: false, tz: "" })), "");
  assert.equal(hex(encode("WireScalar", { float_val: -0 })), "19" + "0000000000000080");
  assert.equal(hex(encode("WireScalar", { float_val: 0 })), "");
  assert.equal(hex(encode("WireExpr", { col_ref: {} })), "1200");
  assert.equal(hex(encode("WirePlan", { output_schema: {} })), "1200");
});

test("the fields are written in the order of their numbers, whatever the object's order", () => {
  const a = encode("WireField", { nullable: true, name: "x", arrow_type_id: 5 });
  assert.equal(hex(a), "0a0178" + "1005" + hex(encode("WireField", { nullable: true })));
});

test("a negative int32 and int64 are ten bytes of two's complement; an int64 takes a number or a bigint", () => {
  assert.equal(hex(encode("WireScalar", { int_val: -1n })), "10ffffffffffffffffff01");
  assert.equal(hex(encode("WireScalar", { int_val: -1 })), hex(encode("WireScalar", { int_val: -1n })));
  const decoded = decode("WireScalar", encode("WireScalar", { int_val: -(2n ** 63n) }));
  assert.equal(decoded.int_val, -(2n ** 63n));
});

test("repeated numbers and booleans are packed; repeated strings and messages are one record each; an empty list is left out", () => {
  const sort = encode("WireSortNode", { keys: ["a", "b"], descending: [true, false], nulls_first: [] });
  const decoded = decode("WireSortNode", sort);
  assert.deepEqual(decoded, { keys: ["a", "b"], descending: [true, false] });
  const descending = fieldsOf("WireSortNode").find((f) => f.name === "descending");
  assert.ok(descending);
  // The packed record: its tag, a length of 2, then 01 00.
  assert.ok(hex(sort).includes(`${(descending.number * 8 + 2).toString(16).padStart(2, "0")}020100`), hex(sort));
  assert.deepEqual(decode("WireSchema", encode("WireSchema", { fields: [{ name: "a" }, {}] })), { fields: [{ name: "a" }, {}] });
});

test("a message larger than the writer's first buffer is written whole", () => {
  const name = "n".repeat(1000);
  assert.equal(decode("WireField", encode("WireField", { name })).name, name);
});

test("unknown fields decode into $unknown and are written back after the known fields", () => {
  // field 99 varint 7, field 98 fixed32, then name "a".
  const raw = bytes(0x98, 0x06, 0x07, 0x95, 0x06, 1, 2, 3, 4, 0x0a, 0x01, 0x61);
  const m = decode("WireField", raw);
  assert.equal(m.name, "a");
  assert.equal(hex(m.$unknown as Uint8Array), "980607950601020304");
  assert.equal(hex(encode("WireField", m)), "0a0161" + "980607950601020304");
});

test("decoding reads what the engine writes: defaults spelled out, numbers unpacked, a message twice merged, the last oneof member", () => {
  // name "" and nullable false spelled out; arrow_type_id 5.
  assert.deepEqual(decode("WireField", bytes(0x0a, 0x00, 0x10, 0x05)), { arrow_type_id: 5 });
  assert.deepEqual(decode("WireField", bytes(0x10, 0x05, 0x10, 0x00)), {});
  const descending = fieldsOf("WireSortNode").find((f) => f.name === "descending");
  assert.ok(descending);
  const tag = descending.number * 8;
  assert.deepEqual(decode("WireSortNode", bytes(tag, 1, tag, 0)), { descending: [true, false] });
  // output_schema twice: the fields of both.
  const schema = (n: string): number[] => [...encode("WirePlan", { output_schema: { fields: [{ name: n }] } })];
  assert.deepEqual(decode("WirePlan", bytes(...schema("a"), ...schema("b"))), { output_schema: { fields: [{ name: "a" }, { name: "b" }] } });
  // A scan, then a filter: the plan is the filter.
  const scan = [...encode("WirePlan", { scan: {} })];
  const filter = [...encode("WirePlan", { filter: {} })];
  assert.deepEqual(decode("WirePlan", bytes(...scan, ...filter)), { filter: {} });
  // A field of a known number and another wire type is kept as unknown.
  assert.equal(hex(decode("WireField", bytes(0x0d, 1, 2, 3, 4)).$unknown as Uint8Array), "0d01020304");
});

test("decoding gives each number type its JavaScript type", () => {
  const scalar = decode(
    "WireScalar",
    encode("WireScalar", { kind: 1, dtype_code: 9, int_val: -5n, float_val: 2.5, bool_val: true, string_val: "x" }),
  );
  assert.deepEqual(scalar, { kind: 1, dtype_code: 9, int_val: -5n, float_val: 2.5, bool_val: true, string_val: "x" });
  const binding = decode("WireScanBinding", encode("WireScanBinding", { fingerprint: 2n ** 64n - 1n }));
  assert.equal(binding.fingerprint, 2n ** 64n - 1n);
  assert.equal(decode("WireField", encode("WireField", { arrow_type_id: 2 ** 32 - 1 })).arrow_type_id, 2 ** 32 - 1);
});

test("encode refuses a value its field cannot hold, naming the field", () => {
  assert.equal(refused(() => encode("WireField", null as unknown as Message), TypeError), "a WireField must be an object");
  assert.equal(refused(() => encode("WireField", { colour: 1 }), TypeError), 'WireField has no field "colour"');
  assert.equal(refused(() => encode("WireSchema", { fields: {} }), TypeError), "WireSchema.fields must be an array");
  assert.equal(refused(() => encode("WireField", { nullable: 1 }), TypeError), "WireField.nullable must be a boolean");
  assert.equal(refused(() => encode("WireField", { arrow_type_id: 1.5 }), TypeError), "WireField.arrow_type_id must be an integer, not 1.5");
  assert.equal(refused(() => encode("WireField", { arrow_type_id: -1 }), RangeError), "WireField.arrow_type_id is -1, outside uint32");
  assert.equal(refused(() => encode("WireScalar", { int_val: 2n ** 63n }), RangeError), `WireScalar.int_val is ${2n ** 63n}, outside int64`);
  assert.equal(refused(() => encode("WireScalar", { float_val: "1" }), TypeError), "WireScalar.float_val must be a number");
  assert.equal(refused(() => encode("WireField", { name: 1 }), TypeError), "WireField.name must be a string");
  assert.equal(refused(() => encode("WireSortNode", { keys: [1] }), TypeError), "WireSortNode.keys must be a string");
  assert.equal(
    refused(() => encode("WireField", { name: "\ud800" }), RangeError),
    "WireField.name holds a lone surrogate, which UTF-8 cannot spell",
  );
});

test("decode refuses bytes that are no message, and a string that is not UTF-8", () => {
  const cases: [Uint8Array, string][] = [
    [bytes(0x10), "the bytes end inside a varint"],
    [bytes(0x10, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01), "a varint is longer than ten bytes"],
    [bytes(0x0a, 0x05, 0x61), "a field's length runs past the end of its message"],
    [bytes(0x00, 0x00), "WireField holds a field numbered 0"],
    [bytes(0x9b, 0x06), "a field of wire type 3, which the plan wire does not use"],
  ];
  for (const [b, message] of cases) {
    assert.equal(refused(() => decode("WireField", b), RangeError), message);
  }
  refused(() => decode("WireField", bytes(0x0a, 0x01, 0xff)), TypeError);
  // An unknown double and a length-delimited unknown are skipped whole.
  assert.equal(hex(decode("WireField", bytes(0x99, 0x06, 1, 2, 3, 4, 5, 6, 7, 8, 0x9a, 0x06, 0x01, 0x00)).$unknown as Uint8Array), "990601020304050607089a060100");
});

test("the Arrow vocabulary: a name's raw id, an id's name, and an id past it", () => {
  assert.equal(arrowId("null"), 0);
  assert.equal(arrowId("int64"), 5);
  assert.equal(arrowId("string"), 13);
  assert.equal(arrowName(12), "float64");
  assert.equal(arrowName(999), "type 999");
});

test("every message name the codec knows has its fields in the order of their numbers", () => {
  for (const message of messageNames()) {
    const numbers = fieldsOf(message as MessageName).map((f) => f.number);
    assert.deepEqual(numbers, [...numbers].sort((a, b) => a - b), message);
  }
});

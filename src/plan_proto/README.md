# `plan_proto`

## Responsibility

The logical plan IR on the wire: the protobuf schema `komira.plan.v1` and
the Mojo structs generated from it. Four files:

- `plan_vocabulary.proto`: every enumerated tag space a plan or expression
  node can name (`PlanTag`, `ExprTag`, `AggFn`, `JoinType`, `ColSide`, ...).
  Wire number = engine tag + 1 in every space, so wire 0 is always the
  `*_WIRE_UNSPECIFIED` value and a missing tag never decodes as a real node.
  A reader must refuse wire 0 and any value it does not know.
- `plan.proto`: the message layer: what a node is (`WirePlan`, `WireExpr`,
  `WireSchema`, ...), and `WirePlanEnvelope`, the top-level message with a
  `format_version`. It also holds the user-code messages of
  `docs/design/optimized_plan_udfs.md` §10.3-§10.4: `UdfRef` (one user
  function, named by its index in a list beside the plan) with `UdfCode`,
  `CodeDigest`, `UdfReadSet` and `UdfResources`; the arms that call one
  (`WireUdfApply`, `WireMapBatchesNode`, `WireStepNode`); and
  `RecordedFields`, the recorded-fields schema a runtime's descriptor
  imports.
- `optimized_plan.proto`: the optimized plan, a plan already optimized once
  that a host lowers without optimizing again. `OptimizedPlan` is a header
  (format version, producer, digest, declared needs, write target, advice)
  over a `body` of bytes that hold an `OptimizedPlanBody` (a `WirePlan`, its
  shared subplans and its snapshot pins); `OptimizedSegment` and
  `OptimizedSegmentDag` are the pieces of a plan cut across hosts. It imports
  `plan.proto` for the plan itself. The design is
  `docs/design/optimized_plan.md` (komira-ai/komira#1094); this is its
  schema stage, and fields whose types later stages add are left free at
  the numbers the design gives them (the file's header lists them).
  `optimized_plan_header` decodes and encodes the `OptimizedPlan`
  header and runs its admission checks; the package `optimized_plan`
  (`src/optimized_plan`) reads and writes the body and the segments, the
  canonical form and the digests.
- `bound_source.proto`: the input of `komira_add_sql_binding`
  (`docs/design/credentials_and_writes.md`, decisions 4 and 8). A
  `WireBoundSource` is the source a caller binds to a SQL name; its one kind
  so far is a `WireFileSource` (a location, a `WireSourceAccess` and
  `hive_partitioning`). `WireSourceAccess` carries the NAME of a credential
  and the store's endpoint, region, `AddressingStyleWire` and signing
  service, never a value. No plan carries a `WireBoundSource`; a plan carries
  `WireSourceAccess` in one place, `WireScanBinding.access` (plan.proto, field
  17), where a database scan names its credential and nothing else of it. A
  plan with that field declares `format_version` 6.

This package is the schema, not the codec. `plan_wire` converts a
`LogicalPlan` to and from these messages and checks sizes, versions and
nesting before it decodes; use it to send a plan. The generated
`plan_vocabulary` module exists so that other languages reading the
`.proto` see typed enums; the Mojo codec computes wire numbers through its
own vocabulary and only wraps them in these types.

The field-number census pins every field of every message and every enum
value by number, as wire bytes written by hand and read back by name:
`tests/test_plan_field_numbers_{scan,expr,plan,udf}.mojo` and
`tests/test_plan_enum_numbers_{nodes,functions}.mojo`, each from a
hand-written `LEDGER`. `tests/test_plan_census_complete.mojo` fails when
protoc declares a field or value no ledger lists. A new field or value
therefore needs a ledger row and a byte test in the same change, and a
shipped number never changes. `optimized_plan.proto` has its own ledger,
`tests/test_optimized_plan_field_numbers.mojo`, which also requires that no
declared field takes a number the file holds free or reserves.
`tests/test_plan_reservations.mojo` reads every `reserved` number and name
of the four files against its own table, and requires that a number held
free for a later field is not reserved. Its goldens
(`tests/fixtures/optimized/golden/`, one per message) are read by protoc
(the `optimized_plan_golden_fixtures` target) and by the generated codec
(`tests/test_optimized_plan_goldens.mojo`).

## API

| name | file | what it is |
|---|---|---|
| `WirePlanEnvelope`, `WirePlan`, `WireExpr`, ... | [plan.proto](https://github.com/komira-ai/komira/blob/main/src/plan_proto/plan.proto) | the message layer (module `plan_proto.plan`) |
| `OptimizedPlan`, `OptimizedPlanBody`, `OptimizedSegment`, ... | [optimized_plan.proto](https://github.com/komira-ai/komira/blob/main/src/plan_proto/optimized_plan.proto) | the optimized plan (module `plan_proto.optimized_plan`) |
| `WireBoundSource`, `WireFileSource`, `WireSourceAccess`, `AddressingStyleWire` | [bound_source.proto](https://github.com/komira-ai/komira/blob/main/src/plan_proto/bound_source.proto) | the source a binding call takes (module `plan_proto.bound_source`) |
| `PlanTag`, `ExprTag`, `ColSide`, ... | [plan_vocabulary.proto](https://github.com/komira-ai/komira/blob/main/src/plan_proto/plan_vocabulary.proto) | the tag spaces (module `plan_proto.plan_vocabulary`) |

Each message is a struct whose constructor takes its fields in declaration
order (a message field is an `Optional`, a `repeated` field a `List`); an
enum is a struct over its wire number, with one constant per value. The
structs conform to `proto_codec`'s `Serializable`.

## Example

Every example below runs as a test when the package is built.

```mojo
from plan_proto.plan import WireColRef
from plan_proto.plan_vocabulary import ColSide, PlanTag
from proto_codec import decode_proto, encode_proto
from std.testing import assert_equal

var col = WireColRef(String("amount"), ColSide(ColSide.COL_SIDE_LEFT))
var back = decode_proto[WireColRef](encode_proto(col))
assert_equal(back.name, "amount")
assert_equal(back.side.json_name(), "COL_SIDE_LEFT")

# Wire number = engine tag + 1: the engine's first plan tag, SCAN, is 1 here.
assert_equal(PlanTag.PLAN_WIRE_UNSPECIFIED, 0)
assert_equal(PlanTag.PLAN_SCAN, 1)
```

An `OptimizedPlan` carries its body as bytes, so a reader of the header
never decodes the plan; the body decodes on its own as an
`OptimizedPlanBody`:

```mojo
from plan_proto.optimized_plan import DeclaredNeeds, OptimizedPlan, OptimizedPlanBody
from plan_proto.optimized_plan import ProducerStamp, RuntimeNeed, ScanPin
from proto_codec import decode_proto, encode_proto
from std.testing import assert_equal, assert_true

var fingerprint: List[UInt8] = [1, 2, 3]
var pin = ScanPin(String("orders"), fingerprint^)
var body = OptimizedPlanBody(None, [], [pin^], [])
var needs = DeclaredNeeds(
    [], [String("orders")], True, [RuntimeNeed(String("komira/python"), String("cp312"))]
)
var stamp = ProducerStamp([], UInt32(1), [], String("komira/mojo-sdk"))
var header = OptimizedPlan(
    UInt32(1), stamp^, [], [], needs^, None, None, encode_proto(body)
)

var back = decode_proto[OptimizedPlan](encode_proto(header))
assert_true(back.needs.value().unbounded)
assert_equal(back.producer.value().kind, "komira/mojo-sdk")
# `body` is bytes until a reader chooses to decode it.
var inner = decode_proto[OptimizedPlanBody](back.body.copy())
assert_equal(inner.scan_pins[0].binding_key, "orders")
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `plan_proto`, version 0.1.0
(`mopm.toml`). Its library is the generator's output, committed at `generated/plan_proto/` and
compiled as the module `plan_proto` (`[targets] lib` of `mopm.toml`); its tests are `tests/`. It depends on one
sibling package, `proto_codec` (`{ path = "../proto_codec", version = "0.1" }`), so the `.conda` of this
package records `mojo-komira-ai.proto_codec >=0.1,<0.2` as its dependency and holds none of its files. The files that are
not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependency and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies, direct and transitive (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the siblings; `buildrules mojo check` fails when they are stale |

The `.proto` files are the inputs of the generator. `komira_plan_proto_generated_gen` writes the Mojo for them,
`komira_plan_proto_generated_fresh` compares it with the committed directory and fails when they differ, and
`:lib` is built only after that check has passed. Regenerate with
`./buck2 run komira//tools/build/gen:regen -- komira//src/plan_proto:komira_plan_proto_generated`.
`mojo_package` does not run that check itself, so the gate is a target beside it (`BUCK`).

The generator writes a facade per `.proto` file and, under `_parts/`, two files per message and enum
(`one_declaration_per_file` in `BUCK`): `<module>__<Name>_decl.mojo` holds the declaration, and
`<module>__<Name>_next.mojo` re-exports it and the declarations after it. Import from the facades, `plan_proto.plan`
and its siblings, never from `_parts`. Two changes of different messages or enums rewrite different files and
different lines of `buildrules.mojo.lock.bzl`, and merge: `tests//functional/plan_proto_merge:merge` holds that with
git. These still conflict:

- two changes of the same message or enum, in its `_decl` file and that file's line of the lock;
- two changes that add declarations next to each other in the order of the files, or one that adds a declaration next
  to one the other edits, in a `_next` file or in neighbouring lines of the lock;
- two changes that edit the same test of `tests/`, in that test's line of the lock.

To resolve one, merge the `.proto` files and the tests by hand, take main's `generated/plan_proto/` and
`buildrules.mojo.lock.bzl` (the package does not load while its lock names a file that is not there), regenerate, and
run `buildrules mojo sync`.

After any change to a `.proto` file, a test, or a manifest of this package or of a sibling, regenerate, run
`buildrules mojo sync` with the packages staged, commit what it writes, and build `komira//src/plan_proto:lib`
on the farm.

`:conda` is buildrules' `mojo_conda` over `:lib`, packed with the manifests of the path dependencies beside its own
(`members`); `:conda_holds` reads it back and fails when the dependency is not exactly the one above.
`:plan_proto` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`): its `deps` are the adopted
target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from.
It also compiles and runs the README's examples (`[tests][readme]`) against `:lib`.

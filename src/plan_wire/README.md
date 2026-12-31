# plan_wire

The byte format of a logical plan: `plan_to_bytes` encodes a `plan_ir`
`LogicalPlan` as a `komira.plan.v1.WirePlanEnvelope` protobuf message (from
`plan_proto`) and `plan_from_bytes` decodes one, so a plan can be
written by one program, in any language, and executed by another. A decoded
plan renders to the same text as the original, so its structural hash is the
same; `plan_round_trip` does both directions in one call.
`plan_to_bytes_with_write_target` adds a destination (`COPY <plan> TO
<target>`) and declares format version 5, 7 when the destination carries
partition columns, or 9 when it carries CSV options (`WriteTarget.csv`, a
`CsvWriteDialect` other than DuckDB's defaults: delimiter, quote, escape, NULL
text, header, date and timestamp formats; a delimiter that is not one byte, a
quote or an escape of more than one, or a dialect DuckDB refuses is
`PLAN_WIRE_CSV_OPTIONS_INVALID`, and options on a target that is not CSV are
`PLAN_WIRE_UNSUPPORTED_WRITE_TARGET`); a plan whose scan carries a credential
name declares version 6 (see "A scan's credential"); a plain plan declares
version 4, and `plan_wire_supported_versions` is the set this build reads,
`{4, 5, 6, 7, 8, 9}`.
`plan_to_bytes_with_database_target` writes the rows into a database table
instead (`DatabaseTableTarget`) and declares version 8. A SQLite target is an
absolute database file, a table name and one of the four `DATABASE_WRITE_*`
modes. A Postgres target, made by `DatabaseTableTarget.postgres`, is a host, a
port, a database, a `tls` mode (`DATABASE_TLS_VERIFY_FULL` or
`DATABASE_TLS_REQUIRE`), a schema (empty for the server's default), a table, a
mode and the NAME of the credential that holds the login, written as
`access.credential`; it has no field for a password or a user name. The version
is 8 whether or not a scan carries a credential. A reader that speaks only
`{4, 5, 6, 7}` refuses a version-8 envelope by version, so it cannot run the
query and write no row.
`schema_to_bytes` and `binding_to_bytes` let a frontend in another language
write the schema of a Parquet scan or a whole scan binding without computing
the engine's codes itself; `parquet_source_to_bytes` gives it the whole
`WireParquetSource` of a source the engine resolved from a glob or a
directory (its sorted files, schema and Hive partition columns).

Decoding treats the bytes as untrusted. Before parsing, `plan_wire_admit`
refuses a message over `PLAN_WIRE_MAX_BYTES` (16 MiB), a version this build
does not read, a write target under a version that predates it (a file
target under 5, and, once decoded, partition columns under 7 and a database
target under 8), and a plan deeper than `PLAN_WIRE_MAX_DEPTH` (64) or larger
than `PLAN_WIRE_MAX_NODES`.
After parsing, a scan's access under a version below 6 is refused
(`PLAN_WIRE_ACCESS_VERSION_UNDERSTATED`) and `plan_wire_check_values` refuses values the engine cannot
execute, such as a column name the input schema does not have, a positional
column reference, a negative count or empty sort keys. Encoding refuses what
the format cannot carry rather than dropping it: an in-memory source, a
lazy Hive directory scan, a non-local Parquet scan that names no bound source, an undescribable user-defined
function and the other shapes the codec's ledger lists. Every refusal is an
error whose text starts with one of the exported `PLAN_WIRE_*` or
`OPTIMIZED_UDF_*` or `OPTIMIZED_*` names.

The decoder rebuilds every node through its `LogicalPlan` factory and refuses
a message whose `output_schema` differs from the one the factory derives
(`PLAN_WIRE_OUTPUT_SCHEMA_DIVERGED`). For a join, that schema marks the side
that supplies NULLs as nullable: the right side's fields of a LEFT join, the
left side's of a RIGHT join, both sides' of a FULL join, and the right side's
of an as-of join. A producer in another language must write `nullable: true`
for those fields even when the input column is not nullable.

This package does not optimize or execute a plan.

## Examples

Scan, filter and limit a Parquet file, encode the plan and decode it again:

```mojo module
from std.testing import assert_equal, assert_true
from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from plan_expr.expr import Expr, BIN_GT
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import LogicalPlan
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SourceVariant
from plan_wire import plan_from_bytes, plan_to_bytes, plan_wire_admit, plan_wire_supported_versions


def orders_schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field("qty", ArrowType.INT64, True))
    sb.add_field(Field("note", ArrowType.STRING, True))
    return sb.build()


def orders_plan(column: String) raises -> LogicalPlan:
    var scan = LogicalPlan.scan_from_source(
        SourceVariant(ParquetSource("orders.parquet", orders_schema())), orders_schema()
    )
    var over_25 = Expr.binary(BIN_GT, Expr.col_ref(column), Expr.literal(ScalarValue.from_int64(25)))
    return LogicalPlan.limit(10, LogicalPlan.filter(over_25^, scan^))


def main() raises:
    var plan = orders_plan("qty")
    var wire = plan_to_bytes(plan)
    plan_wire_admit(wire, plan_wire_supported_versions())  # the checks before parsing pass
    var back = plan_from_bytes(wire.copy())
    assert_equal(String(back), String(plan))  # the same plan text
    assert_equal(back.structural_hash(), plan.structural_hash())
    assert_equal(back.output_schema.field_name(1), "qty")
```

A plan whose filter names a column the scan does not have, and bytes that are
not a whole message, are refused when decoded:

```mojo module
from std.testing import assert_true
from arrow.schema import Field
from arrow.arrow_types import ArrowType
from arrow.schema import Schema, SchemaBuilder
from plan_expr.expr import BIN_GT, Expr
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import LogicalPlan
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SourceVariant
from plan_wire import PLAN_WIRE_UNRESOLVED_COLUMN, plan_from_bytes, plan_to_bytes


def orders_schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field("qty", ArrowType.INT64, True))
    sb.add_field(Field("note", ArrowType.STRING, True))
    return sb.build()


def orders_plan(column: String) raises -> LogicalPlan:
    var scan = LogicalPlan.scan_from_source(
        SourceVariant(ParquetSource("orders.parquet", orders_schema())), orders_schema()
    )
    var over_25 = Expr.binary(BIN_GT, Expr.col_ref(column), Expr.literal(ScalarValue.from_int64(25)))
    return LogicalPlan.limit(10, LogicalPlan.filter(over_25^, scan^))


def decode_error(var data: List[UInt8]) -> String:
    try:
        _ = plan_from_bytes(data^)
    except e:
        return String(e)
    return String("decoded")


def main() raises:
    var good = plan_to_bytes(orders_plan("qty"))
    assert_true(decode_error(good.copy()) == "decoded")

    var unknown_column = plan_to_bytes(orders_plan("quantity"))
    assert_true(PLAN_WIRE_UNRESOLVED_COLUMN in decode_error(unknown_column^))

    # Field 1 claims 127 bytes and one follows.
    var truncated: List[UInt8] = [0x0A, 0x7F, 0x00]
    assert_true(decode_error(truncated^) != "decoded")
```

A plan can write its rows into a SQLite or a Postgres table. The envelope declares version 8,
`plan_envelope_from_bytes` returns the table in `database_target` (and leaves
`write_target` unset), `plan_from_bytes` refuses it by name because a plan
alone would write nothing, and a target the decoder would refuse (a relative
database file, an empty Postgres host, a port outside 1 to 65535, a missing
credential name, an empty table name, a mode that is not one of the four) is
refused when it is encoded:

```mojo module
from std.testing import assert_true
from arrow.schema import Field
from arrow.arrow_types import ArrowType
from arrow.schema import Schema, SchemaBuilder
from plan_ir.logical_plan import LogicalPlan
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SourceVariant
from plan_wire import (
    DATABASE_TLS_REQUIRE,
    DATABASE_WRITE_APPEND_OR_CREATE,
    PLAN_WIRE_DATABASE_PATH_RELATIVE,
    PLAN_WIRE_WRITE_TARGET_DROPPED,
    DatabaseTableTarget,
    plan_envelope_from_bytes,
    plan_from_bytes,
    plan_to_bytes_with_database_target,
)


def orders_schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    return sb.build()


def orders_plan() raises -> LogicalPlan:
    return LogicalPlan.scan_from_source(
        SourceVariant(ParquetSource("orders.parquet", orders_schema())), orders_schema()
    )


def main() raises:
    var target = DatabaseTableTarget("/data/app.db", "orders", DATABASE_WRITE_APPEND_OR_CREATE)
    var wire = plan_to_bytes_with_database_target(orders_plan(), target.copy())
    assert_true(wire[1] == 8)  # format_version

    var decoded = plan_envelope_from_bytes(wire.copy())
    assert_true(not decoded.write_target)
    assert_true(decoded.database_target.value().describe() == "sqlite:/data/app.db table=orders")

    var dropped = String("")
    try:
        _ = plan_from_bytes(wire^)
    except e:
        dropped = String(e)
    assert_true(PLAN_WIRE_WRITE_TARGET_DROPPED in dropped)

    var relative = String("")
    try:
        _ = plan_to_bytes_with_database_target(orders_plan(), DatabaseTableTarget("app.db", "orders", 1))
    except e:
        relative = String(e)
    assert_true(PLAN_WIRE_DATABASE_PATH_RELATIVE in relative)

    var pg = DatabaseTableTarget.postgres(
        "db.example.com", 5432, "app", DATABASE_TLS_REQUIRE, "sales", "orders",
        DATABASE_WRITE_APPEND_OR_CREATE, "pg-main",
    )
    var pg_wire = plan_to_bytes_with_database_target(orders_plan(), pg^)
    var pg_back = plan_envelope_from_bytes(pg_wire^).database_target.value().copy()
    assert_true(pg_back.describe() == "postgres://db.example.com:5432/app table=sales.orders")
    assert_true(pg_back.credential == "pg-main")
```

## Versions and partitioned writes

A format version is the least a reader must understand to run the envelope
without losing anything it asks for. Adding a field does not change the
version when a reader that skips the field still does what the producer asked;
it does when skipping the field changes what is done and nothing says so. A
write target is the first case of the second kind: a reader that skipped
`write_target` would return rows and write nothing, so a write envelope
declares 5.

`WireWriteTarget.partition_by` (field 5) is of the second kind too. A reader
that skipped it would write one file at the path where the producer asked for a
Hive-partitioned directory, and report success. Version 6 is taken (a scan with
a credential name, see "A scan's credential"), and a reader of `{4, 5, 6}` does
not know field 5, so a write with partition columns takes version 7. So:

- a plain plan declares 4, a write to one file 5, a plan whose scan carries a
  credential name 6, and a write with partition columns 7, with or without such
  a scan (the highest floor the envelope needs); the encoder derives the number
  from the envelope's contents;
- a write to a SQLite table (the database arm, field 14) declares 8, the next
  number, and carries no partition columns
  (`PLAN_WIRE_DATABASE_FORMAT_NOT_ALLOWED` when it does);
- a reader of `{4, 5, 6}` refuses a version-7 envelope by name
  (`PLAN_WIRE_VERSION_MISMATCH`) before it parses the plan;
- this build refuses partition columns declared under 4, 5 or 6
  (`PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED`), and reads every version-5
  envelope as before: a write target without field 5 is one file;
- each partition column must name a column of the plan's output exactly as
  the output spells it (`PLAN_WIRE_PARTITION_COLUMN_MISSING`); a name given
  twice, a list that names every output column and partition columns with
  JSON are `PLAN_WIRE_UNSUPPORTED_WRITE_TARGET`. The encoder runs the same
  checks, so a producer learns of them before it sends the bytes.

`sdk_exec.engine_plan.run_plan_write` writes such a target as SQL's
`COPY ... TO '<dir>' (PARTITION_BY (...))` writes it.

```mojo module
from std.testing import assert_equal, assert_true
from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from arrow.write_target import WCOMP_SNAPPY, WFMT_PARQUET, WriteTarget
from plan_ir.logical_plan import LogicalPlan
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SourceVariant
from plan_wire import (
    PLAN_WIRE_PARTITION_COLUMN_MISSING,
    plan_envelope_from_bytes,
    plan_to_bytes_with_write_target,
    plan_wire_envelope_prescan,
)


def main() raises:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field("year", ArrowType.INT64, False))
    var schema = sb.build()
    var source = SourceVariant(ParquetSource("sales.parquet", schema.copy()))
    var scan = LogicalPlan.scan_from_source(source^, schema^)

    var by_year = WriteTarget("out", WFMT_PARQUET, WCOMP_SNAPPY, [String("year")])
    var wire = plan_to_bytes_with_write_target(scan, by_year)
    assert_equal(Int(plan_wire_envelope_prescan(wire).version), 7)
    var back = plan_envelope_from_bytes(wire^)
    assert_equal(back.write_target.value().partition_by[0], "year")

    var refused = String("")
    try:
        _ = plan_to_bytes_with_write_target(scan, WriteTarget("out", WFMT_PARQUET, WCOMP_SNAPPY, [String("day")]))
    except e:
        refused = String(e)
    assert_true(refused.startswith(PLAN_WIRE_PARTITION_COLUMN_MISSING + ": "))
```

`parquet_source_to_bytes` writes a whole source, the way a frontend in
another language takes the files a glob or a directory resolved to: its paths,
the files' schema, and the Hive partition columns with one value row per
file, which a scan reads after the files' columns.

```mojo module
from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from plan_proto.plan import WireParquetSource
from plan_wire import parquet_source_to_bytes
from proto_codec import decode_proto
from scan_source.parquet_source import ParquetSource
from std.testing import assert_equal


def main() raises:
    var data = SchemaBuilder()
    data.add_field(Field("id", ArrowType.INT64, False))
    var keys = List[Field]()
    keys.append(Field("year", ArrowType.INT64, False))
    var values = List[List[String]]()
    values.append([String("2026")])
    values.append([String("2027")])
    var files = ParquetSource.partitioned(
        [String("/sales/year=2026/a.parquet"), String("/sales/year=2027/b.parquet")],
        data.build(),
        keys^,
        values^,
    )
    var source = decode_proto[WireParquetSource](parquet_source_to_bytes(files))
    assert_equal(len(source.paths), 2)
    assert_equal(source.schema.value().fields[0].name, "id")
    assert_equal(source.partition_cols[0].name, "year")
    assert_equal(source.partition_values[1].values[0], "2027")
```

## A scan's credential

A database scan names the credential its session sealed: `ScanBinding.credential`
is that name (empty for a source that needs none), and on the wire it is
`WireScanBinding.access.credential`, never a value. A reader that skipped the
field would read the source with no login, so an envelope whose plan holds a
scan with an access declares version 6 (`PLAN_WIRE_ACCESS_MIN_VERSION`; a write
over such a plan declares 6 too, the highest floor it needs, or 7 when the write
has partition columns), and a reader of
`{4, 5}` refuses it by `PLAN_WIRE_VERSION_MISMATCH` before parsing. A plan with
no access still declares 4 or 5. Because the field is inside the tree, this
build checks the floor after parsing: an access under a lower declared version
is refused (`PLAN_WIRE_ACCESS_VERSION_UNDERSTATED`), and declaring 6 with no
access is accepted. A decoder also refuses an access with an empty credential, a
name that is not 1 to 128 bytes of `[A-Za-z0-9_.-]`, and a scan binding that sets
`endpoint`, `region`, `addressing` or `signing_service`; `scan_params_from_bytes`
refuses an access as it does the other fields a kind computes. The credential
name is part of the binding's identity (`identity_hash`, `render`) only when it
is not empty, so two users of one location never share a cached plan and every
binding without one keeps its id. An optimized plan carries no credential
(`OPTIMIZED_FIELD_UNSUPPORTED` on encode and on decode): its header declares no
credential need.

```mojo module
from std.testing import assert_equal, assert_true
from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from plan_ir.logical_plan import LogicalPlan
from scan_source.pushdown_gate import PushdownGate
from scan_source.scan_binding import ScanBinding, scan_kind_id
from scan_source.scan_params import ScanParams
from scan_source.source_variant import SOURCE_VARIANT_BINDING, SourceVariant
from plan_wire import (
    PLAN_WIRE_ACCESS_MIN_VERSION,
    PLAN_WIRE_FORMAT_VERSION,
    plan_from_bytes,
    plan_to_bytes,
    plan_wire_envelope_prescan,
)


def table_scan(credential: String) raises -> LogicalPlan:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, True))
    var binding = ScanBinding(
        kind_id=scan_kind_id("komira.postgres.table"),
        kind_name="komira.postgres.table",
        name="postgres://db.example.test:5432/app table=public.t",
        params=ScanParams(),
        schema=sb.build(),
        fingerprint=UInt64(1),
        structural_id=UInt64(1),
        gate=PushdownGate.reject_all(),
        credential=credential.copy(),
    )
    var schema = SchemaBuilder()
    schema.add_field(Field("id", ArrowType.INT64, True))
    return LogicalPlan.scan_from_source(
        SourceVariant(tag=SOURCE_VARIANT_BINDING, binding=binding^), schema.build()
    )


def main() raises:
    var open_scan = plan_to_bytes(table_scan(""))
    var login_scan = plan_to_bytes(table_scan("uri.0123456789abcdef"))
    assert_equal(plan_wire_envelope_prescan(open_scan).version, PLAN_WIRE_FORMAT_VERSION)
    assert_equal(plan_wire_envelope_prescan(login_scan).version, PLAN_WIRE_ACCESS_MIN_VERSION)
    var back = plan_from_bytes(login_scan^)
    assert_equal(back.scan_data_ref().source.binding_ref().credential, "uri.0123456789abcdef")
    assert_equal(back.scan_data_ref().source.binding_ref().render(),
        "komira.postgres.table(postgres://db.example.test:5432/app table=public.t)"
        " credential=uri.0123456789abcdef")
```

## A scan of a bound source

A Parquet scan of a source bound on a session (`ParquetSource.bound_source`,
what a table of `komira_bind_source` is) is carried by the binding's name, in
`WireParquetSource.bound_source` (field 12), with its object keys, schema and
partition columns; the store, bucket, endpoint and credential are not written,
and `fs_is_local` is false. The reader resolves the name against the table its
caller gives, `PlanBoundSources`, found without regard to case: the scan reads
the store and bucket the name is bound to there.
`plan_envelope_from_bytes(bytes, bound)` and `plan_from_bytes(bytes, bound)`
take the table; without one, and in the OPTIMIZED context (which a job manager
reads), no name is bound, so a bound scan is refused by name with
`BIND_NAME_UNBOUND`, and `optimized_plan_to_bytes` refuses it on the
producer's machine. Bytes that name a bound source and claim the local file
system are `PLAN_WIRE_MALFORMED`. A lazy Hive directory scan is still
`PLAN_WIRE_UNSUPPORTED_HIVE_PARQUET` with or without a name; an eager Hive
source (the files, partition columns and values `parquet_source_to_bytes`
writes) is carried as before.

**The version rule.** The field is optional and written only when set, so the
bytes of every plan without a bound scan are unchanged, and the format version
stays 4 (5 with a write target). A reader that predates the field skips it,
sees `fs_is_local` false and refuses the scan with
`PLAN_WIRE_UNSUPPORTED_REMOTE_FS`, never reading the keys as local files.

```mojo module
from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from plan_expr.fs_descriptor_pod import FS_SCHEME_S3, FsDescriptorPod
from plan_ir.logical_plan import LogicalPlan
from plan_wire import PlanBoundSources, plan_from_bytes, plan_to_bytes
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SourceVariant
from std.testing import assert_equal, assert_true


def main() raises:
    var data = SchemaBuilder()
    data.add_field(Field("id", ArrowType.INT64, False))
    var lake = FsDescriptorPod.cloud(FS_SCHEME_S3, String("lake"), 0)
    var source = ParquetSource(String("t/a.parquet"), data.build()).with_fs_descriptor(lake)
    source.bound_source = String("trips")
    var schema = source.schema_cached.copy()
    var bytes = plan_to_bytes(LogicalPlan.scan_from_source(SourceVariant(source^), schema^))
    var bound = PlanBoundSources()
    bound.add(String("trips"), lake)
    var plan = plan_from_bytes(bytes.copy(), bound)
    assert_equal(plan.scan_data_ref().source._parquet.value().fs_descriptor.bucket, "lake")
    var refused = String()
    try:
        _ = plan_from_bytes(bytes^)
    except e:
        refused = String(e)
    assert_true(refused.startswith("BIND_NAME_UNBOUND: no source is bound to 'trips'"))
```

## User code: `UdfRef` and the UDF arms

A plan calls user functions by index into a list that travels beside it
(docs/design/optimized_plan_udfs.md §10.3-§10.4): a `UdfRef`
(`plan_ir.udf_ref`) names the runtime, the code, the argument and
return types (nested to any depth, `plan_expr.udf_type.UdfType`) and,
for a ROW or frame function, the columns it reads. Three plan arms call one:
`EXPR_UDF_APPLY` in an expression (inside an `AGG_UDF` measure for an
aggregate), `PLAN_MAP_BATCHES` over a child, and `PLAN_STEP` as a source.

A RAW plan carries the list in its envelope: `plan_to_bytes_with_udfs`
writes it, and `plan_envelope_from_bytes` returns it beside the plan
(`plan_from_bytes` refuses such an envelope, `PLAN_WIRE_UDFS_DROPPED`, since
a `LogicalPlan` cannot carry the list; libkomira's plan door uses
`plan_envelope_from_bytes` and runs the list). An optimized plan carries the list in
its declared needs; `optimized_plan_from_bytes` decodes a bare `WirePlan`
against it in the OPTIMIZED context, which also refuses the named UDF forms
(`OPTIMIZED_UDF_LEGACY_FORM`), and `optimized_plan_to_bytes` encodes one and
checks it the same way. `udf_ref_to_bytes` and `udf_ref_from_bytes` convert
one entry. Every decoder checks each entry on its own (a missing return type,
a malformed runtime id, a read set on the wrong kind or out of order) and
then every call against the entry it names (`plan_wire_check_udfs`: the
index, the kind, the argument types, the read set against the input, the
node schema against the return type). An unset read set means every input
column; an empty one means none, and the two never share bytes.

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from plan_expr.expr import Expr
from plan_expr.udf_data import UDF_NULL_MANUAL, UDF_NULL_PROPAGATE, UDF_STABILITY_STABLE
from plan_expr.udf_type import UdfType
from plan_ir.logical_plan import ExprArray, LogicalPlan
from plan_ir.udf_ref import UdfCode, UdfRef, UDF_REF_KIND_ROW, UDF_REF_KIND_SCALAR, CODE_FORM_PACKAGE
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SourceVariant
from plan_wire import plan_to_bytes_with_udfs, plan_envelope_from_bytes, plan_wire_check_udfs
from plan_wire import optimized_plan_from_bytes, optimized_plan_to_bytes
from plan_wire import udf_ref_from_bytes, udf_ref_to_bytes, udf_runtime_id_is_valid
from plan_wire import OPTIMIZED_UDF_ARGUMENT_TYPE_MISMATCH


def f64(name: String) -> UdfType:
    return UdfType(name, ArrowType.FLOAT64, DType.float64, True)


def score() -> UdfRef:
    """A SCALAR `score(x: float64) -> float64` from an installed package."""
    var args = List[UdfType]()
    args.append(f64("x"))
    return UdfRef(
        UDF_REF_KIND_SCALAR, UdfCode("komira/python", CODE_FORM_PACKAGE, "pkg.mod:score"),
        args^, Optional(f64("score")), UDF_STABILITY_STABLE, UDF_NULL_PROPAGATE,
    )


def prices() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field("price", ArrowType.FLOAT64, True))
    return sb.build()


def scored(column: String) raises -> LogicalPlan:
    var scan = LogicalPlan.scan_from_source(
        SourceVariant(ParquetSource("prices.parquet", prices())), prices()
    )
    var call_args = List[Expr]()
    call_args.append(Expr.col_ref(column))
    var exprs = ExprArray()
    exprs.append(Expr.alias(Expr.udf_apply(0, f64("score"), call_args^), "s"))
    return LogicalPlan.project(exprs^, scan^)


def main() raises:
    var udfs = List[UdfRef]()
    udfs.append(score())
    var plan = scored("price")

    # RAW: the list rides in the envelope and comes back beside the plan.
    var raw = plan_envelope_from_bytes(plan_to_bytes_with_udfs(plan, udfs))
    assert_equal(len(raw.udfs), 1)
    assert_equal(raw.take_plan().structural_hash(), plan.structural_hash())

    # OPTIMIZED: a bare plan, decoded against the list the optimized plan declares.
    var back = optimized_plan_from_bytes(optimized_plan_to_bytes(plan, udfs), udfs)
    assert_equal(back.output_schema.field_name(0), "s")

    # A call whose argument is not the declared type is refused by name: `id` is int64.
    var refused = String("")
    try:
        plan_wire_check_udfs(scored("id"), udfs)
    except e:
        refused = String(e)
    assert_true(refused.startswith(OPTIMIZED_UDF_ARGUMENT_TYPE_MISMATCH))

    # Unset and empty read sets are different values with different bytes.
    var every = UdfRef(
        UDF_REF_KIND_ROW, UdfCode("komira/python", CODE_FORM_PACKAGE, "pkg.mod:row"),
        List[UdfType](), Optional(f64("r")), UDF_STABILITY_STABLE, UDF_NULL_MANUAL,
    )
    var none = every.copy()
    none.read_set = Optional(List[String]())
    assert_false(Bool(udf_ref_from_bytes(udf_ref_to_bytes(every)).read_set))
    assert_true(Bool(udf_ref_from_bytes(udf_ref_to_bytes(none)).read_set))
    assert_true(udf_runtime_id_is_valid("example.org/go"))
```

## The optimizer's fields: RAW and OPTIMIZED

A plan decodes in one of two contexts (docs/design/optimized_plan.md §5.2).
RAW is the plan a SQL front end built, in an envelope; it holds no recorded
optimizer decision. OPTIMIZED is the plan of an optimized plan's body, after a
producer's optimizer ran. They differ in the fields below, and each rule is in
`plan_wire_optimized.mojo` (the credential's is in `plan_wire_access.mojo`):

| Field | RAW | OPTIMIZED |
|---|---|---|
| `WireJoinNode.build_side` (field 9, `JoinBuildSide`) | encode refuses a recorded side and writes the unspecified value for UNSET; decode refuses any set value (`PLAN_WIRE_UNSUPPORTED_OPTIMIZER_DECISION`) | LEFT and RIGHT are written as 1 and 2 and restored; a join with no side is refused on encode and on decode (`OPTIMIZED_JOIN_BUILD_SIDE_MISSING`); a number the vocabulary does not declare is refused by it |
| `estimated_groups` of an aggregate and a distinct | decode refuses it (`PLAN_WIRE_UNSUPPORTED_ESTIMATED_GROUPS`) | written and restored; a negative value is refused (`PLAN_WIRE_NEGATIVE_COUNT`) |
| a scan's `row_count` | admitted | refused on decode, and refused on encode when the plan still holds one (`OPTIMIZED_FIELD_UNSUPPORTED`) |
| a scan's table statistics | refused (`PLAN_WIRE_UNSUPPORTED_TABLE_STATS`) | refused (`OPTIMIZED_FIELD_UNSUPPORTED` on encode, the table-stats token on decode) |
| a scan binding's `access` (a credential name) | written, read, and the envelope declares version 6 | refused on encode and on decode (`OPTIMIZED_FIELD_UNSUPPORTED`) |
| `WireExpr.row_sample` (field 31, `EXPR_ROW_SAMPLE`) | refused on encode and on decode, before the payload is read (`PLAN_WIRE_UNSUPPORTED_OPTIMIZER_DECISION`) | written and restored; the operation, the `sample_version` (only 1; `PLAN_WIRE_SAMPLE_VERSION_UNSUPPORTED`) and the fields each operation holds are checked (`PLAN_WIRE_MALFORMED`) |

Statistics live only in the header's advice, outside the digest, and no host
decision reads one from the plan, so a producer strips them before it
serializes. Every join in the plan is checked, not only the root.
`JoinData.adaptive_allowed`, `AggregateData.mode` and a non-bounded scan have
no wire field yet and are refused in both contexts.

`optimized_plan_to_wire` and `optimized_plan_from_wire` are the struct forms of
`optimized_plan_to_bytes` and `optimized_plan_from_bytes`, with the same checks,
for a codec that embeds the `WirePlan` in a larger message.
`optimized_plan_read` is `optimized_plan_from_bytes` with a report: its
`OptimizedPlanRead.sample_expansion` is True when the body holds an
`EXPR_ROW_SAMPLE` anywhere, which the header that wraps the body must declare a
format version for.

```mojo module
from std.testing import assert_equal, assert_true
from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from plan_ir.logical_plan import LogicalPlan, JOIN_INNER, JOIN_ALGO_AUTO, JOIN_BUILD_SIDE_RIGHT, JOIN_BUILD_SIDE_UNSET
from plan_ir.udf_ref import UdfRef
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SourceVariant
from plan_wire import optimized_plan_from_wire, optimized_plan_to_wire, plan_to_bytes
from plan_wire import OPTIMIZED_JOIN_BUILD_SIDE_MISSING, PLAN_WIRE_UNSUPPORTED_OPTIMIZER_DECISION


def key_schema(key: String) raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(key, ArrowType.INT64, False))
    return sb.build()


def table(name: String, key: String) raises -> LogicalPlan:
    return LogicalPlan.scan_from_source(
        SourceVariant(ParquetSource(name, key_schema(key))), key_schema(key)
    )


def join_on(build_side: UInt8) raises -> LogicalPlan:
    var left_on: List[String] = ["a"]
    var right_on: List[String] = ["b"]
    return LogicalPlan.join(
        table("l.parquet", "a"), table("r.parquet", "b"), left_on^, right_on^,
        JOIN_INNER, JOIN_ALGO_AUTO, None, build_side,
    )


def main() raises:
    var udfs = List[UdfRef]()

    # OPTIMIZED: the recorded side crosses the wire.
    var wire = optimized_plan_to_wire(join_on(JOIN_BUILD_SIDE_RIGHT), udfs)
    assert_equal(wire.join[0].build_side.number(), 2)
    var back = optimized_plan_from_wire(wire, udfs)
    assert_equal(Int(back.join_data_ref().build_side), Int(JOIN_BUILD_SIDE_RIGHT))

    # OPTIMIZED refuses a join with no side; RAW refuses a join that has one.
    var missing = String("")
    try:
        _ = optimized_plan_to_wire(join_on(JOIN_BUILD_SIDE_UNSET), udfs)
    except e:
        missing = String(e)
    assert_true(missing.startswith(OPTIMIZED_JOIN_BUILD_SIDE_MISSING))
    var recorded = String("")
    try:
        _ = plan_to_bytes(join_on(JOIN_BUILD_SIDE_RIGHT))
    except e:
        recorded = String(e)
    assert_true(recorded.startswith(PLAN_WIRE_UNSUPPORTED_OPTIMIZER_DECISION))
```

A row sample's expression crosses the wire only in an optimized plan, and the
read says whether the body holds one:

```mojo module
from std.testing import assert_false, assert_true
from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from plan_expr.expr import Expr
from plan_ir.logical_plan import ExprArray, LogicalPlan, SOURCE_PARQUET
from plan_ir.udf_ref import UdfRef
from plan_wire import optimized_plan_read, optimized_plan_to_bytes, plan_to_bytes
from plan_wire import PLAN_WIRE_UNSUPPORTED_OPTIMIZER_DECISION


def project(var e: Expr) raises -> LogicalPlan:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, True))
    var xs = ExprArray()
    xs.append(e^)
    return LogicalPlan.project(
        xs^, LogicalPlan.scan(String("t.parquet"), SOURCE_PARQUET, sb.build())
    )


def main() raises:
    var udfs = List[UdfRef]()
    var sampled = project(Expr.row_sample_key(UInt64(7), Expr.col_ref(String("id"))))

    var read = optimized_plan_read(optimized_plan_to_bytes(sampled, udfs), udfs)
    assert_true(read.sample_expansion)
    var plain = project(Expr.col_ref(String("id")))
    assert_false(optimized_plan_read(optimized_plan_to_bytes(plain, udfs), udfs).sample_expansion)

    # A RAW plan never holds it.
    var refused = String("")
    try:
        _ = plan_to_bytes(sampled)
    except e:
        refused = String(e)
    assert_true(refused.startswith(PLAN_WIRE_UNSUPPORTED_OPTIMIZER_DECISION))
```

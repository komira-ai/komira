# =============================================================================
# test_plan_wire_bound_source.mojo -- a Parquet scan of a source bound on the
# session, carried by its name (`WireParquetSource.bound_source`).
# =============================================================================
#
# The scan's keys, schema and partition columns travel in the plan; the store,
# the bucket and the credential do not. The reader takes the store and the
# bucket from the names its caller has bound (`PlanBoundSources`); the plan
# door passes the session's.
#
#   test_a_bound_object_store_scan_round_trips
#       An S3 scan named `trips` encodes with the name, no local file system
#       and no bucket in its bytes, and decodes against a table that binds
#       `trips` to the same bucket as the same plan: render, structural hash,
#       keys, name and store, and the same bytes when encoded again.
#
#   test_the_binding_decides_the_store_and_the_bucket
#       The same bytes decoded against a table that binds `trips` to an Azure
#       container read that container: the plan names no store of its own.
#
#   test_a_bound_name_is_found_without_regard_to_case
#       A scan naming `Trips` finds the binding of `trips`, as the catalog
#       folds names.
#
#   test_a_bound_scan_with_partition_columns_round_trips
#       A bound scan carrying Hive partition columns and one value row per key
#       keeps both through the codec.
#
#   test_an_unbound_name_is_refused_by_name
#       A table that binds `fares` and `orders` refuses a scan of `trips` with
#       `BIND_NAME_UNBOUND`, its message word for word, the bound names sorted.
#
#   test_a_decode_with_no_bindings_refuses_a_bound_scan
#       `plan_from_bytes`, which has no session, refuses the same scan by name
#       and says that no name is bound.
#
#   test_an_optimized_plan_cannot_carry_a_bound_scan
#       The optimized (job-manager) context decodes with no bindings, so a
#       producer that writes an optimized plan with a bound scan is refused by
#       name on its own machine: a session's name never leaves its process.
#
#   test_a_bound_scan_that_claims_the_local_file_system_is_malformed
#       Bytes that name a bound source and say `fs_is_local` are refused as
#       `PLAN_WIRE_MALFORMED` rather than read as local files.
#
#   test_a_reader_that_skips_the_name_refuses_the_scan
#       The bytes of a bound scan with the name removed, which is what a
#       reader that predates the field sees, are refused with
#       `PLAN_WIRE_UNSUPPORTED_REMOTE_FS`, not read as local files.
#
#   test_a_lazy_hive_scan_is_refused_with_or_without_a_name
#       A lazy Hive directory scan is still refused with
#       `PLAN_WIRE_UNSUPPORTED_HIVE_PARQUET` at encode when it names a bound
#       source, and bytes that claim one with a name are refused at decode.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from plan_expr.fs_descriptor_pod import (
    FS_SCHEME_AZURE,
    FS_SCHEME_S3,
    FsDescriptorPod,
)
from plan_ir.logical_plan import LogicalPlan
from plan_ir.udf_ref import UdfRef
from plan_proto.plan import WirePlanEnvelope
from plan_wire import (
    BIND_NAME_UNBOUND,
    PLAN_WIRE_MALFORMED,
    PLAN_WIRE_UNSUPPORTED_HIVE_PARQUET,
    PLAN_WIRE_UNSUPPORTED_REMOTE_FS,
    PlanBoundSources,
    optimized_plan_to_bytes,
    plan_envelope_from_bytes,
    plan_from_bytes,
    plan_to_bytes,
)
from proto_codec import decode_proto, encode_proto
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SOURCE_VARIANT_PARQUET, SourceVariant


# =============================================================================
# Fixtures
# =============================================================================


def _schema() raises -> Schema:
    var b = SchemaBuilder()
    b.add_field(Field("id", ArrowType.INT64, False))
    return b.build()


def _keys() -> List[String]:
    return [String("t/a.parquet"), String("t/b.parquet")]


def _lake() -> FsDescriptorPod:
    return FsDescriptorPod.cloud(FS_SCHEME_S3, String("lake"), 3)


def _bound_scan(name: String) raises -> LogicalPlan:
    """A scan of the keys `t/a.parquet` and `t/b.parquet` of the S3 bucket
    `lake`, naming the source bound as `name`."""
    var source = ParquetSource.partitioned(
        _keys(), _schema(), List[Field](), List[List[String]]()
    ).with_fs_descriptor(_lake())
    source.bound_source = name
    return LogicalPlan.scan_from_source(SourceVariant(source^), _schema())


def _table(name: String, fs: FsDescriptorPod) -> PlanBoundSources:
    var t = PlanBoundSources()
    t.add(name, fs)
    return t^


def _decode(var bytes: List[UInt8], bound: PlanBoundSources) raises -> LogicalPlan:
    var decoded = plan_envelope_from_bytes(bytes^, bound)
    return decoded.take_plan()


def _parquet_of(plan: LogicalPlan) raises -> ParquetSource:
    ref sd = plan.scan_data_ref()
    assert_equal(sd.source.tag, SOURCE_VARIANT_PARQUET, "the scan reads Parquet")
    return sd.source._parquet.value().copy()


def _refusal(var bytes: List[UInt8], bound: PlanBoundSources) -> String:
    """The text decoding `bytes` against `bound` raised, or "<decoded>"."""
    try:
        _ = _decode(bytes^, bound)
    except e:
        return String(e)
    return String("<decoded>")


def _envelope(var bytes: List[UInt8]) raises -> WirePlanEnvelope:
    return decode_proto[WirePlanEnvelope](bytes^)


def _has(bytes: List[UInt8], text: String) -> Bool:
    """Whether the bytes of `text` occur anywhere in `bytes`."""
    var needle = text.as_bytes()
    var n = len(needle)
    for i in range(len(bytes) - n + 1):
        var hit = True
        for j in range(n):
            if bytes[i + j] != needle[j]:
                hit = False
                break
        if hit:
            return True
    return False


# =============================================================================
# Round trips
# =============================================================================


def test_a_bound_object_store_scan_round_trips() raises:
    var plan = _bound_scan(String("trips"))
    var bytes = plan_to_bytes(plan)
    var env = _envelope(bytes.copy())
    ref wire = env.plan.value().scan[0].source.value().parquet.value()
    assert_equal(wire.bound_source.value(), "trips", "the scan carries the name")
    assert_false(wire.fs_is_local, "a bound scan is not a local file")
    assert_equal(len(wire.paths), 2)
    assert_equal(wire.paths[0], "t/a.parquet")
    assert_equal(wire.paths[1], "t/b.parquet")
    assert_false(_has(bytes, String("lake")), "the bytes name no bucket")
    assert_true(_has(bytes, String("trips")), "the bytes name the source")

    var back = _decode(bytes.copy(), _table(String("trips"), _lake()))
    assert_equal(String(back), String(plan), "the decoded plan renders the same")
    assert_equal(back.structural_hash(), plan.structural_hash())
    var p = _parquet_of(back)
    assert_equal(p.bound_source, "trips")
    assert_equal(len(p.paths), 2)
    assert_equal(p.paths[0], "t/a.parquet")
    assert_equal(p.paths[1], "t/b.parquet")
    assert_equal(p.fs_descriptor.scheme, FS_SCHEME_S3)
    assert_equal(p.fs_descriptor.bucket, "lake")
    assert_equal(p.fs_descriptor.node_id, 3)
    var again = plan_to_bytes(back)
    assert_equal(len(again), len(bytes), "encoded again: the same length")
    for i in range(len(bytes)):
        assert_equal(again[i], bytes[i], "encoded again: byte " + String(i))


def test_the_binding_decides_the_store_and_the_bucket() raises:
    var bytes = plan_to_bytes(_bound_scan(String("trips")))
    var box = FsDescriptorPod.cloud(FS_SCHEME_AZURE, String("box"), 7)
    var p = _parquet_of(_decode(bytes^, _table(String("trips"), box)))
    assert_equal(p.fs_descriptor.scheme, FS_SCHEME_AZURE)
    assert_equal(p.fs_descriptor.bucket, "box")
    assert_equal(p.fs_descriptor.node_id, 7)
    assert_equal(p.bound_source, "trips")


def test_a_bound_name_is_found_without_regard_to_case() raises:
    var bytes = plan_to_bytes(_bound_scan(String("Trips")))
    var p = _parquet_of(_decode(bytes^, _table(String("trips"), _lake())))
    assert_equal(p.bound_source, "Trips", "the name is kept as the plan wrote it")
    assert_equal(p.fs_descriptor.bucket, "lake")


def test_a_bound_scan_with_partition_columns_round_trips() raises:
    var pcols = List[Field]()
    pcols.append(Field("year", ArrowType.INT64, False))
    var pvals = List[List[String]]()
    pvals.append([String("2027")])
    pvals.append([String("2028")])
    var source = ParquetSource.partitioned(
        [String("t/year=2027/a.parquet"), String("t/year=2028/b.parquet")],
        _schema(),
        pcols^,
        pvals^,
    ).with_fs_descriptor(_lake())
    source.bound_source = String("trips")
    var plan = LogicalPlan.scan_from_source(SourceVariant(source^), _schema())
    var back = _decode(plan_to_bytes(plan), _table(String("trips"), _lake()))
    assert_equal(String(back), String(plan))
    var p = _parquet_of(back)
    assert_equal(len(p.partition_cols), 1)
    assert_equal(p.partition_cols[0].name, "year")
    assert_equal(len(p.partition_values), 2)
    assert_equal(p.partition_values[0][0], "2027")
    assert_equal(p.partition_values[1][0], "2028")
    assert_equal(p.bound_source, "trips")
    assert_false(p.hive_dir_scan)


# =============================================================================
# Refusals
# =============================================================================


def test_an_unbound_name_is_refused_by_name() raises:
    var t = PlanBoundSources()
    t.add(String("orders"), _lake())
    t.add(String("fares"), _lake())
    assert_equal(
        _refusal(plan_to_bytes(_bound_scan(String("trips"))), t),
        String(BIND_NAME_UNBOUND)
        + ": no source is bound to 'trips'; bound names: fares, orders;"
        + " bind the name first",
    )


def test_a_decode_with_no_bindings_refuses_a_bound_scan() raises:
    var message = String("<decoded>")
    try:
        _ = plan_from_bytes(plan_to_bytes(_bound_scan(String("trips"))))
    except e:
        message = String(e)
    assert_equal(
        message,
        String(BIND_NAME_UNBOUND)
        + ": no source is bound to 'trips'; no name is bound; bind the name"
        + " first",
    )


def test_an_optimized_plan_cannot_carry_a_bound_scan() raises:
    var message = String("<encoded>")
    try:
        _ = optimized_plan_to_bytes(_bound_scan(String("trips")), List[UdfRef]())
    except e:
        message = String(e)
    assert_equal(
        message,
        String(BIND_NAME_UNBOUND)
        + ": no source is bound to 'trips'; no name is bound; bind the name"
        + " first",
    )


def test_a_bound_scan_that_claims_the_local_file_system_is_malformed() raises:
    var env = _envelope(plan_to_bytes(_bound_scan(String("trips"))))
    env.plan.value().scan[0].source.value().parquet.value().fs_is_local = True
    var text = _refusal(encode_proto(env), _table(String("trips"), _lake()))
    assert_equal(
        text,
        String(PLAN_WIRE_MALFORMED)
        + ": WireParquetSource names the bound source 'trips' and claims the"
        + " local file system; a bound source is read through its own store",
    )


def test_a_reader_that_skips_the_name_refuses_the_scan() raises:
    var env = _envelope(plan_to_bytes(_bound_scan(String("trips"))))
    env.plan.value().scan[0].source.value().parquet.value().bound_source = None
    var text = _refusal(encode_proto(env), _table(String("trips"), _lake()))
    assert_equal(
        text,
        String(PLAN_WIRE_UNSUPPORTED_REMOTE_FS)
        + ": decoded WireParquetSource claims a non-local filesystem",
    )


def test_a_lazy_hive_scan_is_refused_with_or_without_a_name() raises:
    var source = ParquetSource(String("t"), _schema())
    source.hive_dir_scan = True
    source.bound_source = String("trips")
    var plan = LogicalPlan.scan_from_source(SourceVariant(source^), _schema())
    var encoded = String("<encoded>")
    try:
        _ = plan_to_bytes(plan)
    except e:
        encoded = String(e)
    assert_equal(
        encoded,
        String(PLAN_WIRE_UNSUPPORTED_HIVE_PARQUET)
        + ": 't' is a Hive-partitioned scan (hive_dir_scan=True,"
        + " hive_predicate=False). The partition PREDICATE is a"
        + " PartitionPredicatePod with no message arm yet.",
    )

    var env = _envelope(plan_to_bytes(_bound_scan(String("trips"))))
    env.plan.value().scan[0].source.value().parquet.value().hive_dir_scan = True
    var decoded = _refusal(encode_proto(env), _table(String("trips"), _lake()))
    assert_equal(
        decoded,
        String(PLAN_WIRE_UNSUPPORTED_HIVE_PARQUET)
        + ": decoded WireParquetSource claims Hive state the wire cannot carry",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

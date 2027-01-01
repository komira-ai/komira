# The source and render calls of libkomira on values: a Parquet file bound by
# name, a bound source read by a plan, the CSV, JSON and Parquet descriptions
# of a file, a plan rendered as text, plans answered and written, and plans
# refused with their step.
#
# The file loads the built libkomira and links no engine: a session is opened
# on it (`SoSession`), and a refusal is the session's last error, its status,
# step, code and message. A bound source is read back as the
# `WireParquetSource` bytes komira_bound_source answers, and a plan that scans
# it carries those bytes as its scan source. Every file is written under the
# test's scratch directory.
#
# What each test proves, through libkomira:
#   * test_bind_source_adds_a_source_found_without_regard_to_case:
#     komira_bind_source of a local Parquet path adds a source that
#     komira_bound_source answers for `two` and `TWO` alike (local, one path),
#     whose columns are the footer's (`i64`, `s`); a name nothing bound is
#     refused as BIND_NAME_UNBOUND, before and after the bind.
#   * test_bind_source_refusals_bind_nothing: a missing file and a file that is
#     not Parquet are each refused (status -3, step bind) and leave the name
#     unbound.
#   * test_a_bound_source_is_what_a_plan_reads: a plan whose scan carries the
#     bytes of a bound source reads it: its scan answers the three-row file's
#     3 rows, and a filter on `k > 1` over the upper-case name keeps 2 and 3.
#   * test_glob_binds_every_matching_file: a glob binds every file it matches
#     (a plan's scan answers 6 rows over two such files) and a name bound to
#     one of them alone reads 3.
#   * test_glob_matching_nothing_is_refused: a glob that matches nothing is
#     refused by name, `PARQUET_GLOB_NO_MATCH: no file matches '<glob>'`, at
#     step bind, with nothing bound.
#   * test_parquet_schema_bytes: komira_parquet_schema carries the footer's
#     column names, and a missing file is refused at step bind.
#   * test_csv_binding: komira_csv_binding names the path and the CSV kind,
#     gives the same bytes twice, and changes with each of delimiter, header
#     and all_varchar.
#   * test_csv_binding_of_skip_zero_is_the_binding_without_skip:
#     komira_csv_binding_with_skip at skip 0 is the binding without skip, and
#     at skip 1 the binding names "skip" once more and differs.
#   * test_csv_binding_missing_file: a missing file is refused (status -3, step
#     bind).
#   * test_json_binding: komira_json_binding names the path and the JSON kind,
#     and a missing file is refused at step bind.
#   * test_json_array_file_binding_says_format_array: the binding of a file of
#     one array of records names the format "array"; a JSON Lines file's does
#     not name a format.
#   * test_a_malformed_array_file_is_refused_naming_the_problem: an array file
#     that stops short is refused by komira_json_binding with a message naming
#     `json array:`.
#   * test_plan_render: komira_plan_render prints a plan as the text of its
#     scan: its path, its kind `komira.orc(orders` and its file.
#   * test_plan_render_refuses_garbage: bytes that are not a plan are refused
#     (status -3, no step).
#   * test_plan_result_answers_a_plan_with_its_rows: a plan run on the door
#     answers the rows and the schema of a filtered, ordered scan (2 and 3).
#   * test_plan_result_of_no_rows_keeps_the_schema: an answer of no rows is one
#     batch of no rows with the plan's schema.
#   * test_plan_result_outlives_its_session: the answer is whole after its
#     session is freed.
#   * test_a_plan_answers_the_literal_rows_of_a_sort_and_an_aggregate: a
#     descending sort of the rows with k >= 2 answers 3 then 2, and a
#     count/min/max aggregate answers 3, 1, 3.
#   * test_a_plan_write_writes_the_bytes_of_its_format: a plan with a write
#     target writes the bytes of its format (CSV `k\n2\n3\n`, the same gzipped,
#     JSON lines `{"k":2}\n{"k":3}\n`), each answering the NOT NULL INT64
#     `Count` of 2.
#   * test_no_plan_holds_a_sql_statement: the bytes of SQL text and garbage
#     bytes are refused at decode (no step); a plan that writes Parquet
#     answers its Count; a plan whose file was removed after it was built is
#     refused at lower (step lower).
from std.os import makedirs, remove
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from arrow.table import Table
from arrow.write_target import (
    WCOMP_GZIP,
    WCOMP_SNAPPY,
    WCOMP_UNCOMPRESSED,
    WFMT_CSV,
    WFMT_JSONL,
    WFMT_PARQUET,
    WriteTarget,
)
from compression.compression_codecs import Gzip
from komira_so_door import SoRefusal
from komira_so_session import COMMA, KOMIRA_BIND_SESSION, SoSession
from parquet_footers.parquet_files import PARQUET_GLOB_NO_MATCH
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_expr.agg_expr import AGG_COUNT, AGG_MAX, AGG_MIN, AggExpr
from plan_expr.expr import BIN_GE, BIN_GT, Expr
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import AggExprArray, ExprArray, LogicalPlan
from plan_proto.bound_source import (
    WireBoundSource,
    WireFileSource,
    WireSourceAccess,
)
from plan_proto.plan import WireParquetSource, WirePlan, WirePlanEnvelope
from plan_wire import (
    BIND_NAME_UNBOUND,
    plan_to_bytes,
    plan_to_bytes_with_write_target,
)
from proto_codec import decode_proto, encode_proto
from runtime_paths import test_tmpdir
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SourceVariant

comptime PARQUET = "two_columns.parquet"
# The statuses and steps of komira.h (src/so/abi/komira.tsv): KOMIRA_ERR_ENGINE,
# KOMIRA_STEP_NONE, KOMIRA_STEP_BIND and KOMIRA_STEP_LOWER.
comptime KOMIRA_ERR_ENGINE = -3
comptime KOMIRA_STEP_NONE = 0
comptime KOMIRA_STEP_BIND = 2
comptime KOMIRA_STEP_LOWER = 4
# The step of a plan the library cannot decode, as the message of its refusal
# starts: `decode: <reason>`.
comptime STEP_DECODE = "decode"
# A serialized plan: one scan of "/data/orders.orc" (the plan wire's frozen
# scan example).
comptime SCAN_PLAN_HEX = "080412a903124c0a200a0161100518052000280030003a00400450005a04756e6974620563656e74730a130a0162100518052001280030003a00400450000a130a0173100d18002001280030003a004004500022d8020af90112f60108c0c2d2f703120a6b6f6d6972612e6f72631a066f7264657273221b0a0a6861735f666f6f74657210051a00200129000000000000000022250a047061746810011a102f646174612f6f72646572732e6f72632000290000000000000000221d0a0c7374726970655f636f756e7410021a0020072900000000000000002a4c0a200a0161100518052000280030003a00400450005a04756e6974620563656e74730a130a0162100518052001280030003a00400450000a130a0173100d18002001280030003a004004500030effdb6f50d38cef5b7f70f420a0803103f180120012801500258d285d8cc04600180010068007008780010011a4c0a200a0161100518052000280030003a00400450005a04756e6974620563656e74730a130a0162100518052001280030003a00400450000a130a0173100d18002001280030003a0040045000200030004000480050015800"


def _count(haystack: List[UInt8], needle: String) -> Int:
    """How many times `needle`'s bytes occur in `haystack`."""
    var nb = needle.as_bytes()
    var found = 0
    for i in range(len(haystack) - len(nb) + 1):
        var ok = True
        for j in range(len(nb)):
            if haystack[i + j] != nb[j]:
                ok = False
                break
        if ok:
            found += 1
    return found


def _contains(haystack: List[UInt8], needle: String) -> Bool:
    var nb = needle.as_bytes()
    var n = len(nb)
    if n == 0:
        return True
    if len(haystack) < n:
        return False
    for i in range(len(haystack) - n + 1):
        var ok = True
        for j in range(n):
            if haystack[i + j] != nb[j]:
                ok = False
                break
        if ok:
            return True
    return False


def _hex_value(c: UInt8) -> Int:
    if c >= UInt8(ord("0")) and c <= UInt8(ord("9")):
        return Int(c) - ord("0")
    return Int(c) - ord("a") + 10


def _from_hex(hex: String) -> List[UInt8]:
    var b = hex.as_bytes()
    var out = List[UInt8]()
    var i = 0
    while i + 1 < len(b):
        out.append(UInt8(_hex_value(b[i]) * 16 + _hex_value(b[i + 1])))
        i += 2
    return out^


def _write(name: String, text: String) raises -> String:
    var path = test_tmpdir() + "/" + name
    with open(path, "w") as f:
        f.write(text)
    return path^


def _local_source(path: String) raises -> List[UInt8]:
    """The bytes of a WireBoundSource naming the local files `path`."""
    var files = WireFileSource(path, Optional[WireSourceAccess](), False)
    return encode_proto(WireBoundSource(1, Optional[WireFileSource](files^)))


def _bind(mut s: SoSession, name: String, path: String) raises:
    s.bind_source(name, _local_source(path), KOMIRA_BIND_SESSION)


def _assert_refused_at_bind(refusal: SoRefusal) raises:
    """`refusal` is komira_bind_source's, komira_*_binding's or
    komira_parquet_schema's: an engine refusal at step bind."""
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    assert_equal(refusal.step, KOMIRA_STEP_BIND)


def _assert_unbound(mut s: SoSession, name: String) raises:
    """No source `name` is bound: komira_bound_source refuses it as
    BIND_NAME_UNBOUND, naming it."""
    var refusal = s.bound_source_refusal(name)
    _assert_refused_at_bind(refusal)
    assert_true(
        refusal.message.startswith(
            String(BIND_NAME_UNBOUND) + ": no source is bound to '" + name + "'"
        ),
        refusal.message,
    )


def _template(path: String) raises -> LogicalPlan:
    """A scan of the file `path` of one INT64 column `k`."""
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    var schema = sb.build()
    return LogicalPlan.scan_from_source(
        SourceVariant(ParquetSource(path, schema.copy())), schema^
    )


def _plan_over(path: String) raises -> LogicalPlan:
    return _template(path)


def _walk_scans(mut w: WirePlan, mut s: SoSession, name: String) raises:
    """Every scan of the wire plan `w`, at any depth under a filter, project,
    aggregate, sort, limit, distinct or union, given the WireParquetSource
    komira_bound_source answers for `name`, or, when `name` is empty, for the
    name the scan's template path holds. A scan under any other node keeps its
    template path, which no file has, so the plan is refused."""
    for i in range(len(w.scan)):
        var bound = name.copy()
        if len(bound.as_bytes()) == 0:
            bound = w.scan[i].source.value().parquet.value().paths[0].copy()
        w.scan[i].source.value().parquet = Optional(
            decode_proto[WireParquetSource](s.bound_source(bound))
        )
    for i in range(len(w.filter)):
        for j in range(len(w.filter[i].child)):
            _walk_scans(w.filter[i].child[j], s, name)
    for i in range(len(w.project)):
        for j in range(len(w.project[i].child)):
            _walk_scans(w.project[i].child[j], s, name)
    for i in range(len(w.aggregate)):
        for j in range(len(w.aggregate[i].child)):
            _walk_scans(w.aggregate[i].child[j], s, name)
    for i in range(len(w.sort)):
        for j in range(len(w.sort[i].child)):
            _walk_scans(w.sort[i].child[j], s, name)
    for i in range(len(w.limit)):
        for j in range(len(w.limit[i].child)):
            _walk_scans(w.limit[i].child[j], s, name)
    for i in range(len(w.distinct)):
        for j in range(len(w.distinct[i].child)):
            _walk_scans(w.distinct[i].child[j], s, name)
    for i in range(len(w.union_all)):
        for j in range(len(w.union_all[i].children)):
            _walk_scans(w.union_all[i].children[j], s, name)


def _bound(
    mut s: SoSession, name: String, var plan: LogicalPlan
) raises -> List[UInt8]:
    """The bytes of `plan`, whose scans read the source bound as `name`: each
    scan's source is the WireParquetSource komira_bound_source answers."""
    var env = decode_proto[WirePlanEnvelope](plan_to_bytes(plan))
    _walk_scans(env.plan.value(), s, name)
    return encode_proto(env)


def _scan(mut s: SoSession, name: String) raises -> List[UInt8]:
    """A scan of the source bound as `name`."""
    return _bound(s, name, _template(String("template.parquet")))


def _k_over(var child: LogicalPlan, op: UInt8, bound: Int) -> LogicalPlan:
    """`child` filtered to the rows whose `k` compares to `bound` by `op`."""
    return LogicalPlan.filter(
        Expr.binary(
            op, Expr.col_ref("k"), Expr.literal(ScalarValue.from_int(bound))
        ),
        child^,
    )


def _sorted_by_k(var child: LogicalPlan, descending: Bool) -> LogicalPlan:
    var keys = List[String]()
    keys.append(String("k"))
    var order = List[Bool]()
    order.append(descending)
    return LogicalPlan.sort(keys^, order^, child^)


def _count_rows(result: Table) raises -> Int:
    var rows = 0
    for b in range(result.num_chunks()):
        rows += result.chunk(b).num_rows()
    return rows


def test_bind_source_adds_a_source_found_without_regard_to_case() raises:
    var s = SoSession.open()
    var unbound = s.bound_source_refusal(String("t"))
    _assert_refused_at_bind(unbound)
    assert_equal(
        unbound.message,
        String(BIND_NAME_UNBOUND)
        + ": no source is bound to 't'; no name is bound; bind the name first",
    )
    _bind(s, String("Two"), String(PARQUET))
    var lower = decode_proto[WireParquetSource](s.bound_source(String("two")))
    var upper = decode_proto[WireParquetSource](s.bound_source(String("TWO")))
    assert_equal(len(lower.paths), 1)
    assert_equal(len(upper.paths), 1)
    assert_true(lower.fs_is_local)
    assert_true(upper.fs_is_local)
    assert_equal(len(upper.schema.value().fields), 2)
    assert_equal(upper.schema.value().fields[0].name, String("i64"))
    assert_equal(upper.schema.value().fields[1].name, String("s"))
    _assert_unbound(s, String("other"))


def test_bind_source_refusals_bind_nothing() raises:
    var s = SoSession.open()
    _assert_refused_at_bind(
        s.bind_source_refusal(
            String("gone"), _local_source(String("/no/such/file.parquet"))
        )
    )
    _assert_unbound(s, String("gone"))
    var notpq = _write(String("not_parquet.parquet"), String("this is text"))
    _assert_refused_at_bind(
        s.bind_source_refusal(String("text"), _local_source(notpq))
    )
    _assert_unbound(s, String("text"))


def _three_row_parquet(path: String) raises -> String:
    """A Parquet file at `path` of one INT64 column `k` holding 1, 2 and 3."""
    var arr = PrimitiveArray[DType.int64].allocate(3)
    for i in range(3):
        arr.set(i, Scalar[DType.int64](i + 1))
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](arr))
    var bytes = write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path


def test_a_bound_source_is_what_a_plan_reads() raises:
    var s = SoSession.open()
    _bind(
        s,
        String("Three"),
        _three_row_parquet(test_tmpdir() + "/three_rows.parquet"),
    )
    var counted = s.door.run(_scan(s, String("three")))
    assert_equal(_count_rows(counted), 3)
    var rows = s.door.run(
        _bound(
            s,
            String("THREE"),
            _k_over(_template(String("template.parquet")), BIN_GT, 1),
        )
    )
    assert_equal(rows.num_chunks(), 1)
    assert_equal(rows.chunk(0).num_rows(), 2)
    var k = rows.chunk(0).column_at(0).as_primitive[DType.int64]()
    assert_equal(k.get(0) + k.get(1), Int64(5))


def test_glob_binds_every_matching_file() raises:
    var dir = test_tmpdir() + "/glob_two"
    makedirs(dir, exist_ok=True)
    _ = _three_row_parquet(dir + "/a.parquet")
    _ = _three_row_parquet(dir + "/b.parquet")
    var s = SoSession.open()
    _bind(s, String("both"), dir + "/*.parquet")
    assert_equal(_count_rows(s.door.run(_scan(s, String("both")))), 6)
    _bind(s, String("one"), dir + "/a.parquet")
    assert_equal(_count_rows(s.door.run(_scan(s, String("one")))), 3)


def test_glob_matching_nothing_is_refused() raises:
    var dir = test_tmpdir() + "/glob_none"
    makedirs(dir, exist_ok=True)
    var s = SoSession.open()
    var glob = dir + "/*.parquet"
    var refusal = s.bind_source_refusal(String("none"), _local_source(glob))
    assert_equal(
        refusal.message,
        String(PARQUET_GLOB_NO_MATCH) + ": no file matches '" + glob + "'",
    )
    _assert_refused_at_bind(refusal)
    _assert_unbound(s, String("none"))


def test_parquet_schema_bytes() raises:
    var s = SoSession.open()
    var bytes = s.door.parquet_schema(String(PARQUET))
    assert_true(len(bytes) > 0)
    assert_true(_contains(bytes, String("i64")))
    _assert_refused_at_bind(
        s.parquet_schema_refusal(String("/no/such/file.parquet"))
    )


def test_csv_binding() raises:
    var s = SoSession.open()
    var path = _write(String("t.csv"), String("a,b\n1,x\n2,y\n"))
    var base = s.csv_binding(path, COMMA, True, False)
    assert_true(len(base) > 0)
    assert_true(_contains(base, path))
    assert_true(_contains(base, String("komira.csv")))
    var again = s.csv_binding(path, COMMA, True, False)
    assert_true(again == base)
    # Each option changes what the cells mean, so each changes the bytes.
    assert_false(s.csv_binding(path, UInt8(ord(";")), True, False) == base)
    assert_false(s.csv_binding(path, COMMA, False, False) == base)
    assert_false(s.csv_binding(path, COMMA, True, True) == base)


def test_csv_binding_of_skip_zero_is_the_binding_without_skip() raises:
    # The same file at skip 0 and 1: the skip-1 binding names "skip" once more (the param),
    # whatever the scratch path holds.
    var s = SoSession.open()
    var path = _write(String("plain_dialect.csv"), String("a,b\n1,x\n2,y\n"))
    var base = s.csv_binding(path, COMMA, True, False)
    assert_true(s.csv_binding_with_skip(path, 0, COMMA, True, False) == base)
    # A non-zero skip is part of the scan's identity.
    # At skip 1 the file's first record is the header, so it reads either way.
    var skipped = s.csv_binding_with_skip(path, 1, COMMA, True, False)
    assert_equal(
        _count(skipped, String("skip")), _count(base, String("skip")) + 1
    )
    assert_false(s.csv_binding_with_skip(path, 1, COMMA, True, False) == base)


def test_csv_binding_missing_file() raises:
    var s = SoSession.open()
    _assert_refused_at_bind(
        s.csv_binding_refusal(String("/no/such/file.csv"), COMMA, True, False)
    )


def test_json_binding() raises:
    var s = SoSession.open()
    var path = _write(
        String("t.jsonl"), String('{"a":1,"b":"x"}\n{"a":2,"b":"y"}\n')
    )
    var bytes = s.json_binding(path)
    assert_true(len(bytes) > 0)
    assert_true(_contains(bytes, path))
    assert_true(_contains(bytes, String("komira.json")))
    _assert_refused_at_bind(
        s.json_binding_refusal(String("/no/such/file.jsonl"))
    )


def test_json_array_file_binding_says_format_array() raises:
    var s = SoSession.open()
    var arr = _write(
        String("t_arr.json"), String('[{"a":1,"b":"x"},{"a":2,"b":"y"}]')
    )
    var bytes = s.json_binding(arr)
    assert_true(_contains(bytes, String("komira.json")))
    assert_true(_contains(bytes, String("format")))
    assert_true(_contains(bytes, String("array")))
    var lines = _write(
        String("t_lines.jsonl"), String('{"a":1,"b":"x"}\n{"a":2,"b":"y"}\n')
    )
    assert_false(_contains(s.json_binding(lines), String("format")))


def test_a_malformed_array_file_is_refused_naming_the_problem() raises:
    var s = SoSession.open()
    var bad = _write(String("t_bad.json"), String('[{"a":1},'))
    var refusal = s.json_binding_refusal(bad)
    assert_true(
        refusal.message.find("json array:").or_else(-1) >= 0, refusal.message
    )


def test_plan_render() raises:
    var s = SoSession.open()
    var text = s.plan_render(_from_hex(String(SCAN_PLAN_HEX)))
    assert_true(text.startswith('Scan(path="orders"'))
    assert_true("komira.orc(orders" in text)
    assert_true("path=/data/orders.orc" in text)


def test_plan_render_refuses_garbage() raises:
    var s = SoSession.open()
    var garbage = List[UInt8]()
    garbage.append(UInt8(0xFF))
    garbage.append(UInt8(0xFF))
    garbage.append(UInt8(0xFF))
    var refusal = s.plan_render_refusal(garbage)
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    assert_equal(refusal.step, KOMIRA_STEP_NONE)


def test_plan_result_answers_a_plan_with_its_rows() raises:
    var path = _three_row_parquet(test_tmpdir() + "/plan_rows.parquet")
    var s = SoSession.open()
    var result = s.door.run(
        plan_to_bytes(
            _sorted_by_k(_k_over(_plan_over(path), BIN_GT, 1), False)
        )
    )
    assert_equal(result.schema().num_columns(), 1)
    assert_equal(result.schema().field_name(0), String("k"))
    assert_equal(result.num_chunks(), 1)
    assert_equal(result.chunk(0).num_rows(), 2)
    var k = result.chunk(0).column_at(0).as_primitive[DType.int64]()
    assert_equal(k.get(0), Int64(2))
    assert_equal(k.get(1), Int64(3))


def test_plan_result_of_no_rows_keeps_the_schema() raises:
    var path = _three_row_parquet(test_tmpdir() + "/plan_none.parquet")
    var s = SoSession.open()
    var result = s.door.run(
        plan_to_bytes(_k_over(_plan_over(path), BIN_GT, 9))
    )
    assert_equal(result.schema().num_columns(), 1)
    assert_equal(result.schema().field_name(0), String("k"))
    assert_equal(result.num_chunks(), 1)
    assert_equal(result.chunk(0).num_rows(), 0)


def test_plan_result_outlives_its_session() raises:
    var path = _three_row_parquet(test_tmpdir() + "/plan_after.parquet")
    var s = SoSession.open()
    var result = s.door.run(
        plan_to_bytes(_sorted_by_k(_plan_over(path), False))
    )
    _ = s^
    assert_equal(result.chunk(0).num_rows(), 3)
    var k = result.chunk(0).column_at(0).as_primitive[DType.int64]()
    assert_equal(k.get(0) + k.get(1) + k.get(2), Int64(6))


def _int64_rows(result: Table) raises -> List[List[Int64]]:
    """Every row of `result` as its INT64 values, in answer order."""
    var rows = List[List[Int64]]()
    for b in range(result.num_chunks()):
        ref batch = result.chunk(b)
        for r in range(batch.num_rows()):
            var row = List[Int64]()
            for c in range(batch.num_columns()):
                row.append(batch.column_at(c).as_primitive[DType.int64]().get(r))
            rows.append(row^)
    return rows^


def _assert_count(result: Table, rows: Int) raises:
    """`result` is one batch of one row: the NOT NULL INT64 `Count`."""
    assert_equal(result.num_chunks(), 1)
    assert_equal(result.schema().num_columns(), 1)
    assert_equal(result.schema().field_name(0), String("Count"))
    assert_true(not result.schema().field_nullable(0), "Count is NOT NULL")
    var got = _int64_rows(result)
    assert_equal(len(got), 1)
    assert_equal(got[0][0], Int64(rows))


def _read_bytes(path: String) raises -> List[UInt8]:
    var fh = open(path, "r")
    var bytes = fh.read_bytes()
    fh^.close()
    return bytes^


def _text(bytes: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(bytes))


def test_a_plan_answers_the_literal_rows_of_a_sort_and_an_aggregate() raises:
    var path = _three_row_parquet(test_tmpdir() + "/plan_three.parquet")
    var fresh = SoSession.open()
    var sorted = _int64_rows(
        fresh.door.run(
            plan_to_bytes(
                _sorted_by_k(_k_over(_plan_over(path), BIN_GE, 2), True)
            )
        )
    )
    assert_equal(len(sorted), 2)
    assert_equal(sorted[0][0], Int64(3))
    assert_equal(sorted[1][0], Int64(2))
    var aggregates = AggExprArray()
    aggregates.append(
        AggExpr(AGG_COUNT, Optional[Expr](), Optional[String](String("n")))
    )
    aggregates.append(
        AggExpr(
            AGG_MIN,
            Optional[Expr](Expr.col_ref("k")),
            Optional[String](String("lo")),
        )
    )
    aggregates.append(
        AggExpr(
            AGG_MAX,
            Optional[Expr](Expr.col_ref("k")),
            Optional[String](String("hi")),
        )
    )
    var agg = _int64_rows(
        fresh.door.run(
            plan_to_bytes(
                LogicalPlan.aggregate(ExprArray(), aggregates^, _plan_over(path))
            )
        )
    )
    assert_equal(len(agg), 1)
    assert_equal(agg[0][0], Int64(3))
    assert_equal(agg[0][1], Int64(1))
    assert_equal(agg[0][2], Int64(3))


def _query(path: String) raises -> LogicalPlan:
    """`k` of the rows of the file `path` with `k >= 2`, in order."""
    return _sorted_by_k(_k_over(_plan_over(path), BIN_GE, 2), False)


def test_a_plan_write_writes_the_bytes_of_its_format() raises:
    var path = _three_row_parquet(
        test_tmpdir() + "/plan_write_bytes_src.parquet"
    )
    var csv = test_tmpdir() + "/plan_write_by_plan_csv"
    var csv_gz = test_tmpdir() + "/plan_write_by_plan_csv_gz"
    var jsonl = test_tmpdir() + "/plan_write_by_plan_jsonl"
    var fresh = SoSession.open()
    _assert_count(
        fresh.door.run(
            plan_to_bytes_with_write_target(
                _query(path), WriteTarget(csv, WFMT_CSV, WCOMP_UNCOMPRESSED)
            )
        ),
        2,
    )
    assert_equal(_text(_read_bytes(csv)), String("k\n2\n3\n"))
    _assert_count(
        fresh.door.run(
            plan_to_bytes_with_write_target(
                _query(path), WriteTarget(csv_gz, WFMT_CSV, WCOMP_GZIP)
            )
        ),
        2,
    )
    var gz = _read_bytes(csv_gz)
    assert_equal(gz[0], UInt8(0x1F))
    assert_equal(gz[1], UInt8(0x8B))
    assert_equal(_text(Gzip[6].decompress(Span(gz), 6)), String("k\n2\n3\n"))
    _assert_count(
        fresh.door.run(
            plan_to_bytes_with_write_target(
                _query(path),
                WriteTarget(jsonl, WFMT_JSONL, WCOMP_UNCOMPRESSED),
            )
        ),
        2,
    )
    assert_equal(_text(_read_bytes(jsonl)), String('{"k":2}\n{"k":3}\n'))


def test_no_plan_holds_a_sql_statement() raises:
    var path = _three_row_parquet(test_tmpdir() + "/plan_no_sql.parquet")
    var s = SoSession.open()
    var text = List[UInt8]()
    for b in String("SELECT 1 AS n").as_bytes():
        text.append(b)
    var decode = s.door.refusal(text)
    assert_true(
        decode.message.startswith(String(STEP_DECODE) + ": "), decode.message
    )
    assert_equal(decode.step, KOMIRA_STEP_NONE)
    var garbage: List[UInt8] = [0xFF, 0x00]
    decode = s.door.refusal(garbage)
    assert_true(
        decode.message.startswith(String(STEP_DECODE) + ": "), decode.message
    )
    assert_equal(decode.step, KOMIRA_STEP_NONE)
    var out = test_tmpdir() + "/plan_no_sql_out.parquet"
    _assert_count(
        s.door.run(
            plan_to_bytes_with_write_target(
                _plan_over(path), WriteTarget(out, WFMT_PARQUET, WCOMP_SNAPPY)
            )
        ),
        3,
    )
    var doomed = plan_to_bytes(_plan_over(path))
    remove(path)
    var lower = s.door.refusal(doomed)
    assert_true(lower.message.startswith("lower: "), lower.message)
    assert_equal(lower.step, KOMIRA_STEP_LOWER)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

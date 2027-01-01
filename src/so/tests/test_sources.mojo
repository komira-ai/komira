# The source and render operations behind the C surface, on values.
#
# Rows: bind_source of a local Parquet path adds a source (found by name
# without regard to case) whose schema is the footer's, and a missing file or a
# file that is not Parquet is refused with nothing bound; a bound source is
# what a plan that scans it reads on the plan door (the three-row file's rows,
# a filter keeping 2 and 3), a glob binds every file it matches (six rows over
# two such files) and a glob that matches nothing is refused by name with
# nothing bound; parquet_schema_bytes carries the footer's column names;
# csv_binding_bytes names the path and the CSV kind, and changes with each of
# delimiter, header and all_varchar; json_binding_bytes names the path and the
# JSON kind, a malformed array file is refused naming the problem, and a
# missing file is refused by both; a plan is rendered as the text of its scan
# (the binding's name, kind and path), and bytes that are not a plan are
# refused; plan_result answers a plan with its rows and schema, an answer of
# no rows as one batch of no rows with the schema, an answer that is still
# whole after its session is dropped, the literal rows of a sort and of an
# aggregate over the three-row file, and writes the bytes of a CSV, a gzipped
# CSV and a JSON Lines file; no plan, refused at decode or lower, answered or
# written, holds a SQL statement (what plan_result answers through the C calls
# is held on libkomira itself, by //src/tests/helpers/komira_so_door's
# test_plan_result).
from std.os import makedirs, remove
from std.testing import assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, Schema, SchemaBuilder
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
from plan_wire import plan_to_bytes, plan_to_bytes_with_write_target
from proto_codec import encode_proto
from runtime_paths import test_tmpdir
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SourceVariant
from sdk_exec.arrow_result import ArrowResult

from so import (
    KOMIRA_BIND_SESSION,
    STEP_DECODE,
    Session,
    bind_source,
    csv_binding_bytes,
    json_binding_bytes,
    parquet_schema_bytes,
    plan_render_text,
    plan_result,
)

comptime PARQUET = "src/so/tests/fixtures/two_columns.parquet"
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


def _bind(mut s: Session, name: String, path: String) raises:
    bind_source(s, name, _local_source(path), KOMIRA_BIND_SESSION)


def _scan_schema(source: ParquetSource) -> Schema:
    """The columns a scan of `source` yields: the files' data columns, then
    the Hive partition columns."""
    var data = source.schema()
    var sb = SchemaBuilder()
    for i in range(data.num_columns()):
        sb.add_field(data.field_at_unchecked(i))
    for i in range(len(source.partition_cols)):
        sb.add_field(source.partition_cols[i].copy())
    return sb.build()


def _scan(s: Session, name: String) raises -> LogicalPlan:
    """A scan of the source bound as `name`."""
    var source = s.bound_sources.source_of(name)
    var schema = _scan_schema(source)
    return LogicalPlan.scan_from_source(SourceVariant(source^), schema^)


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


def _count_rows(result: ArrowResult) -> Int:
    var rows = 0
    for b in range(len(result.batches)):
        rows += result.batches[b].num_rows()
    return rows


def test_bind_source_adds_a_source_found_without_regard_to_case() raises:
    var s = Session()
    assert_false(s.bound_sources.has("t"))
    _bind(s, String("Two"), String(PARQUET))
    assert_true(s.bound_sources.has("two"))
    assert_true(s.bound_sources.has("TWO"))
    assert_false(s.bound_sources.has("other"))
    var schema = s.bound_sources.source_of("two").schema()
    assert_equal(schema.num_columns(), 2)
    assert_equal(schema.field_at_unchecked(0).name, String("i64"))
    assert_equal(schema.field_at_unchecked(1).name, String("s"))


def test_bind_source_refusals_bind_nothing() raises:
    var s = Session()
    var raised = False
    try:
        _bind(s, String("gone"), String("/no/such/file.parquet"))
    except:
        raised = True
    assert_true(raised)
    assert_false(s.bound_sources.has("gone"))
    var notpq = _write(String("not_parquet.parquet"), String("this is text"))
    raised = False
    try:
        _bind(s, String("text"), notpq)
    except:
        raised = True
    assert_true(raised)
    assert_false(s.bound_sources.has("text"))


def _three_row_parquet(path: String) raises -> String:
    """A Parquet file at `path` of one INT64 column `k` holding 1, 2 and 3."""
    var arr = PrimitiveArray[DType.int64].allocate(3)
    for i in range(3):
        arr.set(i, Scalar[DType.int64](i + 1))
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](arr^))
    var bytes = write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path


def test_a_bound_source_is_what_a_plan_reads() raises:
    var s = Session()
    _bind(
        s, String("Three"), _three_row_parquet(test_tmpdir() + "/three_rows.parquet")
    )
    var counted = plan_result(s, plan_to_bytes(_scan(s, String("three"))))
    assert_equal(_count_rows(counted), 3)
    var rows = plan_result(
        s, plan_to_bytes(_k_over(_scan(s, String("THREE")), BIN_GT, 1))
    )
    assert_equal(len(rows.batches), 1)
    assert_equal(rows.batches[0].num_rows(), 2)
    var k = rows.batches[0].column_at(0).as_primitive[DType.int64]()
    assert_equal(k.get(0) + k.get(1), Int64(5))


def test_glob_binds_every_matching_file() raises:
    var dir = test_tmpdir() + "/glob_two"
    makedirs(dir, exist_ok=True)
    _ = _three_row_parquet(dir + "/a.parquet")
    _ = _three_row_parquet(dir + "/b.parquet")
    var s = Session()
    _bind(s, String("both"), dir + "/*.parquet")
    assert_equal(
        _count_rows(plan_result(s, plan_to_bytes(_scan(s, String("both"))))), 6
    )
    _bind(s, String("one"), dir + "/a.parquet")
    assert_equal(
        _count_rows(plan_result(s, plan_to_bytes(_scan(s, String("one"))))), 3
    )


def test_glob_matching_nothing_is_refused() raises:
    var dir = test_tmpdir() + "/glob_none"
    makedirs(dir, exist_ok=True)
    var s = Session()
    var glob = dir + "/*.parquet"
    var message = String()
    try:
        _bind(s, String("none"), glob)
    except e:
        message = String(e)
    assert_equal(
        message,
        String(PARQUET_GLOB_NO_MATCH) + ": no file matches '" + glob + "'",
    )
    assert_false(s.bound_sources.has("none"))


def test_parquet_schema_bytes() raises:
    var bytes = parquet_schema_bytes(String(PARQUET))
    assert_true(len(bytes) > 0)
    assert_true(_contains(bytes, String("i64")))
    var raised = False
    try:
        _ = parquet_schema_bytes(String("/no/such/file.parquet"))
    except:
        raised = True
    assert_true(raised)


def test_csv_binding() raises:
    var path = _write(String("t.csv"), String("a,b\n1,x\n2,y\n"))
    var base = csv_binding_bytes(path, UInt8(ord(",")), True, False)
    assert_true(len(base) > 0)
    assert_true(_contains(base, path))
    assert_true(_contains(base, String("komira.csv")))
    var again = csv_binding_bytes(path, UInt8(ord(",")), True, False)
    assert_true(again == base)
    # Each option changes what the cells mean, so each changes the bytes.
    assert_false(csv_binding_bytes(path, UInt8(ord(";")), True, False) == base)
    assert_false(csv_binding_bytes(path, UInt8(ord(",")), False, False) == base)
    assert_false(csv_binding_bytes(path, UInt8(ord(",")), True, True) == base)


def test_csv_binding_of_skip_zero_is_the_binding_without_skip() raises:
    # The same file at skip 0 and 1: the skip-1 binding names "skip" once more (the param),
    # whatever the scratch path holds.
    var path = _write(String("plain_dialect.csv"), String("a,b\n1,x\n2,y\n"))
    var comma = UInt8(ord(","))
    var base = csv_binding_bytes(path, comma, True, False)
    assert_true(csv_binding_bytes(path, comma, True, False, 0) == base)
    # A non-zero skip is part of the scan's identity.
    # At skip 1 the file's first record is the header, so it reads either way.
    var skipped = csv_binding_bytes(path, comma, True, False, 1)
    assert_equal(_count(skipped, String("skip")), _count(base, String("skip")) + 1)
    assert_false(csv_binding_bytes(path, comma, True, False, 1) == base)


def test_csv_binding_missing_file() raises:
    var raised = False
    try:
        _ = csv_binding_bytes(
            String("/no/such/file.csv"), UInt8(ord(",")), True, False
        )
    except:
        raised = True
    assert_true(raised)


def test_json_binding() raises:
    var path = _write(
        String("t.jsonl"), String('{"a":1,"b":"x"}\n{"a":2,"b":"y"}\n')
    )
    var bytes = json_binding_bytes(path)
    assert_true(len(bytes) > 0)
    assert_true(_contains(bytes, path))
    assert_true(_contains(bytes, String("komira.json")))
    var raised = False
    try:
        _ = json_binding_bytes(String("/no/such/file.jsonl"))
    except:
        raised = True
    assert_true(raised)


def test_json_array_file_binding_says_format_array() raises:
    var arr = _write(
        String("t_arr.json"), String('[{"a":1,"b":"x"},{"a":2,"b":"y"}]')
    )
    var bytes = json_binding_bytes(arr)
    assert_true(_contains(bytes, String("komira.json")))
    assert_true(_contains(bytes, String("format")))
    assert_true(_contains(bytes, String("array")))
    var lines = _write(
        String("t_lines.jsonl"), String('{"a":1,"b":"x"}\n{"a":2,"b":"y"}\n')
    )
    assert_false(_contains(json_binding_bytes(lines), String("format")))


def test_a_malformed_array_file_is_refused_naming_the_problem() raises:
    var bad = _write(String("t_bad.json"), String('[{"a":1},'))
    var raised = False
    try:
        _ = json_binding_bytes(bad)
    except e:
        raised = True
        assert_true(String(e).find("json array:").or_else(-1) >= 0, String(e))
    assert_true(raised)


def test_plan_render() raises:
    var text = plan_render_text(_from_hex(String(SCAN_PLAN_HEX)))
    assert_true(text.startswith('Scan(path="orders"'))
    assert_true("komira.orc(orders" in text)
    assert_true("path=/data/orders.orc" in text)


def test_plan_render_refuses_garbage() raises:
    var raised = False
    var garbage = List[UInt8]()
    garbage.append(UInt8(0xFF))
    garbage.append(UInt8(0xFF))
    garbage.append(UInt8(0xFF))
    try:
        _ = plan_render_text(garbage^)
    except:
        raised = True
    assert_true(raised)


def _plan_message(mut s: Session, var bytes: List[UInt8]) -> String:
    """The message `plan_result` raises for `bytes`, or empty when it answers."""
    try:
        _ = plan_result(s, bytes^)
    except e:
        return String(e)
    return String()


def _plan_over(path: String) raises -> LogicalPlan:
    """A scan of the file `path` of one INT64 column `k`."""
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    var schema = sb.build()
    return LogicalPlan.scan_from_source(
        SourceVariant(ParquetSource(path, schema.copy())), schema^
    )


def test_plan_result_answers_a_plan_with_its_rows() raises:
    var path = _three_row_parquet(test_tmpdir() + "/plan_rows.parquet")
    var s = Session()
    var result = plan_result(
        s,
        plan_to_bytes(_sorted_by_k(_k_over(_plan_over(path), BIN_GT, 1), False)),
    )
    assert_equal(result.schema.num_columns(), 1)
    assert_equal(result.schema.field_name(0), String("k"))
    assert_equal(len(result.batches), 1)
    assert_equal(result.batches[0].num_rows(), 2)
    var k = result.batches[0].column_at(0).as_primitive[DType.int64]()
    assert_equal(k.get(0), Int64(2))
    assert_equal(k.get(1), Int64(3))


def test_plan_result_of_no_rows_keeps_the_schema() raises:
    var path = _three_row_parquet(test_tmpdir() + "/plan_none.parquet")
    var s = Session()
    var result = plan_result(
        s, plan_to_bytes(_k_over(_plan_over(path), BIN_GT, 9))
    )
    assert_equal(result.schema.num_columns(), 1)
    assert_equal(result.schema.field_name(0), String("k"))
    assert_equal(len(result.batches), 1)
    assert_equal(result.batches[0].num_rows(), 0)


def test_plan_result_outlives_its_session() raises:
    var path = _three_row_parquet(test_tmpdir() + "/plan_after.parquet")
    var s = Session()
    var result = plan_result(
        s, plan_to_bytes(_sorted_by_k(_plan_over(path), False))
    )
    _ = s^
    assert_equal(result.batches[0].num_rows(), 3)
    var k = result.batches[0].column_at(0).as_primitive[DType.int64]()
    assert_equal(k.get(0) + k.get(1) + k.get(2), Int64(6))


def _int64_rows(result: ArrowResult) raises -> List[List[Int64]]:
    """Every row of `result` as its INT64 values, in answer order."""
    var rows = List[List[Int64]]()
    for b in range(len(result.batches)):
        ref batch = result.batches[b]
        for r in range(batch.num_rows()):
            var row = List[Int64]()
            for c in range(batch.num_columns()):
                row.append(batch.column_at(c).as_primitive[DType.int64]().get(r))
            rows.append(row^)
    return rows^


def _assert_count(result: ArrowResult, rows: Int) raises:
    """`result` is one batch of one row: the NOT NULL INT64 `Count`."""
    assert_equal(len(result.batches), 1)
    assert_equal(result.schema.num_columns(), 1)
    assert_equal(result.schema.field_name(0), String("Count"))
    assert_true(not result.schema.field_nullable(0), "Count is NOT NULL")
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
    var fresh = Session()
    var sorted = _int64_rows(
        plan_result(
            fresh,
            plan_to_bytes(_sorted_by_k(_k_over(_plan_over(path), BIN_GE, 2), True)),
        )
    )
    assert_equal(len(sorted), 2)
    assert_equal(sorted[0][0], Int64(3))
    assert_equal(sorted[1][0], Int64(2))
    var aggregates = AggExprArray()
    aggregates.append(AggExpr(AGG_COUNT, Optional[Expr](), Optional[String](String("n"))))
    aggregates.append(AggExpr(AGG_MIN, Optional[Expr](Expr.col_ref("k")), Optional[String](String("lo"))))
    aggregates.append(AggExpr(AGG_MAX, Optional[Expr](Expr.col_ref("k")), Optional[String](String("hi"))))
    var agg = _int64_rows(
        plan_result(
            fresh,
            plan_to_bytes(
                LogicalPlan.aggregate(ExprArray(), aggregates^, _plan_over(path))
            ),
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
    var path = _three_row_parquet(test_tmpdir() + "/plan_write_bytes_src.parquet")
    var csv = test_tmpdir() + "/plan_write_by_plan_csv"
    var csv_gz = test_tmpdir() + "/plan_write_by_plan_csv_gz"
    var jsonl = test_tmpdir() + "/plan_write_by_plan_jsonl"
    var fresh = Session()
    _assert_count(
        plan_result(
            fresh,
            plan_to_bytes_with_write_target(
                _query(path), WriteTarget(csv, WFMT_CSV, WCOMP_UNCOMPRESSED)
            ),
        ),
        2,
    )
    assert_equal(_text(_read_bytes(csv)), String("k\n2\n3\n"))
    _assert_count(
        plan_result(
            fresh,
            plan_to_bytes_with_write_target(
                _query(path), WriteTarget(csv_gz, WFMT_CSV, WCOMP_GZIP)
            ),
        ),
        2,
    )
    var gz = _read_bytes(csv_gz)
    assert_equal(gz[0], UInt8(0x1F))
    assert_equal(gz[1], UInt8(0x8B))
    assert_equal(_text(Gzip[6].decompress(Span(gz), 6)), String("k\n2\n3\n"))
    _assert_count(
        plan_result(
            fresh,
            plan_to_bytes_with_write_target(
                _query(path), WriteTarget(jsonl, WFMT_JSONL, WCOMP_UNCOMPRESSED)
            ),
        ),
        2,
    )
    assert_equal(_text(_read_bytes(jsonl)), String('{"k":2}\n{"k":3}\n'))


def test_no_plan_holds_a_sql_statement() raises:
    var path = _three_row_parquet(test_tmpdir() + "/plan_no_sql.parquet")
    var s = Session()
    var text = List[UInt8]()
    for b in String("SELECT 1 AS n").as_bytes():
        text.append(b)
    var decode = _plan_message(s, text^)
    assert_true(decode.startswith(String(STEP_DECODE) + ": "), decode)
    var garbage: List[UInt8] = [0xFF, 0x00]
    decode = _plan_message(s, garbage^)
    assert_true(decode.startswith(String(STEP_DECODE) + ": "), decode)
    var out = test_tmpdir() + "/plan_no_sql_out.parquet"
    _assert_count(
        plan_result(
            s,
            plan_to_bytes_with_write_target(
                _plan_over(path), WriteTarget(out, WFMT_PARQUET, WCOMP_SNAPPY)
            ),
        ),
        3,
    )
    var doomed = plan_to_bytes(_plan_over(path))
    remove(path)
    var lower = _plan_message(s, doomed^)
    assert_true(lower.startswith("lower: "), lower)


def main() raises:
    test_bind_source_adds_a_source_found_without_regard_to_case()
    test_bind_source_refusals_bind_nothing()
    test_a_bound_source_is_what_a_plan_reads()
    test_glob_binds_every_matching_file()
    test_glob_matching_nothing_is_refused()
    test_parquet_schema_bytes()
    test_csv_binding()
    test_csv_binding_missing_file()
    test_csv_binding_of_skip_zero_is_the_binding_without_skip()
    test_json_binding()
    test_json_array_file_binding_says_format_array()
    test_a_malformed_array_file_is_refused_naming_the_problem()
    test_plan_render()
    test_plan_render_refuses_garbage()
    test_plan_result_answers_a_plan_with_its_rows()
    test_plan_result_of_no_rows_keeps_the_schema()
    test_plan_result_outlives_its_session()
    test_a_plan_answers_the_literal_rows_of_a_sort_and_an_aggregate()
    test_a_plan_write_writes_the_bytes_of_its_format()
    test_no_plan_holds_a_sql_statement()
    print("OK")

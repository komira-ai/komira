# =============================================================================
# db/tests/test_value_carriers.mojo
# The small carriers the other tests only touch in part: DbColumn, the typed
# DbValue constructors, the DbRow getters for UUID text, timestamps, nullable
# integers and JSON, the DbRows column lookup, the Timestamptz operators and
# text, the Uuid text, Order's explicit-ascending form, the pod-name helpers,
# the document-backend refusal sentence and the pool free-list's revive.
# =============================================================================
# Every expected value is written out by hand, never computed by the code
# under test.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from db.db_row import DbRow, DbRows
from db.db_uuid import Uuid
from db.db_value import (
    DbColumn,
    DbValue,
    LOGICAL_BOOL,
    LOGICAL_BYTES,
    LOGICAL_FLOAT4,
    LOGICAL_FLOAT8,
    LOGICAL_INT8,
    LOGICAL_TEXT,
    LOGICAL_TEXT_ARRAY,
    LOGICAL_TIMESTAMPTZ,
)
from db.neutral_ops import (
    Order,
    PodNameMinter,
    derive_pod_name,
    raw_expr_refusal,
)
from db.pool import _FreeList
from db.timestamptz import Timestamptz


def _names(a: String, b: String) -> List[String]:
    var l = List[String]()
    l.append(a)
    l.append(b)
    return l^


def _row2(var a: DbValue, var b: DbValue) -> DbRow:
    var v = List[DbValue]()
    v.append(a^)
    v.append(b^)
    return DbRow.from_values(v, _names("a", "b"))


def test_db_column_keeps_its_four_fields() raises:
    var c = DbColumn("note", 3, LOGICAL_TEXT, True)
    assert_equal(c.name, "note")
    assert_equal(c.field_number, 3)
    assert_equal(c.logical_type, LOGICAL_TEXT)
    assert_true(c.nullable)


def test_typed_values_carry_their_canonical_text() raises:
    var f8 = DbValue.float8(Float64(1.5))
    assert_equal(f8.logical_type, LOGICAL_FLOAT8)
    assert_equal(f8.as_text(), "1.5")
    var f4 = DbValue.float4(Float32(2.5))
    assert_equal(f4.logical_type, LOGICAL_FLOAT4)
    assert_equal(f4.as_text(), "2.5")
    var t = DbValue.bool_val(True)
    assert_equal(t.logical_type, LOGICAL_BOOL)
    assert_equal(t.as_text(), "true")
    assert_equal(DbValue.bool_val(False).as_text(), "false")
    var raw = List[UInt8]()
    raw.append(0)
    raw.append(255)
    var b = DbValue.bytes_list(raw)
    assert_equal(b.logical_type, LOGICAL_BYTES)
    var back = b.as_bytes_owned()
    assert_equal(len(back), 2)
    assert_equal(Int(back[0]), 0)
    assert_equal(Int(back[1]), 255)
    var ts = DbValue.timestamptz(Timestamptz(Int64(-12)))
    assert_equal(ts.logical_type, LOGICAL_TIMESTAMPTZ)
    assert_equal(ts.as_text(), "-12")
    var tm = DbValue.timestamptz_micros(Int64(1788220800000000))
    assert_equal(tm.logical_type, LOGICAL_TIMESTAMPTZ)
    assert_equal(tm.as_text(), "1788220800000000")
    var ints = List[Int64]()
    var empty = DbValue.text_array_int(ints)
    assert_equal(empty.logical_type, LOGICAL_TEXT_ARRAY)
    assert_equal(empty.as_text(), "{}")
    ints.append(1)
    ints.append(-2)
    ints.append(30)
    assert_equal(DbValue.text_array_int(ints).as_text(), "{1,-2,30}")


def test_row_reads_uuid_text_timestamps_and_json() raises:
    var row = _row2(
        DbValue(LOGICAL_TEXT, False, String("0189a2b3-c4d5-7e6f-8a9b-0c1d2e3f4a5b")),
        DbValue.timestamptz_micros(Int64(-7)),
    )
    assert_equal(row.get_uuid_hex(0), "0189a2b3-c4d5-7e6f-8a9b-0c1d2e3f4a5b")
    assert_equal(row.get_timestamptz(1).unix_micros(), Int64(-7))
    assert_equal(row.get_timestamptz_micros(1), Int64(-7))
    var msg = String("no error")
    try:
        _ = row.get_timestamptz(0)
    except e:
        msg = String(e)
    assert_equal(msg, "DbRow: non-numeric byte in integer text")


def test_row_nullable_reads_answer_none_for_null() raises:
    var row = _row2(
        DbValue.null(LOGICAL_INT8), DbValue.null(LOGICAL_TIMESTAMPTZ)
    )
    assert_false(Bool(row.get_opt_int8(0)))
    assert_false(Bool(row.get_opt_timestamptz(1)))
    assert_false(Bool(row.get_opt_jsonb(0)))
    var set_row = _row2(DbValue.int8(Int64(-9)), DbValue.timestamptz_micros(Int64(5)))
    assert_equal(set_row.get_opt_int8(0).value(), Int64(-9))
    assert_equal(set_row.get_opt_timestamptz(1).value().unix_micros(), Int64(5))
    var j = _row2(DbValue.jsonb(String('{"a":1}')), DbValue.null(LOGICAL_TEXT))
    assert_equal(j.get_opt_jsonb(0).value(), '{"a":1}')
    assert_equal(j.get_jsonb(0), '{"a":1}')


def test_row_logical_type_and_column_name_check_the_index() raises:
    var row = _row2(DbValue.int8(Int64(1)), DbValue.text(String("x")))
    assert_equal(row.logical_type(0), LOGICAL_INT8)
    assert_equal(row.logical_type(1), LOGICAL_TEXT)
    assert_equal(row.column_name(0), "a")
    assert_equal(row.column_name(1), "b")
    var msgs = List[String]()
    for bad in [-1, 2]:
        try:
            _ = row.logical_type(bad)
        except e:
            msgs.append(String(e))
        try:
            _ = row.column_name(bad)
        except e:
            msgs.append(String(e))
    assert_equal(len(msgs), 4)
    for i in range(4):
        assert_equal(msgs[i], "DbRow: column index out of range")


def test_rows_find_a_column_by_name() raises:
    var rs = List[DbRow]()
    var rows = DbRows(rs^, _names("id", "n"))
    assert_equal(rows.column_index("id"), 0)
    assert_equal(rows.column_index("n"), 1)
    assert_equal(rows.column_index("missing"), -1)
    assert_equal(rows.column_index(""), -1)


def test_timestamptz_operators_and_text() raises:
    var a = Timestamptz(Int64(-4))
    var b = Timestamptz(Int64(9))
    assert_true(Timestamptz.__eq__(a, a))
    assert_false(Timestamptz.__eq__(a, b))
    assert_true(Timestamptz.__ne__(a, b))
    assert_false(Timestamptz.__ne__(b, b))
    assert_true(Timestamptz.__lt__(a, b))
    assert_false(Timestamptz.__lt__(b, a))
    assert_true(Timestamptz.__le__(a, b))
    assert_true(Timestamptz.__le__(b, b))
    assert_false(Timestamptz.__le__(b, a))
    assert_equal(Timestamptz(Int64(3)).unix_micros(), Int64(3))
    assert_equal(a.__str__(), "-4")
    assert_equal(Timestamptz().__str__(), "0")


def test_uuid_text_is_the_hyphenated_form() raises:
    var b = Array[UInt8, 16](fill=0)
    b[15] = 0x2A
    var u = Uuid(b)
    assert_equal(u.__str__(), "00000000-0000-0000-0000-00000000002a")
    assert_equal(String(Uuid()), "00000000-0000-0000-0000-000000000000")


def test_order_with_explicit_ascending() raises:
    var asc = Order(String("created_at"), False, True)
    assert_equal(asc.col, "created_at")
    assert_false(asc.desc)
    assert_true(asc.explicit_asc)
    var plain = Order(String("created_at"), True)
    assert_true(plain.desc)
    assert_false(plain.explicit_asc)


def test_pod_name_is_the_prefix_and_the_lowercased_id_tail() raises:
    assert_equal(
        derive_pod_name("job", "0189A2B3-C4D5-7E6F-8A9B-0C1D2E3F4A5B"),
        "job-0c1d2e3f4a5b",
    )
    assert_equal(
        derive_pod_name("job", "0189a2b3c4d57e6f8a9b0c1d2e3f4a5b"),
        "job-0c1d2e3f4a5b",
    )
    # An id shorter than the tail is used whole.
    assert_equal(derive_pod_name("p", "ABC"), "p-abc")
    assert_equal(derive_pod_name("p", ""), "p-")
    assert_equal(derive_pod_name("", "ab"), "-ab")


def test_pod_name_minter_is_active_only_with_a_prefix() raises:
    assert_false(PodNameMinter().is_active())
    assert_false(PodNameMinter(String("")).is_active())
    var m = PodNameMinter(String("job"))
    assert_true(m.is_active())
    assert_equal(m.prefix, "job")


def test_raw_expr_refusal_names_backend_column_expression_and_remedy() raises:
    assert_equal(
        raw_expr_refusal("firestore", "n", "n * 2"),
        "firestore: REFUSED raw SQL expression `n * 2` for column 'n'. A"
        " document backend has no SQL evaluator. The closed RAW_EXPR"
        " vocabulary is `<col> + 1`, `true`, `false`, `null` and a signed"
        " decimal integer — use `DbColVal.bind(col, DbValue...)` for anything"
        " else. DROPPING the term would silently lose the write, which is how"
        " `revoked = true` became a no-op on the document backend while"
        " rows_affected still came back non-zero.",
    )


def test_free_list_revive_makes_a_discarded_slot_available() raises:
    var f = _FreeList(2)
    var l0 = f.checkout()
    assert_equal(l0, 0)
    f.discard(l0)
    f.return_lease(l0)
    # The dead slot is skipped; the other one is handed out.
    assert_equal(f.checkout(), 1)
    f.revive(0)
    assert_equal(f.checkout(), 0)
    assert_equal(f.in_use_count(), 2)
    var msgs = List[String]()
    for bad in [-1, 2]:
        try:
            f.revive(bad)
        except e:
            msgs.append(String(e))
    assert_equal(len(msgs), 2)
    assert_equal(msgs[0], "Pool.revive: lease -1 out of range")
    assert_equal(msgs[1], "Pool.revive: lease 2 out of range")


def main() raises:
    print("== db value carriers ==")
    test_db_column_keeps_its_four_fields()
    test_typed_values_carry_their_canonical_text()
    test_row_reads_uuid_text_timestamps_and_json()
    test_row_nullable_reads_answer_none_for_null()
    test_row_logical_type_and_column_name_check_the_index()
    test_rows_find_a_column_by_name()
    test_timestamptz_operators_and_text()
    test_uuid_text_is_the_hyphenated_form()
    test_order_with_explicit_ascending()
    test_pod_name_is_the_prefix_and_the_lowercased_id_tail()
    test_pod_name_minter_is_active_only_with_a_prefix()
    test_raw_expr_refusal_names_backend_column_expression_and_remedy()
    test_free_list_revive_makes_a_discarded_slot_available()
    print("PASS test_value_carriers")

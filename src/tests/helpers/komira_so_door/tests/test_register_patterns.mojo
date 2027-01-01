# A CSV or JSON Lines glob pattern read as one table, through libkomira's
# komira_register_csv, komira_register_json and komira_sql_stream (SQL
# read_csv / read_json and FROM '<pattern>').
#
# The file loads the built libkomira and links no engine: a session is opened
# on it (`SoSession`), and a refusal is the session's last error, its status,
# step, code and message. Every file is written in a folder of the test's own
# under the test's scratch directory.
#
# What each test proves:
#   * test_csv_pattern_reads_every_file_in_order: a CSV pattern reads every
#     matching file as one table, through komira_register_csv, read_csv and
#     FROM '<pattern>'; a file of another name or suffix is not read.
#   * test_globstar_and_question_mark: `**` reads the files of the folder and
#     of every folder below it, sorted by their whole path; `?` reads a name
#     with exactly one character there.
#   * test_csv_types_merge_across_files: the files' types merge: BIGINT in one
#     file and DOUBLE in another read as DOUBLE, BIGINT and text read as
#     VARCHAR, every value kept; with all_varchar every column of every file is
#     VARCHAR.
#   * test_csv_files_with_other_columns_are_refused: files whose columns differ
#     are refused by name, CSV_FILES_SCHEMA_MISMATCH with the file and the
#     column, by komira_register_csv (at step bind, with that code) and by
#     read_csv, and nothing is registered: a query of the name is refused at
#     bind as an unknown table.
#   * test_pattern_matching_nothing_is_refused: a pattern matching nothing is
#     refused by name, CSV_GLOB_NO_MATCH or JSON_GLOB_NO_MATCH naming the
#     pattern, by komira_register_* and in SQL, and nothing is registered.
#   * test_json_pattern_reads_every_file: a JSON Lines pattern reads every file
#     as one table through komira_register_json, read_json and FROM
#     '<pattern>': the keys of all files, a key a file lacks NULL in its rows.
#   * test_json_files_with_two_types_are_refused: JSON Lines files giving a key
#     two types no type holds are refused by name,
#     JSON_FILES_SCHEMA_MISMATCH, and nothing is registered.
#   * test_what_is_not_built_is_refused_by_name: what is not built is refused
#     by name: a list of files `read_csv([...])` names the pattern form;
#     `filename=true` and `union_by_name=true` are options refused by name.
from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.table import Table
from komira_so_door import SoRefusal
from komira_so_session import COMMA, SoSession
from runtime_paths import test_tmpdir

# The status and the step of komira.h (src/so/abi/komira.tsv): KOMIRA_ERR_ENGINE
# and KOMIRA_STEP_BIND.
comptime KOMIRA_ERR_ENGINE = -3
comptime KOMIRA_STEP_BIND = 2


def _dir(name: String) raises -> String:
    var path = test_tmpdir() + "/" + name
    makedirs(path, exist_ok=True)
    return path^


def _put(dir: String, name: String, text: String) raises:
    with open(dir + "/" + name, "w") as f:
        f.write(text)


def _ints(result: Table) raises -> List[Int64]:
    """The first column of every chunk of `result`, in order, as int64."""
    var out = List[Int64]()
    for b in range(result.num_chunks()):
        var col = result.chunk(b).column_at(0).as_primitive[DType.int64]()
        for i in range(result.chunk(b).num_rows()):
            out.append(col.get(i))
    return out^


def _assert_ints(result: Table, want: List[Int64], what: String) raises:
    var got = _ints(result)
    assert_equal(len(got), len(want), what + ": row count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": row " + String(i))


def _message_of_sql(mut s: SoSession, sql: String) raises -> String:
    """The message libkomira refuses the statement `sql` with; raises when it
    answers."""
    return s.sql_refusal(sql).message


def _refusal_of_csv(mut s: SoSession, name: String, path: String) raises -> SoRefusal:
    return s.register_csv_refusal(name, path, COMMA, True, False)


def _assert_refused_at_bind(refusal: SoRefusal, code: String, message: String) raises:
    """`refusal` is komira_register_*'s: an engine refusal at step bind, with
    `code` and exactly `message`."""
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    assert_equal(refusal.step, KOMIRA_STEP_BIND)
    assert_equal(refusal.code, code)
    assert_equal(refusal.message, message)


def _assert_not_registered(mut s: SoSession, name: String) raises:
    """No table `name` is held: a query of it is refused at bind as an unknown
    table, as the binder words it."""
    var refusal = s.sql_refusal("select * from " + name)
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    assert_equal(refusal.step, KOMIRA_STEP_BIND)
    assert_equal(refusal.code, String("SQL_BIND_ERROR"))
    assert_equal(refusal.message, "bind: SQL bind error: unknown table '" + name + "'")


def test_csv_pattern_reads_every_file_in_order() raises:
    var d = _dir("pattern_sales")
    _put(d, "sales_feb.csv", "id,amt\n3,30\n")
    _put(d, "sales_apr.csv", "id,amt\n1,10\n2,20\n")
    _put(d, "sales_mar.csv", "id,amt\n4,40\n5,50\n")
    _put(d, "notes.csv", "other\nx\n")
    _put(d, "sales_jun.txt", "id,amt\n8,80\n")
    var pattern = d + "/sales_*.csv"
    var want: List[Int64] = [1, 2, 3, 4, 5]
    var s = SoSession.open()
    s.register_csv(String("sales"), pattern, COMMA, True, False)
    _assert_ints(s.sql(String("select id from sales order by id")), want, "register_csv")
    _assert_ints(
        s.sql("select id from read_csv('" + pattern + "') order by id"),
        want,
        "read_csv",
    )
    _assert_ints(s.sql("select id from '" + pattern + "' order by id"), want, "FROM")
    var counted = s.sql(String("select count(*) from sales"))
    assert_equal(_ints(counted)[0], Int64(5))


def test_globstar_and_question_mark() raises:
    var d = _dir("pattern_deep")
    makedirs(d + "/2026/jan", exist_ok=True)
    _put(d, "c.csv", "id\n3\n")
    _put(d + "/2026", "b.csv", "id\n1\n")
    _put(d + "/2026/jan", "a.csv", "id\n2\n")
    var s = SoSession.open()
    var deep: List[Int64] = [1, 2, 3]
    _assert_ints(
        s.sql("select id from read_csv('" + d + "/**/*.csv') order by id"),
        deep,
        "**",
    )
    var m = _dir("pattern_months")
    _put(m, "m1.csv", "id\n1\n")
    _put(m, "m2.csv", "id\n2\n")
    _put(m, "m10.csv", "id\n10\n")
    s.register_csv(String("months"), m + "/m?.csv", COMMA, True, False)
    var one_char: List[Int64] = [1, 2]
    _assert_ints(s.sql(String("select id from months order by id")), one_char, "?")


def test_csv_types_merge_across_files() raises:
    var d = _dir("pattern_widen")
    _put(d, "a.csv", "id,amt,tag\n1,2,7\n")
    _put(d, "b.csv", "id,amt,tag\n2,0.5,x\n")
    var s = SoSession.open()
    s.register_csv(String("w"), d + "/*.csv", COMMA, True, False)
    var all = s.sql(String("select amt, tag from w order by id"))
    assert_true(all.schema().field_arrow_type(0) == ArrowType.FLOAT64, "amt")
    assert_true(all.schema().field_arrow_type(1) == ArrowType.STRING, "tag")
    var amt = all.chunk(0).column_at(0).as_primitive[DType.float64]()
    assert_equal(amt.get(0), Float64(2.0))
    assert_equal(amt.get(1), Float64(0.5))
    var tag = all.chunk(0).column_at(1).as_string()
    assert_equal(tag.get(0), String("7"))
    assert_equal(tag.get(1), String("x"))
    s.register_csv(String("v"), d + "/*.csv", COMMA, True, True)
    var text = s.sql(String("select id, amt from v order by id"))
    assert_true(text.schema().field_arrow_type(0) == ArrowType.STRING, "id")
    assert_true(text.schema().field_arrow_type(1) == ArrowType.STRING, "amt")
    assert_equal(text.chunk(0).column_at(1).as_string().get(1), String("0.5"))


def test_csv_files_with_other_columns_are_refused() raises:
    var d = _dir("pattern_mismatch")
    _put(d, "a.csv", "id,amt\n1,2\n")
    _put(d, "b.csv", "id,name\n2,x\n")
    var pattern = d + "/*.csv"
    var want = (
        "CSV_FILES_SCHEMA_MISMATCH: '"
        + d
        + "/b.csv' differs from '"
        + d
        + "/a.csv': column 1 is 'name', the first file has 'amt'"
    )
    var s = SoSession.open()
    _assert_refused_at_bind(
        _refusal_of_csv(s, String("m"), pattern), String("CSV_FILES_SCHEMA_MISMATCH"), want
    )
    _assert_not_registered(s, "m")
    var sql = _message_of_sql(s, "select * from read_csv('" + pattern + "')")
    assert_true(want in sql, sql)


def test_pattern_matching_nothing_is_refused() raises:
    var d = _dir("pattern_nothing")
    _put(d, "a.csv", "id\n1\n")
    var csv = d + "/none_*.csv"
    var json = d + "/*.jsonl"
    var s = SoSession.open()
    var csv_want = "CSV_GLOB_NO_MATCH: no file matches '" + csv + "'"
    var json_want = "JSON_GLOB_NO_MATCH: no file matches '" + json + "'"
    _assert_refused_at_bind(_refusal_of_csv(s, String("c"), csv), String("CSV_GLOB_NO_MATCH"), csv_want)
    _assert_refused_at_bind(
        s.register_json_refusal(String("j"), json), String("JSON_GLOB_NO_MATCH"), json_want
    )
    _assert_not_registered(s, "c")
    _assert_not_registered(s, "j")
    var in_sql = _message_of_sql(s, "select * from read_csv('" + csv + "')")
    assert_true(csv_want in in_sql, in_sql)
    var in_from = _message_of_sql(s, "select * from '" + json + "'")
    assert_true(json_want in in_from, in_from)


def test_json_pattern_reads_every_file() raises:
    var d = _dir("pattern_events")
    _put(d, "e2.jsonl", '{"id":3,"w":2.5}\n')
    _put(d, "e1.jsonl", '{"id":1,"v":"x"}\n{"id":2,"v":"y"}\n')
    _put(d, "skip.json", '{"other":1}\n')
    var pattern = d + "/e*.jsonl"
    var s = SoSession.open()
    s.register_json(String("events"), pattern)
    var want: List[Int64] = [1, 2, 3]
    _assert_ints(s.sql(String("select id from events order by id")), want, "register_json")
    _assert_ints(
        s.sql("select id from read_json('" + pattern + "') order by id"),
        want,
        "read_json",
    )
    _assert_ints(s.sql("select id from '" + pattern + "' order by id"), want, "FROM")
    var rows = s.sql(String("select v, w from events order by id"))
    assert_equal(rows.schema().num_columns(), 2)
    ref v = rows.chunk(0).column_at(0)
    ref w = rows.chunk(0).column_at(1)
    assert_equal(v.as_string().get(1), String("y"))
    assert_true(v.is_null_at(2), "a key the second file lacks is NULL")
    assert_true(w.is_null_at(0), "a key the first file lacks is NULL")
    assert_equal(w.as_primitive[DType.float64]().get(2), Float64(2.5))


def test_json_files_with_two_types_are_refused() raises:
    var d = _dir("pattern_json_mismatch")
    _put(d, "a.jsonl", '{"id":1}\n')
    _put(d, "b.jsonl", '{"id":"one"}\n')
    var s = SoSession.open()
    var got = s.register_json_refusal(String("j"), d + "/*.jsonl")
    _assert_refused_at_bind(
        got,
        String("JSON_FILES_SCHEMA_MISMATCH"),
        "JSON_FILES_SCHEMA_MISMATCH: column 'id' is "
        + String(ArrowType.STRING)
        + " in '"
        + d
        + "/b.jsonl' and "
        + String(ArrowType.INT64)
        + " in the files before it, from '"
        + d
        + "/a.jsonl'",
    )
    _assert_not_registered(s, "j")


def test_what_is_not_built_is_refused_by_name() raises:
    var d = _dir("pattern_refused")
    _put(d, "a.csv", "id\n1\n")
    var s = SoSession.open()
    var listed = _message_of_sql(s, "select * from read_csv(['" + d + "/a.csv'])")
    assert_true(
        "SQL not supported: a list `[...]`, such as the list of files of"
        " `read_csv(['a.csv', 'b.csv'])`, is not implemented; name the"
        " files with a glob pattern, as `read_csv('dir/*.csv')`"
        in listed,
        listed,
    )
    var named = _message_of_sql(s, "select * from read_csv('" + d + "/*.csv', filename=true)")
    assert_true("'filename' is not implemented" in named, named)
    var by_name = _message_of_sql(
        s, "select * from read_csv('" + d + "/*.csv', union_by_name=true)"
    )
    assert_true("'union_by_name' is not implemented" in by_name, by_name)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

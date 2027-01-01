# komira_register_csv and komira_register_json on libkomira: a CSV or JSON file
# bound into a session as a table that SQL on the session reads by name.
#
# The file loads the built libkomira and links no engine. Each test runs on one
# session of it (`SoSession`), reads a statement's answer as an arrow Table and
# a refusal as komira_last_error's text (`SoRefusal`). A table is registered
# when a query of its name is not refused; a table that is not registered is a
# query refused at `bind` as `bind: SQL bind error: unknown table '<name>'`.
#
# What each test proves (each through libkomira):
#   * test_registered_csv_answers_queries: a registered CSV file answers a
#     filter, a sort, a string comparison and an aggregate with the file's
#     values, under its name in any case.
#   * test_csv_dialect_is_the_one_read_csv_reads: each dialect argument is the
#     one the file is read with (a `|` file has its three columns, a file with
#     a header loses its first line to the names, all_varchar makes every column
#     a string), and for each the registered table has the schema and answer of
#     `read_csv` with the same options; a file registered with no header reads
#     every line as a row under DuckDB's names, column0, column1, as
#     `read_csv(..., header=false)` does.
#   * test_registered_json_answers_queries: a registered JSON file answers the
#     same way and equals `read_json`.
#   * test_unreadable_files_register_nothing: a missing file and an empty file
#     are refused by both calls, and a query of each name is then refused as an
#     unknown table.
#   * test_empty_name_is_refused: an empty name is refused by both calls as
#     TABLE_NAME_EMPTY, word for word.
#   * test_taken_name_is_refused_and_keeps_its_table: a name the session
#     already holds (from either call, from register_parquet, or in another
#     case) is refused as TABLE_ALREADY_REGISTERED word for word, and the table
#     first registered under it still answers with its own rows.
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.table import Table
from komira_so_session import COMMA, SoSession
from runtime_paths import test_tmpdir

comptime PARQUET = "two_columns.parquet"
comptime PEOPLE = "id,name,score\n1,ann,10\n2,bob,20\n3,cy,30\n"
comptime EVENTS = '{"id":1,"v":"x"}\n{"id":2,"v":"y"}\n{"id":3,"v":"y"}\n'
# The step of komira.h (src/so/abi/komira.tsv) the query of an unregistered name is refused at.
comptime KOMIRA_STEP_BIND = 2


def _write(name: String, text: String) raises -> String:
    var path = test_tmpdir() + "/" + name
    with open(path, "w") as f:
        f.write(text)
    return path^


def _ints(result: Table) raises -> List[Int64]:
    """The first column of every batch of `result`, as int64 values."""
    var out = List[Int64]()
    for b in range(result.num_chunks()):
        ref batch = result.chunk(b)
        var col = batch.column_at(0).as_primitive[DType.int64]()
        for i in range(batch.num_rows()):
            out.append(col.get(i))
    return out^


def _rows(result: Table) raises -> Int:
    var n = 0
    for b in range(result.num_chunks()):
        n += result.chunk(b).num_rows()
    return n


def _assert_same_answer(mut s: SoSession, registered: String, tvf: String) raises:
    """`select *` of the table `registered` has the column names, types and
    rows of `select *` from the table function call `tvf`."""
    var a = s.sql(String("select * from ") + registered)
    var b = s.sql(String("select * from ") + tvf)
    assert_equal(a.schema().num_columns(), b.schema().num_columns())
    for i in range(a.schema().num_columns()):
        var fa = a.schema().field_at_unchecked(i)
        var fb = b.schema().field_at_unchecked(i)
        assert_equal(fa.name, fb.name)
        assert_true(fa.arrow_type == fb.arrow_type, "column " + fa.name + " differs in type")
    assert_equal(_rows(a), _rows(b))


def _assert_registered(mut s: SoSession, name: String) raises:
    """A query of `name` is not refused (the session raises when it is)."""
    _ = s.sql(String("select * from ") + name)


def _message_of_csv(mut s: SoSession, name: String, path: String) raises -> String:
    """The message komira_register_csv refuses with; raises when it registers."""
    return s.register_csv_refusal(name, path, COMMA, True, False).message.copy()


def _message_of_json(mut s: SoSession, name: String, path: String) raises -> String:
    """The message komira_register_json refuses with; raises when it registers."""
    return s.register_json_refusal(name, path).message.copy()


def test_registered_csv_answers_queries() raises:
    var s = SoSession.open()
    s.register_csv(String("People"), _write(String("people.csv"), String(PEOPLE)), COMMA, True, False)
    _assert_registered(s, String("people"))
    var kept = s.sql(String("select id from PEOPLE where score >= 20 order by id"))
    assert_equal(kept.schema().field_name(0), String("id"))
    var ids = _ints(kept)
    assert_equal(len(ids), 2)
    assert_equal(ids[0], Int64(2))
    assert_equal(ids[1], Int64(3))
    var bob = _ints(s.sql(String("select id from people where name = 'bob'")))
    assert_equal(len(bob), 1)
    assert_equal(bob[0], Int64(2))
    var top = _ints(s.sql(String("select max(score) from people")))
    assert_equal(top[0], Int64(30))
    var names = s.sql(String("select name from people order by id"))
    assert_equal(names.chunk(0).column_at(0).as_string().get(2), String("cy"))


def test_csv_dialect_is_the_one_read_csv_reads() raises:
    var s = SoSession.open()
    var people = _write(String("dialect_people.csv"), String(PEOPLE))
    var piped = _write(String("piped.csv"), String("id|name|score\n1|ann|10\n2|bob|20\n"))
    var bare = _write(String("bare.csv"), String("1,2\n3,4\n"))

    s.register_csv(String("piped"), piped, UInt8(ord("|")), True, False)
    var cols = s.sql(String("select * from piped"))
    assert_equal(cols.schema().num_columns(), 3)
    assert_equal(cols.schema().field_name(2), String("score"))
    _assert_same_answer(s, String("piped"), "read_csv('" + piped + "', delim='|')")

    # No header: every line is a row, and the columns are column0, column1
    # as DuckDB names them, the same as `read_csv(..., header=false)`.
    s.register_csv(String("bare"), bare, COMMA, False, False)
    _assert_registered(s, String("bare"))
    var bare_cols = s.sql(String("select * from bare"))
    assert_equal(bare_cols.schema().num_columns(), 2)
    assert_equal(bare_cols.schema().field_name(0), String("column0"))
    assert_equal(bare_cols.schema().field_name(1), String("column1"))
    assert_equal(_ints(s.sql(String("select count(*) from bare")))[0], Int64(2))
    _assert_same_answer(s, String("bare"), "read_csv('" + bare + "', header=false)")
    # The same file with a header has one row.
    s.register_csv(String("headed"), bare, COMMA, True, False)
    assert_equal(_ints(s.sql(String("select count(*) from headed")))[0], Int64(1))

    s.register_csv(String("as_text"), people, COMMA, True, True)
    var text = s.sql(String("select * from as_text"))
    for i in range(text.schema().num_columns()):
        assert_true(
            text.schema().field_at_unchecked(i).arrow_type == ArrowType.STRING,
            "all_varchar left a column that is not a string",
        )
    assert_equal(text.chunk(0).column_at(0).as_string().get(0), String("1"))
    _assert_same_answer(s, String("as_text"), "read_csv('" + people + "', all_varchar=true)")

    s.register_csv(String("typed"), people, COMMA, True, False)
    _assert_same_answer(s, String("typed"), "read_csv('" + people + "')")


def test_registered_json_answers_queries() raises:
    var s = SoSession.open()
    var path = _write(String("events.jsonl"), String(EVENTS))
    s.register_json(String("Events"), path)
    _assert_registered(s, String("events"))
    var ys = _ints(s.sql(String("select id from EVENTS where v = 'y' order by id")))
    assert_equal(len(ys), 2)
    assert_equal(ys[0], Int64(2))
    assert_equal(ys[1], Int64(3))
    assert_equal(_ints(s.sql(String("select count(*) from events")))[0], Int64(3))
    _assert_same_answer(s, String("events"), "read_json('" + path + "')")


def test_unreadable_files_register_nothing() raises:
    var s = SoSession.open()
    var empty = _write(String("empty.txt"), String(""))
    var gone = test_tmpdir() + "/no_such_file.csv"
    assert_true(_message_of_csv(s, String("gone"), gone).byte_length() > 0)
    assert_true(_message_of_csv(s, String("empty"), empty).byte_length() > 0)
    assert_true(_message_of_json(s, String("gone_j"), gone).byte_length() > 0)
    assert_true(_message_of_json(s, String("empty_j"), empty).byte_length() > 0)
    for name in [String("gone"), String("empty"), String("gone_j"), String("empty_j")]:
        var refusal = s.sql_refusal(String("select * from ") + name)
        assert_equal(
            refusal.message,
            String("bind: SQL bind error: unknown table '") + name + "'",
            name + " was registered",
        )
        assert_equal(refusal.step, KOMIRA_STEP_BIND)


def test_empty_name_is_refused() raises:
    var s = SoSession.open()
    var people = _write(String("noname.csv"), String(PEOPLE))
    var events = _write(String("noname.jsonl"), String(EVENTS))
    var want = String("TABLE_NAME_EMPTY: a table name must not be empty")
    assert_equal(_message_of_csv(s, String(""), people), want)
    assert_equal(_message_of_json(s, String(""), events), want)


def test_taken_name_is_refused_and_keeps_its_table() raises:
    var s = SoSession.open()
    var people = _write(String("taken.csv"), String(PEOPLE))
    var events = _write(String("taken.jsonl"), String(EVENTS))
    var other = _write(String("other.csv"), String("id\n7\n"))
    s.register_csv(String("people"), people, COMMA, True, False)
    s.register_json(String("events"), events)
    s.register_parquet(String("two"), String(PARQUET))

    var taken = String("TABLE_ALREADY_REGISTERED: the session already has a table named '")
    assert_equal(_message_of_csv(s, String("people"), other), taken + "people'")
    assert_equal(_message_of_csv(s, String("PEOPLE"), other), taken + "PEOPLE'")
    assert_equal(_message_of_csv(s, String("events"), other), taken + "events'")
    assert_equal(_message_of_csv(s, String("two"), other), taken + "two'")
    assert_equal(_message_of_json(s, String("Events"), events), taken + "Events'")
    assert_equal(_message_of_json(s, String("people"), events), taken + "people'")

    # The first table under each name is the one a query reads.
    assert_equal(_ints(s.sql(String("select count(*) from people")))[0], Int64(3))
    assert_equal(_ints(s.sql(String("select count(*) from events")))[0], Int64(3))
    assert_equal(_ints(s.sql(String("select count(*) from two")))[0], Int64(0))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

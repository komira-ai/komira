# =============================================================================
# SqlShell: COPY ... TO a CSV file with DELIMITER, QUOTE, ESCAPE, NULL, HEADER
# false, DATEFORMAT and TIMESTAMPFORMAT, through the plan door
# =============================================================================
#
# Covers: `COPY (SELECT ...) TO '<file>.csv' (<CSV options>)` through
# `SqlShell.run` (bind and encode in this process, then libkomira's plan door)
# writes the bytes DuckDB's COPY writes for the same rows and options, which
# are the bytes the engine's `run_sql` writes
# (tests/test_run_sql_copy_csv_options.mojo), and refuses by name, with no
# file made, what DuckDB refuses or this engine cannot write.
#
# The table `u` is the one of that test, registered from the same Parquet
# file: 5 rows of k BIGINT NOT NULL 0..4 and nullable s VARCHAR (`x;y`, the
# empty string, NULL, `say "hi"` and a line break, `NA`), t2 VARCHAR (a tab, a
# backslash, a comma, a `|`, an apostrophe), v DOUBLE, d DATE (2020, 1969, 44
# BC, 2026), ts TIMESTAMP_US and z, ts with the time zone "UTC" (DuckDB's
# TIMESTAMPTZ), each NULL in row 1. Every expected file below is the one the
# pinned DuckDB's COPY wrote for the same table, query and options (in a
# session whose time zone is UTC), copied from that test. Each test writes
# into its own directories under test_tmpdir() and lists them afterwards, so a
# file a refused COPY should not have made fails the test.
#
# A refusal the parser makes (step `parse`) is written
# `parse: <reason> at line <L>, column <C>`, the place being where the parser
# stood when it checked the options: after the `)` that closes them (the end
# of the text) for a combination of options, at the `)` for one option it
# does not know. A format libkomira parses when a column uses it is refused
# at step `execute` with libkomira's text.
#
# What each test proves:
#   * test_a_semicolon_and_a_tab: DELIMITER ';' puts `;` between cells and
#     quotes `x;y` (and no longer `c,d`); DELIM '\t' puts a tab between them
#     and quotes the cell holding a tab. Catches the comma kept, and quoting
#     that still tests for `,`.
#   * test_delim_and_sep_are_delimiter: DELIM ';' and SEP ';' write the
#     bytes DELIMITER ';' writes. Catches an alias read as another option.
#   * test_header_false: SEP '|' with HEADER false writes no header line and
#     quotes `p|q`; HEADER false on an empty result writes an empty file.
#     Catches the header written anyway, and an empty file given a header.
#   * test_null_na: NULL 'NA' and NULLSTR 'NA' write NA for every NULL, quote
#     the string `NA` so it reads back as a string, and leave the empty string
#     unquoted, as DuckDB does. Catches the empty string still quoted (it is
#     only quoted when it equals the NULL text) and `NA` written bare.
#   * test_quote_and_escape: QUOTE '''' with ESCAPE '\' quotes with `'`,
#     escapes the apostrophe of `it's` as `\'`, leaves `say "hi"` with its
#     `"` as it is; QUOTE '' quotes nothing, not even a cell holding the
#     delimiter. Catches the default `"` kept, a quote doubled where DuckDB
#     escapes it, and an empty QUOTE read as `"`.
#   * test_date_and_timestamp_formats: DATEFORMAT '%d/%m/%Y' and
#     TIMESTAMPFORMAT '%d/%m/%Y %H:%M:%S.%f %Z' write each DATE (44 BC as
#     `15/03/-43`) and each TIMESTAMP in the format, `UTC` for %Z only in the
#     zoned column; with DELIMITER '.', a formatted date and a DOUBLE holding
#     the delimiter are quoted. Catches a format applied to the wrong type,
#     the zoned column written in DuckDB's default text, and quoting applied
#     to strings only.
#   * test_a_format_no_column_uses: DATEFORMAT '%Q' on a result with no DATE
#     column writes the file, as DuckDB does. Catches a format refused before
#     the writer knows whether a column uses it.
#   * test_compressed_with_options: DELIMITER ';' with HEADER false and
#     COMPRESSION gzip (by the `.gz` extension) is the gzip of those bytes.
#     Catches the options dropped when a codec is applied.
#   * test_partitioned_files_take_the_options: PARTITION_BY (k) with
#     DELIMITER ';', HEADER false, NULL 'NA' and DATEFORMAT writes each
#     `k=<value>/data_0.csv` in that dialect, as DuckDB does, and a
#     DATEFORMAT DuckDB refuses is refused before the target directory is
#     made. Catches the partitioned writer writing DuckDB's default dialect.
#   * test_refused_options_touch_no_file: DATEFORMAT '%Q' and
#     TIMESTAMPFORMAT '' over columns they apply to, `%n`, a two-byte
#     delimiter, QUOTE inside DELIMITER, the delimiter inside NULL, an
#     unknown option (FORCE_QUOTE) and DELIMITER on Parquet are refused at
#     their steps by exact message, and the directory stays empty until the
#     same COPY without the refused option writes. Catches an option
#     ignored and the file written in DuckDB's defaults instead.
#   * test_task_examples_write_what_read_csv_reads: documentation task
#     examples 43 (concatenate string columns) and 100 (read a CSV with an odd
#     delimiter and no header) run with their SQL unchanged, statement by
#     statement, each file name made a path under the test's own directory:
#     QUOTE '' writes people.csv with no quoting, `concat`, `concat_ws` and
#     `||` over read_csv of it answer DuckDB's rows (`||` gives NULL for the
#     row whose middle name is the empty cell, which reads back as NULL); a pipe, a semicolon and HEADER false each write the bytes
#     DuckDB writes (`Bo, Jr.` quoted in scores.csv) and read_csv reads them
#     back with delim, header = false and skip. Catches a COPY that writes
#     DuckDB's defaults where the example gave options, so read_csv reads one
#     column or the wrong rows.

from std.os import listdir, makedirs
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from arrow.string_array import StringArray
from arrow.table import Table
from compression.compression_codecs import Gzip
from parquet_writer.record_batch_writer import write_record_batch_to_parquet_bytes
from runtime_paths import test_tmpdir
from sql_shell import SqlShell

comptime _SEMICOLON = (
    "k;s;t2;v;d;ts;z\n"
    "0;\"x;y\";a\tb;1.5;2020-01-02;2020-01-02 03:04:05.5;2020-01-02 03:04:05.5+00\n"
    "1;\"\";a\\b;;;;\n"
    "2;;c,d;-0.25;1969-12-31;1969-12-31 23:59:59.999999;1969-12-31 23:59:59.999999+00\n"
    "3;\"say \"\"hi\"\"\n"
    "\";p|q;1e+16;0044-03-15 (BC);2005-03-07 13:04:05.123456;2005-03-07 13:04:05.123456+00\n"
    "4;NA;it's;2.0;2026-11-27;2026-11-27 00:00:00;2026-11-27 00:00:00+00\n"
)
comptime _TAB = (
    "k\ts\tt2\tv\td\tts\tz\n"
    "0\tx;y\t\"a\tb\"\t1.5\t2020-01-02\t2020-01-02 03:04:05.5\t2020-01-02 03:04:05.5+00\n"
    "1\t\"\"\ta\\b\t\t\t\t\n"
    "2\t\tc,d\t-0.25\t1969-12-31\t1969-12-31 23:59:59.999999\t1969-12-31 23:59:59.999999+00\n"
    "3\t\"say \"\"hi\"\"\n"
    "\"\tp|q\t1e+16\t0044-03-15 (BC)\t2005-03-07 13:04:05.123456\t2005-03-07 13:04:05.123456+00\n"
    "4\tNA\tit's\t2.0\t2026-11-27\t2026-11-27 00:00:00\t2026-11-27 00:00:00+00\n"
)
comptime _PIPE_NO_HEADER = (
    "0|x;y|a\tb|1.5|2020-01-02|2020-01-02 03:04:05.5|2020-01-02 03:04:05.5+00\n"
    "1|\"\"|a\\b||||\n"
    "2||c,d|-0.25|1969-12-31|1969-12-31 23:59:59.999999|1969-12-31 23:59:59.999999+00\n"
    "3|\"say \"\"hi\"\"\n"
    "\"|\"p|q\"|1e+16|0044-03-15 (BC)|2005-03-07 13:04:05.123456|2005-03-07 13:04:05.123456+00\n"
    "4|NA|it's|2.0|2026-11-27|2026-11-27 00:00:00|2026-11-27 00:00:00+00\n"
)
comptime _NULL_NA = (
    "k,s,t2,v,d,ts,z\n"
    "0,x;y,a\tb,1.5,2020-01-02,2020-01-02 03:04:05.5,2020-01-02 03:04:05.5+00\n"
    "1,,a\\b,NA,NA,NA,NA\n"
    "2,NA,\"c,d\",-0.25,1969-12-31,1969-12-31 23:59:59.999999,1969-12-31 23:59:59.999999+00\n"
    "3,\"say \"\"hi\"\"\n"
    "\",p|q,1e+16,0044-03-15 (BC),2005-03-07 13:04:05.123456,2005-03-07 13:04:05.123456+00\n"
    "4,\"NA\",it's,2.0,2026-11-27,2026-11-27 00:00:00,2026-11-27 00:00:00+00\n"
)
comptime _QUOTE_ESCAPE = (
    "k,s,t2,v,d,ts,z\n"
    "0,x;y,a\tb,1.5,2020-01-02,2020-01-02 03:04:05.5,2020-01-02 03:04:05.5+00\n"
    "1,'',a\\b,,,,\n"
    "2,,'c,d',-0.25,1969-12-31,1969-12-31 23:59:59.999999,1969-12-31 23:59:59.999999+00\n"
    "3,'say \"hi\"\n"
    "',p|q,1e+16,0044-03-15 (BC),2005-03-07 13:04:05.123456,2005-03-07 13:04:05.123456+00\n"
    "4,NA,'it\\'s',2.0,2026-11-27,2026-11-27 00:00:00,2026-11-27 00:00:00+00\n"
)
comptime _NO_QUOTE = (
    "k,s,t2,v,d,ts,z\n"
    "0,x;y,a\tb,1.5,2020-01-02,2020-01-02 03:04:05.5,2020-01-02 03:04:05.5+00\n"
    "1,,a\\b,,,,\n"
    "2,,c,d,-0.25,1969-12-31,1969-12-31 23:59:59.999999,1969-12-31 23:59:59.999999+00\n"
    "3,say \"hi\"\n"
    ",p|q,1e+16,0044-03-15 (BC),2005-03-07 13:04:05.123456,2005-03-07 13:04:05.123456+00\n"
    "4,NA,it's,2.0,2026-11-27,2026-11-27 00:00:00,2026-11-27 00:00:00+00\n"
)
comptime _FORMATS = (
    "k,s,t2,v,d,ts,z\n"
    "0,x;y,a\tb,1.5,02/01/2020,02/01/2020 03:04:05.500000 ,02/01/2020 03:04:05.500000 UTC\n"
    "1,\"\",a\\b,,,,\n"
    "2,,\"c,d\",-0.25,31/12/1969,31/12/1969 23:59:59.999999 ,31/12/1969 23:59:59.999999 UTC\n"
    "3,\"say \"\"hi\"\"\n"
    "\",p|q,1e+16,15/03/-43,07/03/2005 13:04:05.123456 ,07/03/2005 13:04:05.123456 UTC\n"
    "4,NA,it's,2.0,27/11/2026,27/11/2026 00:00:00.000000 ,27/11/2026 00:00:00.000000 UTC\n"
)
comptime _DOT_DATES = (
    "k.v.d\n"
    "0.\"1.5\".\"02.01.2020\"\n"
    "1..\n"
    "2.\"-0.25\".\"31.12.1969\"\n"
    "3.1e+16.\"15.03.-43\"\n"
    "4.\"2.0\".\"27.11.2026\"\n"
)
comptime _UNUSED_FORMAT = (
    "k,s\n"
    "0,x;y\n"
    "1,\"\"\n"
    "2,\n"
    "3,\"say \"\"hi\"\"\n"
    "\"\n"
    "4,NA\n"
)
comptime _KS_SEMICOLON_NO_HEADER = (
    "0;\"x;y\"\n"
    "1;\"\"\n"
    "2;\n"
    "3;\"say \"\"hi\"\"\n"
    "\"\n"
    "4;NA\n"
)


comptime _ALL = "(SELECT * FROM u ORDER BY k)"
comptime _ROWS = 5

comptime _EXECUTE = "execute"
comptime _PARSE = "parse"


def _dir(name: String) raises -> String:
    var d = test_tmpdir() + "/shell_copy_csv_options_" + name
    makedirs(d, exist_ok=True)
    return d^


def _assert_only(dir: String, want: List[String]) raises:
    var got = listdir(dir)
    sort(got)
    assert_equal(len(got), len(want), "entries of " + dir)
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def _read(path: String) raises -> List[UInt8]:
    var fh = open(path, "r")
    var bytes = fh.read_bytes()
    fh^.close()
    return bytes^


def _text(path: String) raises -> String:
    return String(unsafe_from_utf8=Span(_read(path)))


def _strings(
    mut sb: SchemaBuilder,
    mut rb: RecordBatchBuilder,
    name: String,
    values: List[String],
    valid: List[Bool],
) raises:
    sb.add_field(Field(name, ArrowType.STRING, True))
    rb.add_column(
        Column.from_string(StringArray.from_strings_with_validity(values, valid))
    )


def _timestamps(
    mut sb: SchemaBuilder,
    mut rb: RecordBatchBuilder,
    name: String,
    at: ArrowType,
    tz: String,
    values: List[Int64],
) raises:
    var arr = PrimitiveArray[DType.int64].allocate_nullable(_ROWS)
    for r in range(_ROWS):
        if r == 1:
            arr._set_null(r)
        else:
            arr.set(r, values[r])
    sb.add_field(Field.timestamp(name, at, tz, True))
    rb.add_column(Column.from_primitive_with_arrow_type[DType.int64](arr^, at))


def _table() raises -> RecordBatch:
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    var k = PrimitiveArray[DType.int64].allocate(_ROWS)
    for x in range(_ROWS):
        k.set(x, Int64(x))
    sb.add_field(Field("k", ArrowType.INT64, False))
    rb.add_column(Column.from_primitive[DType.int64](k^))
    _strings(sb, rb, "s", ["x;y", "", "", "say \"hi\"\n", "NA"], [True, True, False, True, True])
    _strings(sb, rb, "t2", ["a\tb", "a\\b", "c,d", "p|q", "it's"], [True, True, True, True, True])
    var v = PrimitiveArray[DType.float64].allocate_nullable(_ROWS)
    var vs: List[Float64] = [1.5, 0.0, -0.25, 1e16, 2.0]
    var d = PrimitiveArray[DType.int32].allocate_nullable(_ROWS)
    var ds: List[Int32] = [18263, 0, -1, -735160, 20784]
    for r in range(_ROWS):
        if r == 1:
            v._set_null(r)
            d._set_null(r)
        else:
            v.set(r, vs[r])
            d.set(r, ds[r])
    sb.add_field(Field("v", ArrowType.FLOAT64, True))
    rb.add_column(Column.from_primitive[DType.float64](v^))
    sb.add_field(Field("d", ArrowType.DATE32, True))
    rb.add_column(
        Column.from_primitive_with_arrow_type[DType.int32](d^, ArrowType.DATE32)
    )
    var us: List[Int64] = [1577934245500000, 0, -1, 1110200645123456, 1795737600000000]
    _timestamps(sb, rb, "ts", ArrowType.TIMESTAMP_US, "", us)
    _timestamps(sb, rb, "z", ArrowType.TIMESTAMP_US, "UTC", us)
    return rb.build(sb.build())



def _write_parquet(path: String, batch: RecordBatch) raises:
    var bytes = write_record_batch_to_parquet_bytes(batch)
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()


def _shell(name: String) raises -> SqlShell:
    """A shell holding the table `u`, written under this test's own `name`."""
    var shell = SqlShell(workers=2)
    var input = _dir(name + "_input")
    _write_parquet(input + "/u.parquet", _table())
    shell.register_parquet("u", input + "/u.parquet")
    return shell^


def _answer(mut shell: SqlShell, sql: String) raises -> Table:
    try:
        return shell.run(sql)
    except e:
        raise Error("refused " + e.message + " -- " + sql)


def _copy(mut shell: SqlShell, sql: String, rows: Int) raises:
    """Run the COPY `sql` and check its answer: one row, `Count` = `rows`."""
    var batch = _answer(shell, sql).to_record_batch()
    assert_equal(batch.num_rows(), 1, sql)
    assert_equal(batch.schema.field_name(0), "Count")
    assert_equal(Int(batch.column_at(0).as_primitive[DType.int64]().get(0)), rows, sql)


def _file(mut shell: SqlShell, query: String, opts: String, rows: Int, dir: String, name: String) raises -> String:
    """COPY `query` to `dir`/`name` with the options `opts`, and the file's text."""
    var path = dir + "/" + name
    _copy(shell, "COPY " + query + " TO '" + path + "' (" + opts + ")", rows)
    return _text(path)


def _refusal(mut shell: SqlShell, sql: String, step: String, message: String) raises:
    var got_step = String("not refused")
    var got = String("not refused")
    try:
        _ = shell.run(sql)
    except e:
        got_step = e.step
        got = e.message
    assert_equal(got_step, step, sql)
    assert_equal(got, message, sql)


def _parse_message(reason: String, sql: String, column: Int) -> String:
    return "parse: " + reason + " at line 1, column " + String(column)


def _at_end(reason: String, sql: String) -> String:
    """The refusal of the options as a whole: the parser stood on the end of
    the text, one column past its last byte."""
    return _parse_message(reason, sql, sql.byte_length() + 1)


def _cell(batch: RecordBatch, c: Int, r: Int) raises -> String:
    if batch.column_at(c).is_null_at(r):
        return String("NULL")
    var t = batch.schema.field_arrow_type(c)
    if t == ArrowType.INT32:
        return String(Int(batch.column_at(c).as_primitive[DType.int32]().get(r)))
    if t == ArrowType.INT64:
        return String(Int(batch.column_at(c).as_primitive[DType.int64]().get(r)))
    if t == ArrowType.STRING:
        return String(batch.column_as_string(c).get(r))
    raise Error("a column of a type this test does not read: " + batch.schema.field_name(c))


def _rows(mut shell: SqlShell, sql: String) raises -> String:
    """The answer to `sql`: the column names, then each row, cells joined by a
    tab, lines joined by a line feed."""
    var batch = _answer(shell, sql).to_record_batch()
    var out = String("")
    for c in range(batch.num_columns()):
        out += (String("\t") if c > 0 else String("")) + batch.schema.field_name(c)
    for r in range(batch.num_rows()):
        out += "\n"
        for c in range(batch.num_columns()):
            out += (String("\t") if c > 0 else String("")) + _cell(batch, c, r)
    return out^


def test_a_semicolon_and_a_tab() raises:
    var shell = _shell("delimiters")
    var d = _dir("delimiters")
    assert_equal(_file(shell, _ALL, "FORMAT csv, DELIMITER ';'", 5, d, "semi.csv"), String(_SEMICOLON))
    assert_equal(_file(shell, _ALL, "DELIM '\\t'", 5, d, "tab.csv"), String(_TAB))


def test_delim_and_sep_are_delimiter() raises:
    var shell = _shell("aliases")
    var d = _dir("aliases")
    assert_equal(_file(shell, _ALL, "DELIM ';'", 5, d, "delim.csv"), String(_SEMICOLON))
    assert_equal(_file(shell, _ALL, "SEP ';'", 5, d, "sep.csv"), String(_SEMICOLON))


def test_header_false() raises:
    var shell = _shell("header")
    var d = _dir("header")
    assert_equal(_file(shell, _ALL, "SEP '|', HEADER false", 5, d, "pipe.csv"), String(_PIPE_NO_HEADER))
    assert_equal(_file(shell, "(SELECT * FROM u WHERE k < 0)", "HEADER false", 0, d, "empty.csv"), String(""))


def test_null_na() raises:
    var shell = _shell("null")
    var d = _dir("null")
    assert_equal(_file(shell, _ALL, "NULL 'NA'", 5, d, "na.csv"), String(_NULL_NA))
    assert_equal(_file(shell, _ALL, "NULLSTR 'NA'", 5, d, "nullstr.csv"), String(_NULL_NA))


def test_quote_and_escape() raises:
    var shell = _shell("quote")
    var d = _dir("quote")
    assert_equal(_file(shell, _ALL, "QUOTE '''', ESCAPE '\\'", 5, d, "q.csv"), String(_QUOTE_ESCAPE))
    assert_equal(_file(shell, _ALL, "QUOTE ''", 5, d, "none.csv"), String(_NO_QUOTE))


def test_date_and_timestamp_formats() raises:
    var shell = _shell("formats")
    var d = _dir("formats")
    assert_equal(
        _file(shell, _ALL, "DATEFORMAT '%d/%m/%Y', TIMESTAMPFORMAT '%d/%m/%Y %H:%M:%S.%f %Z'", 5, d, "f.csv"),
        String(_FORMATS),
    )
    assert_equal(
        _file(shell, "(SELECT k, v, d FROM u ORDER BY k)", "DATEFORMAT '%d.%m.%Y', DELIMITER '.'", 5, d, "dot.csv"),
        String(_DOT_DATES),
    )


def test_a_format_no_column_uses() raises:
    var shell = _shell("unused")
    var d = _dir("unused")
    assert_equal(
        _file(shell, "(SELECT k, s FROM u ORDER BY k)", "DATEFORMAT '%Q'", 5, d, "u.csv"),
        String(_UNUSED_FORMAT),
    )


def test_compressed_with_options() raises:
    var shell = _shell("gzip")
    var d = _dir("gzip")
    var path = d + "/ks.csv.gz"
    _copy(shell, "COPY (SELECT k, s FROM u ORDER BY k) TO '" + path + "' (DELIMITER ';', HEADER false)", 5)
    var raw = _read(path)
    assert_equal(raw[0], UInt8(0x1F))
    assert_equal(raw[1], UInt8(0x8B))
    var want = String(_KS_SEMICOLON_NO_HEADER)
    assert_equal(
        String(unsafe_from_utf8=Span(Gzip[6].decompress(Span(raw), want.byte_length()))),
        want,
    )


def test_partitioned_files_take_the_options() raises:
    var shell = _shell("partitioned")
    var d = _dir("partitioned")
    var tree = d + "/tree"
    _copy(
        shell,
        "COPY (SELECT k, s, d FROM u ORDER BY k) TO '" + tree + "' (FORMAT csv,"
        " PARTITION_BY (k), DELIMITER ';', HEADER false, NULL 'NA',"
        " DATEFORMAT '%d/%m/%Y')",
        5,
    )
    var want: List[String] = [
        "\"x;y\";02/01/2020\n",
        ";NA\n",
        "NA;31/12/1969\n",
        "\"say \"\"hi\"\"\n\";15/03/-43\n",
        "\"NA\";27/11/2026\n",
    ]
    for k in range(5):
        assert_equal(
            _text(tree + "/k=" + String(k) + "/data_0.csv"), want[k], "k=" + String(k)
        )
    var refused = d + "/refused"
    _refusal(
        shell,
        "COPY (SELECT k, s, d FROM u ORDER BY k) TO '" + refused + "' (FORMAT csv,"
        " PARTITION_BY (k), DATEFORMAT '%Q')",
        _EXECUTE,
        "execute: CSV_DIALECT_INVALID: COPY ... (DATEFORMAT '%Q'): Failed to parse format specifier %Q: Unrecognized format for strftime/strptime: %Q",
    )
    _assert_only(d, ["tree"])


def test_refused_options_touch_no_file() raises:
    var shell = _shell("refused")
    var d = _dir("refused")
    var f = d + "/out.csv"
    var copy = "COPY " + String(_ALL) + " TO '" + f + "' "
    _refusal(
        shell, copy + "(DATEFORMAT '%Q')", _EXECUTE,
        "execute: CSV_DIALECT_INVALID: COPY ... (DATEFORMAT '%Q'): Failed to parse format specifier %Q: Unrecognized format for strftime/strptime: %Q",
    )
    _refusal(
        shell, copy + "(TIMESTAMPFORMAT '')", _EXECUTE,
        "execute: CSV_DIALECT_INVALID: COPY ... (TIMESTAMPFORMAT ''): Failed to parse format specifier : Empty format string",
    )
    _refusal(
        shell, copy + "(TIMESTAMPFORMAT '%H:%M:%S.%n')", _EXECUTE,
        "execute: CSV_DIALECT_UNSUPPORTED: COPY ... (TIMESTAMPFORMAT '%H:%M:%S.%n'): %n, which DuckDB's COPY writes padded with spaces beside another specifier; write %f for the microseconds",
    )
    var sql = copy + "(DELIMITER '||')"
    _refusal(
        shell, sql, _PARSE,
        _at_end(
            "CSV_DIALECT_UNSUPPORTED: COPY ... (DELIMITER '||'): a delimiter of 2 bytes; DuckDB writes only its first byte between the cells, so the delimiter is one byte",
            sql,
        ),
    )
    sql = copy + "(DELIMITER '|', QUOTE '|')"
    _refusal(
        shell, sql, _PARSE,
        _at_end(
            "CSV_DIALECT_INVALID: COPY ... (DELIMITER '|'): QUOTE must not appear in the DELIMITER specification and vice versa",
            sql,
        ),
    )
    sql = copy + "(DELIMITER ';', NULL 'N;A')"
    _refusal(
        shell, sql, _PARSE,
        _at_end(
            "CSV_DIALECT_INVALID: COPY ... (NULL 'N;A'): DELIMITER must not appear in the NULL specification and vice versa",
            sql,
        ),
    )
    sql = copy + "(FORCE_QUOTE k)"
    _refusal(
        shell, sql, _PARSE,
        _parse_message(
            "SQL not supported: COPY option 'force_quote' (FORMAT / COMPRESSION / COMPRESSION_LEVEL / HEADER / ARRAY / PARTITION_BY / DELIMITER / QUOTE / ESCAPE / NULL / DATEFORMAT / TIMESTAMPFORMAT)",
            sql,
            sql.byte_length(),
        ),
    )
    sql = copy + "(FORMAT parquet, DELIMITER ';')"
    _refusal(
        shell, sql, _PARSE,
        _at_end("SQL not supported: COPY option DELIMITER applies to FORMAT 'csv', not 'parquet'", sql),
    )
    _assert_only(d, List[String]())
    # The same COPY without the refused option writes the file.
    _copy(shell, copy + "(DELIMITER ';')", 5)
    _assert_only(d, ["out.csv"])


def test_task_examples_write_what_read_csv_reads() raises:
    var shell = SqlShell(workers=2)
    var d = _dir("task_examples")
    var people = d + "/people.csv"
    var orders = d + "/orders.psv"
    var orders_eu = d + "/orders_eu.csv"
    var scores = d + "/scores.csv"
    var notes = d + "/notes.csv"

    # Example 43: concatenate string columns.
    _copy(
        shell,
        "COPY (SELECT 1 AS id, 'Ana' AS first, 'Q' AS middle, 'Diaz' AS last"
        " UNION ALL SELECT 2, 'Bo', '', 'Lee' UNION ALL SELECT 3, 'Cy', 'R', 'Ito')"
        " TO '" + people + "' (FORMAT csv, HEADER true, QUOTE '')",
        3,
    )
    assert_equal(
        _text(people), "id,first,middle,last\n1,Ana,Q,Diaz\n2,Bo,,Lee\n3,Cy,R,Ito\n"
    )
    assert_equal(
        _rows(shell, "SELECT id, concat(first, ' ', last) AS name FROM read_csv('" + people + "') ORDER BY id"),
        "id\tname\n1\tAna Diaz\n2\tBo Lee\n3\tCy Ito",
    )
    assert_equal(
        _rows(shell, "SELECT id, concat_ws(' ', first, middle, last) AS name FROM read_csv('" + people + "') ORDER BY id"),
        "id\tname\n1\tAna Q Diaz\n2\tBo Lee\n3\tCy R Ito",
    )
    assert_equal(
        _rows(shell, "SELECT id, first || ' ' || middle || ' ' || last AS name FROM read_csv('" + people + "') ORDER BY id"),
        "id\tname\n1\tAna Q Diaz\n2\tNULL\n3\tCy R Ito",
    )

    # Example 100: read a CSV with an odd delimiter and no header.
    _copy(
        shell,
        "COPY (SELECT 1 AS id, 'Ana' AS name, 3 AS qty UNION ALL SELECT 2, 'Bo', 5)"
        " TO '" + orders + "' (FORMAT csv, DELIMITER '|', HEADER true)",
        2,
    )
    _copy(
        shell,
        "COPY (SELECT 3 AS id, 'Cy' AS name, 7 AS qty UNION ALL SELECT 4, 'Di', 2)"
        " TO '" + orders_eu + "' (FORMAT csv, DELIMITER ';', HEADER true)",
        2,
    )
    assert_equal(_text(orders), "id|name|qty\n1|Ana|3\n2|Bo|5\n")
    assert_equal(_text(orders_eu), "id;name;qty\n3;Cy;7\n4;Di;2\n")
    assert_equal(
        _rows(shell, "SELECT * FROM read_csv('" + orders + "', delim = '|') ORDER BY id"),
        "id\tname\tqty\n1\tAna\t3\n2\tBo\t5",
    )
    assert_equal(
        _rows(shell, "SELECT * FROM read_csv('" + orders_eu + "', delim = ';') ORDER BY id"),
        "id\tname\tqty\n3\tCy\t7\n4\tDi\t2",
    )
    _copy(
        shell,
        "COPY (SELECT 1 AS id, 'Ana' AS name, 3 AS qty UNION ALL SELECT 2, 'Bo, Jr.', 5)"
        " TO '" + scores + "' (FORMAT csv, HEADER false)",
        2,
    )
    assert_equal(_text(scores), "1,Ana,3\n2,\"Bo, Jr.\",5\n")
    assert_equal(
        _rows(shell, "SELECT * FROM read_csv('" + scores + "', header = false) ORDER BY column0"),
        "column0\tcolumn1\tcolumn2\n1\tAna\t3\n2\tBo, Jr.\t5",
    )
    _copy(
        shell,
        "COPY (SELECT line FROM (SELECT 1 AS k, 'exported by the till' AS line"
        " UNION ALL SELECT 2, 'id,name' UNION ALL SELECT 3, '1,Ana'"
        " UNION ALL SELECT 4, '2,Bo') AS lines ORDER BY k)"
        " TO '" + notes + "' (FORMAT csv, DELIMITER '|', HEADER false)",
        4,
    )
    assert_equal(_text(notes), "exported by the till\nid,name\n1,Ana\n2,Bo\n")
    assert_equal(
        _rows(shell, "SELECT * FROM read_csv('" + notes + "', skip = 1) ORDER BY id"),
        "id\tname\n1\tAna\n2\tBo",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

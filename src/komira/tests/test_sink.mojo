"""komira._sink and the readers' arguments: what each sink and reader takes
and refuses before the library is called, with no library.

What it holds:
- each codec name a sink takes is its WriteCompression, Parquet's five and
  the text formats' three;
- every refusal by name (ARGUMENT_INVALID at SETUP), with its exact text: a
  codec komira does not write, a compression level, mkdir, lazy, and each CSV
  keyword away from polars' default (a header left out, another separator,
  line terminator or quote, a null value other than "", a byte order mark);
  `null_value=""` and every default are taken;
- a refused value is shown quoted, with `\\`, `"`, newline, carriage return
  and tab escaped;
- a path is made absolute as `files` makes it, a URL is kept as written for
  the library to refuse, and an empty path or one holding a NUL byte is
  refused, also when it is a URL;
- scan_csv refuses a separator that is not one ASCII character;
- each public sink refuses a keyword before it opens the library, naming
  itself, so no file is written.
"""

from std.os import getenv
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import LazyFrame, scan_csv
from komira._sink import (
    csv_options,
    parquet_codec,
    path_of,
    shown,
    text_codec,
    write_options,
)
from komira_error import KomiraError, Stage
from plan_proto.plan_vocabulary import WriteCompression


def _refused(e: KomiraError, text: String) raises:
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "ARGUMENT_INVALID")
    assert_equal(String(e), text)


def test_each_codec_name_is_its_compression() raises:
    assert_equal(parquet_codec("zstd"), WriteCompression.WCOMP_ZSTD)
    assert_equal(parquet_codec("snappy"), WriteCompression.WCOMP_SNAPPY)
    assert_equal(parquet_codec("gzip"), WriteCompression.WCOMP_GZIP)
    assert_equal(parquet_codec("lz4"), WriteCompression.WCOMP_LZ4)
    assert_equal(parquet_codec("uncompressed"), WriteCompression.WCOMP_UNCOMPRESSED)
    assert_equal(text_codec("sink_csv", "uncompressed"), WriteCompression.WCOMP_UNCOMPRESSED)
    assert_equal(text_codec("sink_csv", "gzip"), WriteCompression.WCOMP_GZIP)
    assert_equal(text_codec("sink_ndjson", "zstd"), WriteCompression.WCOMP_ZSTD)


def _parquet_refusal(name: String) -> KomiraError:
    try:
        _ = parquet_codec(name)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "taken")


def _text_refusal(verb: String, name: String) -> KomiraError:
    try:
        _ = text_codec(verb, name)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "taken")


def test_a_codec_komira_does_not_write_is_refused() raises:
    _refused(
        _parquet_refusal("brotli"),
        'sink_parquet(compression="brotli") is not supported: komira writes \'zstd\', \'snappy\', \'gzip\', \'lz4\' or \'uncompressed\'',
    )
    _refused(
        _text_refusal("sink_csv", "snappy"),
        "sink_csv(compression=\"snappy\") is not supported: komira writes 'uncompressed', 'gzip' or 'zstd'",
    )
    _refused(
        _text_refusal("sink_ndjson", "ZSTD"),
        "sink_ndjson(compression=\"ZSTD\") is not supported: komira writes 'uncompressed', 'gzip' or 'zstd'",
    )


def _options_refusal(level: Optional[Int], mkdir: Bool, lazy: Bool) -> KomiraError:
    try:
        write_options("sink_ndjson", level, mkdir, lazy)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "taken")


def test_the_keywords_every_sink_takes() raises:
    write_options("sink_parquet", None, False, False)
    _refused(
        _options_refusal(3, False, False),
        "sink_ndjson(compression_level=3) is not supported: komira writes each codec at its default level",
    )
    _refused(
        _options_refusal(None, True, False),
        "sink_ndjson(mkdir=True) is not supported: komira writes into a directory that exists",
    )
    _refused(
        _options_refusal(None, False, True),
        "sink_ndjson(lazy=True) is not supported: komira writes the file at the call and returns None",
    )


def _csv_refusal(
    include_header: Bool = True,
    separator: String = ",",
    line_terminator: String = "\n",
    quote_char: String = '"',
    null_value: Optional[String] = None,
    include_bom: Bool = False,
) -> KomiraError:
    try:
        csv_options(include_header, separator, line_terminator, quote_char, null_value, include_bom)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "taken")


def test_the_csv_keywords() raises:
    assert_equal(String(_csv_refusal()), "taken")
    assert_equal(String(_csv_refusal(null_value=String(""))), "taken")
    _refused(
        _csv_refusal(include_header=False),
        "sink_csv(include_header=False) is not supported: komira always writes the header line",
    )
    _refused(
        _csv_refusal(separator=";"),
        "sink_csv(separator=\";\") is not supported: komira writes ',' between cells",
    )
    _refused(
        _csv_refusal(line_terminator="\r\n"),
        "sink_csv(line_terminator=\"\\r\\n\") is not supported: komira ends each line with '\\n'",
    )
    _refused(
        _csv_refusal(quote_char="'"),
        "sink_csv(quote_char=\"'\") is not supported: komira quotes a cell with '\"'",
    )
    _refused(
        _csv_refusal(null_value=String("NA")),
        "sink_csv(null_value=\"NA\") is not supported: komira writes NULL as an empty cell",
    )
    _refused(
        _csv_refusal(include_bom=True),
        "sink_csv(include_bom=True) is not supported: komira writes no byte order mark",
    )


def test_a_refused_value_is_shown_escaped() raises:
    assert_equal(shown('a\\b"c\nd\re\tf'), '"a\\\\b\\"c\\nd\\re\\tf"')
    assert_equal(shown(""), '""')


def _path_refusal(path: String) -> KomiraError:
    try:
        _ = path_of(path)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "taken")


def test_a_path_is_made_absolute_and_a_url_kept() raises:
    assert_true(path_of("out.csv").endswith("/out.csv"))
    assert_true(path_of("out.csv").startswith("/"))
    assert_equal(path_of("/data/./x/../out.csv"), "/data/out.csv")
    assert_equal(path_of("S3://bucket/o.csv"), "S3://bucket/o.csv")
    _refused(_path_refusal(""), "location is empty")
    _refused(_path_refusal("s3://bucket/o\0.csv"), "location holds a NUL byte")


def _scan_csv_refusal(separator: String) -> KomiraError:
    try:
        _ = scan_csv("t.csv", separator=separator)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "taken")


def test_scan_csv_takes_one_ascii_separator() raises:
    assert_equal(String(_scan_csv_refusal("\t")), "taken")
    _refused(_scan_csv_refusal(";;"), 'scan_csv separator must be one ASCII character, not ";;"')
    _refused(_scan_csv_refusal(""), 'scan_csv separator must be one ASCII character, not ""')
    _refused(_scan_csv_refusal("é"), 'scan_csv separator must be one ASCII character, not "é"')


def _out(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    return d + "/" + name


def _sink_refusal(frame: LazyFrame, kind: Int, path: String) -> KomiraError:
    try:
        if kind == 0:
            frame.sink_parquet(path, mkdir=True)
        elif kind == 1:
            frame.sink_ndjson(path, compression_level=3)
        elif kind == 2:
            frame.sink_csv(path, include_bom=True)
        elif kind == 3:
            frame.sink_csv(path, null_value=String("NA"))
        elif kind == 4:
            frame.sink_csv(path, lazy=True)
        elif kind == 5:
            frame.sink_parquet(path, compression="brotli")
        else:
            frame.sink_ndjson(path, compression="snappy")
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "written")


def test_each_sink_refuses_before_the_library() raises:
    # The file is not there; scan_csv reads nothing until a frame runs.
    var frame = scan_csv(_out("never.csv"))
    var want: List[String] = [
        "sink_parquet(mkdir=True) is not supported: komira writes into a directory that exists",
        "sink_ndjson(compression_level=3) is not supported: komira writes each codec at its default level",
        "sink_csv(include_bom=True) is not supported: komira writes no byte order mark",
        'sink_csv(null_value="NA") is not supported: komira writes NULL as an empty cell',
        "sink_csv(lazy=True) is not supported: komira writes the file at the call and returns None",
        'sink_parquet(compression="brotli") is not supported: komira writes \'zstd\', \'snappy\', \'gzip\', \'lz4\' or \'uncompressed\'',
        'sink_ndjson(compression="snappy") is not supported: komira writes \'uncompressed\', \'gzip\' or \'zstd\'',
    ]
    for kind in range(len(want)):
        var path = _out("refused_" + String(kind))
        _refused(_sink_refusal(frame, kind, path), want[kind])
        assert_false(exists(path))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

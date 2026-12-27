"""A URL given where a local file path is read is refused by name, on the real
libkomira, by every reader of a file:

- `Session.register_parquet`, `register_csv` and `register_json`,
  `komira.read_parquet`, `read_csv`, `read_feather` and `read_json(lines=True)`,
  `komira.read_orc`,
  and `komira.pl.scan_parquet`, `scan_csv`, `scan_ipc` and `scan_ndjson` pass a string that
  starts with `<letters>://` to the library as written, and the library
  refuses it: an `UnsupportedOperation` with the code `STORAGE_URL_REFUSED`,
  the step "bind" and the status -3, whose text is the reason word for word;
- a store's URL (`s3://`) read as Parquet names the spelling that reads an
  object (`add_sql_binding` with `komira.files`); read as CSV, Arrow IPC or
  JSON it says those objects are not read from an object store yet, and read
  as ORC the same; any other
  scheme (`https://`) says no store of this library reads that scheme; a glob URL is
  refused the same way, not listed;
- SQL's `FROM '<url>.parquet'`, `read_parquet`, `read_csv`, `read_json` and
  `read_avro` refuse the same reasons, with the text `bind: ` before them;
- a relative path that holds `://` after a slash is a path (a missing file,
  not a URL), and so is `pathlib.Path('s3://b/k.parquet')`, which pathlib
  writes as `s3:/b/k.parquet`.

The test is of the `run/` family (python/tests/BUCK): `url_refused_test` runs
on the real libkomira on each supported minor, with the generated plan modules,
protobuf 7.36.2 and pyarrow.

    test_url_refused.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` (`--runtime-dir`, which
the rule passes, is not read).
"""

import contextlib
import os
import pathlib
import sys
import tempfile

import komira
import komira.pl as kpl
from komira import _native

CODE = "STORAGE_URL_REFUSED"


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def reason(url, fmt):
    """The refusal's text of `url` read as `fmt`."""
    head = "{}: '{}' is a URL, and a local file path is read here; ".format(CODE, url)
    if url.split("://")[0].lower() in ("s3", "s3a", "gs", "gcs", "az", "abfs", "abfss"):
        if fmt == "Parquet":
            return head + (
                "bind the objects to a name with add_sql_binding and a files source of this URL (komira.files in"
                " Python), then query the name"
            )
        return head + "{} objects are not read from an object store yet".format(fmt)
    return head + "no store of this library reads '{}://' locations".format(url.split("://")[0].lower())


def refused(call, message):
    """`call` raises exactly the URL refusal `message`; the error."""
    e = raised(call)
    assert type(e) is komira.UnsupportedOperation, repr(e)
    assert e.code == CODE and e.step == "bind" and e.status == -3, (e.code, e.step, e.status)
    assert str(e) == message, str(e)
    return e


@contextlib.contextmanager
def work():
    """A session and a directory removed afterwards."""
    with tempfile.TemporaryDirectory() as d:
        with komira.Session() as s:
            yield s, os.path.realpath(d)


S3_ARROW = "s3://b/k.arrow"
S3_PARQUET = "s3://b/k.parquet"
S3_CSV = "s3://b/k.csv"
S3_JSON = "s3://b/k.jsonl"
S3_ORC = "s3://b/k.orc"


# ---- the tests -----------------------------------------------------------------


def test_session_register_refuses_a_url_by_name():
    with work() as (s, _):
        refused(lambda: s.register_parquet("t", S3_PARQUET), reason(S3_PARQUET, "Parquet"))
        refused(lambda: s.register_csv("t", S3_CSV), reason(S3_CSV, "CSV"))
        refused(lambda: s.register_json("t", S3_JSON), reason(S3_JSON, "JSON"))
        # Nothing was registered.
        assert type(raised(lambda: s.sql("SELECT * FROM t"))) is komira.BindError


def test_komira_readers_refuse_a_url_by_name():
    with work() as (s, _):
        refused(lambda: komira.read_parquet(S3_PARQUET, session=s), reason(S3_PARQUET, "Parquet"))
        refused(lambda: komira.read_csv(S3_CSV, session=s), reason(S3_CSV, "CSV"))
        refused(lambda: komira.read_feather(S3_ARROW, session=s), reason(S3_ARROW, "Arrow IPC"))
        refused(lambda: komira.read_json(S3_JSON, lines=True, session=s), reason(S3_JSON, "JSON"))
        refused(lambda: komira.read_orc(S3_ORC, session=s), reason(S3_ORC, "ORC"))


def test_pl_scans_refuse_a_url_by_name():
    with work() as (s, _):
        refused(lambda: kpl.scan_parquet(S3_PARQUET, session=s), reason(S3_PARQUET, "Parquet"))
        refused(lambda: kpl.scan_csv(S3_CSV, session=s), reason(S3_CSV, "CSV"))
        refused(lambda: kpl.scan_ipc(S3_ARROW, session=s), reason(S3_ARROW, "Arrow IPC"))
        refused(lambda: kpl.scan_ndjson(S3_JSON, session=s), reason(S3_JSON, "JSON"))


def test_a_glob_url_is_refused_not_listed():
    glob = "s3://b/p/*.parquet"
    with work() as (s, _):
        refused(lambda: komira.read_parquet(glob, session=s), reason(glob, "Parquet"))
        refused(lambda: kpl.scan_parquet(glob, session=s), reason(glob, "Parquet"))


def test_another_scheme_is_refused_naming_it():
    url = "https://example.com/k.parquet"
    shouting = "HTTPS://example.com/k.csv"
    with work() as (s, _):
        refused(lambda: s.register_parquet("t", url), reason(url, "Parquet"))
        refused(lambda: komira.read_parquet(url, session=s), reason(url, "Parquet"))
        refused(lambda: kpl.scan_parquet(url, session=s), reason(url, "Parquet"))
        # The scheme is named in lower case, the URL as written.
        e = refused(lambda: komira.read_csv(shouting, session=s), reason(shouting, "CSV"))
        assert str(e).endswith("no store of this library reads 'https://' locations"), str(e)


def test_sql_refuses_a_url_by_name():
    cases = [
        ("SELECT * FROM 's3://b/k.parquet'", S3_PARQUET, "Parquet"),
        ("SELECT * FROM read_parquet('s3://b/k.parquet')", S3_PARQUET, "Parquet"),
        ("SELECT * FROM read_csv('s3://b/k.csv')", S3_CSV, "CSV"),
        ("SELECT * FROM read_json('s3://b/k.jsonl')", S3_JSON, "JSON"),
        ("SELECT * FROM read_avro('s3://b/k.avro')", "s3://b/k.avro", "Avro"),
        ("SELECT * FROM read_parquet('https://example.com/k.parquet')", "https://example.com/k.parquet", "Parquet"),
    ]
    with work() as (s, _):
        for query, url, fmt in cases:
            refused(lambda: s.sql(query), "bind: " + reason(url, fmt))
        # The session still answers.
        assert s.sql("SELECT 1 AS one").to_arrow().to_pylist() == [{"one": 1}]


def test_a_relative_path_holding_a_url_after_a_slash_is_a_path():
    with work() as (s, d):
        here = os.getcwd()
        os.chdir(d)
        try:
            relative = "dir/a://b.parquet"
            absolute = os.path.abspath(relative)
            assert absolute.startswith(d), absolute
            for call in (
                lambda: komira.read_parquet(relative, session=s),
                lambda: kpl.scan_parquet(relative, session=s),
                lambda: s.register_parquet("t", relative),
            ):
                e = raised(call)
                assert isinstance(e, komira.KomiraError), repr(e)
                assert e.code != CODE and CODE not in str(e), str(e)
            # register_parquet's footer reader names the file it looked for,
            # the path made absolute.
            assert absolute in str(raised(lambda: s.register_parquet("t", relative))), absolute
        finally:
            os.chdir(here)


def test_a_pathlib_path_is_a_local_path():
    with work() as (s, d):
        here = os.getcwd()
        os.chdir(d)
        try:
            path = pathlib.Path("s3://b/k.parquet")
            absolute = os.path.abspath(str(path))
            for call in (
                lambda: komira.read_parquet(path, session=s),
                lambda: kpl.scan_parquet(path, session=s),
                lambda: s.register_parquet("t", path),
            ):
                e = raised(call)
                assert isinstance(e, komira.KomiraError), repr(e)
                assert e.code != CODE and CODE not in str(e), str(e)
            assert absolute in str(raised(lambda: s.register_parquet("t", path))), absolute
        finally:
            os.chdir(here)


TESTS = [
    test_session_register_refuses_a_url_by_name,
    test_komira_readers_refuse_a_url_by_name,
    test_pl_scans_refuse_a_url_by_name,
    test_a_glob_url_is_refused_not_listed,
    test_another_scheme_is_refused_naming_it,
    test_sql_refuses_a_url_by_name,
    test_a_relative_path_holding_a_url_after_a_slash_is_a_path,
    test_a_pathlib_path_is_a_local_path,
]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    assert komira.abi_version() >= 1011, komira.abi_version()
    for test in TESTS:
        test()
        print("ok", test.__name__)
    print("url refused: {} cases over libkomira {}".format(len(TESTS), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])

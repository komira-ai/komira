"""`komira.read_csv` and `komira.read_json` on the real libkomira, over the
fixtures, read back as pyarrow through the frame's terminal:

- a CSV file (people.csv: `id`, `name`, `score`, an empty `name` and an empty
  `score`) and a newline-delimited JSON file (events.jsonl: the same columns,
  a `null` name and a record with no `score`) read as the names, types and
  rows the engine infers, NULL where the file has no value;
- each dialect argument is the one the file is read with: `sep="|"` reads
  people_pipe.csv as the same rows, and `header=None` reads every line as a
  row under the names DuckDB gives, column0, column1, column2:
  people_no_header.csv as the same rows and types as people.csv, and
  people.csv with its header line as the first row of three string columns;
- a `pathlib.Path`, a relative path and a path under `~` are resolved when the
  reader is called, so the frame still answers after the working directory and
  HOME change back;
- a missing file and an empty file raise a KomiraError (step "bind"), status
  -3, with the engine's message (its last error), which names the absolute
  path; the session answers the next reader;
- arguments of the wrong type or value raise TypeError or ValueError before
  the library is called, and a closed session raises KomiraError.

    test_register_text.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`; `<dir>/people.csv`,
`<dir>/people_pipe.csv`, `<dir>/people_no_header.csv`, `<dir>/events.jsonl` and
`<dir>/empty.txt` are the fixtures of python/tests/fixtures.
"""

import os
import pathlib
import sys

import pyarrow as pa

import komira
from komira import KomiraError
from komira import _native

# people.csv and people_pipe.csv, in the order of `id`.
PEOPLE = [
    {"id": 1, "name": "ann", "score": 10.5},
    {"id": 2, "name": None, "score": 20.0},
    {"id": 3, "name": "cy", "score": None},
]

# people_no_header.csv, read with header=None: the rows of people.csv under
# DuckDB's names for a file with no header line.
NO_HEADER = [{"column0": r["id"], "column1": r["name"], "column2": r["score"]} for r in PEOPLE]

# events.jsonl, in the order of `id`: the same rows.
EVENTS = PEOPLE

# people.csv read with header=None, in the order of `column0`: its header line
# is a row, sorted after the digits, so every column holds text.
HEADER_AS_ROW = [
    {"column0": "1", "column1": "ann", "column2": "10.5"},
    {"column0": "2", "column1": None, "column2": "20"},
    {"column0": "3", "column1": "cy", "column2": None},
    {"column0": "id", "column1": "name", "column2": "score"},
]


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def is_text(t):
    return pa.types.is_string(t) or pa.types.is_large_string(t) or pa.types.is_string_view(t)


def answer(frame, key):
    """Every row of `frame`, in the order of `key`, and the answer's schema."""
    t = frame.sort_values(key).materialize().to_arrow()
    return t.to_pylist(), t.schema


def check_people_schema(schema):
    """`id` BIGINT, `name` a string and `score` DOUBLE, in the file's order."""
    assert schema.names == ["id", "name", "score"], schema
    assert schema.field("id").type == pa.int64(), schema
    assert is_text(schema.field("name").type), schema
    assert schema.field("score").type == pa.float64(), schema


def check_refused(s, call, path):
    """`call` raises the engine's KomiraError, at step "bind", which names the
    absolute `path`."""
    e = raised(call)
    assert isinstance(e, KomiraError) and e.status == -3 and e.step == "bind", repr(e)
    assert str(e) == _native.load().last_error(s._ctx), str(e)
    assert "'{}'".format(path) in str(e), str(e)


def check_code(call, code, message):
    e = raised(call)
    assert isinstance(e, KomiraError) and e.status == -3, repr(e)
    assert (e.step, e.code) == ("bind", code), (e.step, e.code)
    assert str(e) == message, str(e)


class Fixtures:
    def __init__(self, lib_dir):
        self.lib_dir = lib_dir
        self.people = os.path.join(lib_dir, "people.csv")
        self.pipe = os.path.join(lib_dir, "people_pipe.csv")
        self.no_header = os.path.join(lib_dir, "people_no_header.csv")
        self.events = os.path.join(lib_dir, "events.jsonl")
        self.empty = os.path.join(lib_dir, "empty.txt")


def check_csv_and_json_rows(s, f):
    # A CSV file: the names, types and rows the engine infers, with NULL for
    # an empty field of a string and of a number column.
    got, schema = answer(komira.read_csv(f.people, session=s), "id")
    check_people_schema(schema)
    assert got == PEOPLE, got
    # A JSON file of lines: a null value and a missing key are both NULL.
    got, schema = answer(komira.read_json(f.events, lines=True, session=s), "id")
    check_people_schema(schema)
    assert got == EVENTS, got
    # The polars shape reads the same files as the same rows.
    import komira.pl as kpl

    t = kpl.scan_csv(f.people, session=s).sort("id").collect().to_arrow()
    check_people_schema(t.schema)
    assert t.to_pylist() == PEOPLE, t.to_pylist()
    t = kpl.scan_ndjson(f.events, session=s).sort("id").collect().to_arrow()
    check_people_schema(t.schema)
    assert t.to_pylist() == EVENTS, t.to_pylist()


def check_dialect(s, f):
    got, schema = answer(komira.read_csv(f.pipe, sep="|", session=s), "id")
    check_people_schema(schema)
    assert got == PEOPLE, got
    # No header line: the columns are column0, column1, ... as DuckDB names
    # them, and every line is a row.
    got, schema = answer(komira.read_csv(f.no_header, header=None, session=s), "column0")
    assert schema.names == ["column0", "column1", "column2"], schema
    assert schema.field("column0").type == pa.int64(), schema
    assert is_text(schema.field("column1").type), schema
    assert schema.field("column2").type == pa.float64(), schema
    assert got == NO_HEADER, got
    # A header line read with header=None is a row like the others, so every
    # column holds text.
    got, schema = answer(komira.read_csv(f.people, header=None, session=s), "column0")
    assert schema.names == ["column0", "column1", "column2"], schema
    assert all(is_text(t) for t in schema.types), schema
    assert got == HEADER_AS_ROW, got
    # The polars shape's separator and has_header.
    import komira.pl as kpl

    t = kpl.scan_csv(f.pipe, separator="|", session=s).sort("id").collect().to_arrow()
    assert t.to_pylist() == PEOPLE, t.to_pylist()
    t = kpl.scan_csv(f.no_header, has_header=False, session=s).sort("column0").collect().to_arrow()
    assert t.to_pylist() == NO_HEADER, t.to_pylist()


def check_paths(s, f):
    # A pathlib.Path, a relative path and a path under `~`, resolved when the
    # reader is called: each frame still answers once the working directory
    # and HOME are put back (the runner writes its result to a path relative
    # to where the action started).
    frames = {
        "by_path": komira.read_csv(pathlib.Path(f.people), session=s),
        "by_path_j": komira.read_json(pathlib.Path(f.events), lines=True, session=s),
    }
    cwd, home = os.getcwd(), os.environ.get("HOME")
    try:
        os.chdir(f.lib_dir)
        frames["rel"] = komira.read_csv("people.csv", session=s)
        frames["rel_j"] = komira.read_json("events.jsonl", lines=True, session=s)
        os.environ["HOME"] = f.lib_dir
        frames["home"] = komira.read_csv("~/people.csv", session=s)
        frames["home_j"] = komira.read_json("~/events.jsonl", lines=True, session=s)
    finally:
        os.chdir(cwd)
        if home is None:
            os.environ.pop("HOME", None)
        else:
            os.environ["HOME"] = home
    for name, frame in frames.items():
        got, _ = answer(frame, "id")
        assert got == PEOPLE, (name, got)


def check_refusals(s, f):
    # A missing file, given as a relative path, and an empty file: the
    # engine's message names the absolute path.
    gone = os.path.join(os.getcwd(), "no_such_file.csv")
    check_refused(s, lambda: komira.read_csv("no_such_file.csv", session=s), gone)
    check_refused(s, lambda: komira.read_json("no_such_file.csv", lines=True, session=s), gone)
    check_refused(s, lambda: komira.read_csv(f.empty, session=s), f.empty)
    check_refused(s, lambda: komira.read_json(f.empty, lines=True, session=s), f.empty)
    # A refused reader leaves the session usable.
    got, _ = answer(komira.read_csv(f.people, session=s), "id")
    assert got == PEOPLE, got


def check_arguments(s, f):
    # Arguments are checked before the library is called.
    e = raised(lambda: komira.read_csv(3, session=s))
    assert type(e) is TypeError and str(e) == "path must be a str or os.PathLike[str], not int", repr(e)
    e = raised(lambda: komira.read_csv(f.people.encode(), session=s))
    assert type(e) is TypeError and str(e) == "path must be a str or os.PathLike[str], not bytes", repr(e)
    e = raised(lambda: komira.read_csv(f.people + "\0", session=s))
    assert type(e) is ValueError and str(e) == "path holds a NUL byte", repr(e)
    e = raised(lambda: komira.read_json(3, lines=True, session=s))
    assert type(e) is TypeError and str(e) == "expected str, bytes or os.PathLike object, not int", repr(e)
    for sep in ("", ",,", "é"):
        e = raised(lambda: komira.read_csv(f.people, sep=sep, session=s))
        want = "delimiter must be one ASCII character, not {!r}".format(sep)
        assert type(e) is ValueError and str(e) == want, repr(e)
    e = raised(lambda: komira.read_csv(f.people, sep=b",", session=s))
    assert type(e) is TypeError and str(e) == "delimiter must be a str, not bytes", repr(e)


CHECKS = [
    check_csv_and_json_rows,
    check_dialect,
    check_paths,
    check_refusals,
    check_arguments,
]


def main(args):
    # Absolute, since the paths the rule passes are relative to where the
    # action started.
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    assert komira.abi_version() >= 2000, komira.abi_version()
    f = Fixtures(lib_dir)

    failed = []
    with komira.Session() as s:
        for check in CHECKS:
            try:
                check(s, f)
                print("ok", check.__name__)
            except Exception as e:  # every check runs, and each failure is listed
                failed.append(check.__name__)
                print("FAIL", check.__name__, "{}: {}".format(type(e).__name__, e))
    if failed:
        raise SystemExit("register_text: {} checks failed: {}".format(len(failed), ", ".join(failed)))

    # A closed session refuses both readers.
    assert s.closed
    for call in (
        lambda: komira.read_csv(f.people, session=s),
        lambda: komira.read_json(f.events, lines=True, session=s),
    ):
        e = raised(call)
        assert type(e) is KomiraError and str(e) == "the session is closed" and e.status is None, repr(e)
    print("register_text: libkomira {} reads CSV and JSON files".format(komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])

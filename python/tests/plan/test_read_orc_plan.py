"""`komira.read_orc` (komira/_orc.py) with no libkomira: a session stand-in
whose ORC binding call answers the `WireScanBinding` of a file of the columns
it is given, as `komira_orc_binding` answers it, and records the paths it was
asked about. Checked:

- the frame is a scan of the binding the library answered, in the file's
  columns and order, and the plan it encodes carries those binding bytes
  whole (the binding is the library's, never rebuilt in Python);
- `columns` keeps the named columns in the file's order, not the list's, as
  pandas' `read_orc` does: a list in another order, a tuple, a name given
  twice, one column, every column (no projection at all); a name the file
  lacks raises `KeyError` naming it and the file's columns;
- refused before the library is asked: `columns` that is not a list or tuple
  of str, an empty `columns`, `dtype_backend` and `filesystem` other than
  their defaults (by keyword and by position), and a session that is not a
  `Session`;
- the path is expanded (`~`, relative) before the library is asked, and the
  signature is pandas' (`path, columns, dtype_backend, filesystem`) with the
  session as a keyword.

    test_read_orc_plan.py
"""

import inspect
import os
import sys
import tempfile

import komira
from komira._errors import UnsupportedOperation
from komira._ops import ColRef, Field, Project
from komira import _ops
from komira._plan._wire import arrow_id, field, pb, vocab


# Never opened: the stand-in answers its binding.
PATH = os.path.join(tempfile.gettempdir(), "read_orc_plan_input.orc")
FIELDS = (("id", "int64"), ("label", "string"), ("nint", "int64"), ("nflt", "float64"))
COLS = tuple(name for name, _ in FIELDS)
SCAN = _ops.scan(PATH, "orc", tuple(Field(n, t) for n, t in FIELDS))


class OrcFileSession(komira.Session):
    """A session with no library whose ORC binding call answers the
    `WireScanBinding` of a file of `FIELDS`, and records the paths it was
    asked about."""

    def __init__(self):
        self.paths = []

    def _binding(self, path):
        return pb.WireScanBinding(
            kind_name="komira.orc",
            name=path,
            schema=pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in FIELDS]),
            orientation=vocab.SOURCE_KIND_COLUMNAR,
            variant_tag=vocab.SOURCE_VARIANT_ORC,
            snapshot_token=17,
        ).SerializeToString()

    def _orc_binding(self, path):
        self.paths.append(path)
        return self._binding(path)


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


def items(columns):
    return tuple((n, ColRef(n)) for n in columns)


def test_read_orc_is_a_scan_of_the_binding_the_library_answered():
    session = OrcFileSession()
    df = komira.read_orc(PATH, session=session)
    assert session.paths == [PATH]
    assert df.columns == list(COLS), df.columns
    assert df._plan == SCAN
    plan = pb.WirePlanEnvelope.FromString(df._plan_bytes()).plan
    assert plan.WhichOneof("node") == "scan"
    binding = plan.scan.source.binding
    assert binding.SerializeToString() == session._binding(PATH)
    assert (binding.kind_name, binding.name, binding.variant_tag) == ("komira.orc", PATH, vocab.SOURCE_VARIANT_ORC)
    assert [f.name for f in plan.output_schema.fields] == list(COLS)


def test_read_orc_columns_keeps_the_file_order_not_the_lists():
    session = OrcFileSession()
    df = komira.read_orc(PATH, ["nflt", "id"], session=session)
    assert df.columns == ["id", "nflt"]
    assert df._plan == Project(SCAN, items(("id", "nflt")))
    df = komira.read_orc(PATH, columns=("label", "nint", "id"), session=session)
    assert df.columns == ["id", "label", "nint"]
    assert df._plan == Project(SCAN, items(("id", "label", "nint")))
    # A name given twice is one column, as pyarrow reads it.
    assert komira.read_orc(PATH, ["nint", "id", "nint"], session=session).columns == ["id", "nint"]
    assert komira.read_orc(PATH, ["label"], session=session)._plan == Project(SCAN, items(("label",)))
    # Every column, in any order, is the file's columns: no projection at all.
    assert komira.read_orc(PATH, list(reversed(COLS)), session=session)._plan == SCAN
    assert komira.read_orc(PATH, None, session=session)._plan == SCAN


def test_read_orc_columns_naming_a_column_the_file_lacks_raises_key_error():
    session = OrcFileSession()
    refuses(
        lambda: komira.read_orc(PATH, ["id", "zz"], session=session),
        KeyError,
        "no column named 'zz' in this frame; the frame's columns are: id, label, nint, nflt",
    )
    # The file's columns are learned from the library first.
    assert session.paths == [PATH]


def test_read_orc_columns_must_be_a_non_empty_list_of_names_before_any_library_call():
    session = OrcFileSession()
    for columns in ("id", b"id", 3, {"id"}, {"id": 1}):
        message = f"read_orc: columns must be a list of column names, not a {type(columns).__name__}"
        refuses(lambda: komira.read_orc(PATH, columns, session=session), TypeError, message)
        refuses(lambda: komira.read_orc(PATH, columns=columns, session=session), TypeError, message)
    for columns, bad in ((["id", 1], "int"), ((b"id",), "bytes"), ([None], "NoneType")):
        refuses(
            lambda: komira.read_orc(PATH, columns, session=session),
            TypeError,
            f"read_orc: a column name is a str, not a {bad}",
        )
    message = (
        "read_orc(columns=[]) selects no column, and a komira frame has at least one: "
        "leave columns out to read every column"
    )
    refuses(lambda: komira.read_orc(PATH, [], session=session), ValueError, message)
    refuses(lambda: komira.read_orc(PATH, (), session=session), ValueError, message)
    assert session.paths == []


def test_read_orc_refuses_dtype_backend_and_filesystem_before_any_library_call():
    session = OrcFileSession()
    backend = (
        "read_orc(dtype_backend={!r}) is not read: a frame's types are Arrow types until to_pandas(); "
        "leave dtype_backend out"
    )
    for value in ("pyarrow", "numpy_nullable", None):
        refuses(
            lambda: komira.read_orc(PATH, dtype_backend=value, session=session),
            UnsupportedOperation,
            backend.format(value),
        )
        refuses(
            lambda: komira.read_orc(PATH, None, value, session=session),
            UnsupportedOperation,
            backend.format(value),
        )
    filesystem = (
        "read_orc(filesystem={!r}) reads through a filesystem object, which komira does not take: "
        "pass the path of a local file"
    )
    for value in ("local", object, 0):
        refuses(
            lambda: komira.read_orc(PATH, filesystem=value, session=session),
            UnsupportedOperation,
            filesystem.format(value),
        )
    refuses(
        lambda: komira.read_orc(PATH, None, filesystem="local", session=session),
        UnsupportedOperation,
        filesystem.format("local"),
    )
    assert session.paths == []


def test_read_orc_refuses_a_session_that_is_not_a_session_before_any_library_call():
    for session in ("x", object()):
        message = f"session must be a komira Session, not {type(session).__name__}"
        refuses(lambda: komira.read_orc(PATH, session=session), TypeError, message)


def test_read_orc_expands_the_path_before_the_library_is_asked():
    session = OrcFileSession()
    komira.read_orc(os.path.join("data", "..", "x.orc"), session=session)
    komira.read_orc(os.path.join("~", "x.orc"), session=session)
    assert session.paths == [
        os.path.abspath("x.orc"),
        os.path.abspath(os.path.expanduser(os.path.join("~", "x.orc"))),
    ]


def test_read_orc_has_the_signature_of_pandas_read_orc_with_the_session_as_a_keyword():
    params = inspect.signature(komira.read_orc).parameters
    assert list(params) == ["path", "columns", "dtype_backend", "filesystem", "session"], list(params)
    assert params["columns"].default is None and params["filesystem"].default is None
    assert repr(params["dtype_backend"].default) == "<no_default>"
    assert params["session"].kind is inspect.Parameter.KEYWORD_ONLY and params["session"].default is None
    assert "read_orc" in komira.__all__ and komira.read_orc.__module__ == "komira._orc"


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("read_orc plan: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)

"""komira.pl's `scan_ipc` as a plan, with no library.

The frame is a scan of a stand-in session, a `Session` whose Arrow IPC binding
call answers the `WireScanBinding` of a file of the columns written here. Checked:

- `scan_ipc(path)` asks the session for the binding of the absolute path (with
  `~` expanded) and builds a `Scan` of format "arrow" over the columns the
  binding names, at each codec spelling of the binding; its columns and schema
  are the binding's, derived without running;
- `collect()` hands the session the bytes of a `WirePlanEnvelope` whose one
  node is a scan of the binding, whole: its kind, path and variant;
- a list or tuple of files is refused before the library is asked, a path that
  is not a path is a `TypeError`, and a session that is not a `Session` is a
  `TypeError`;
- a frame over the file takes the verbs as any scan does (`filter`, `select`).

The test loads no library and is of the `pl/` family (python/tests/BUCK): it
runs on each supported minor, with the generated plan modules, protobuf 7.36.2
and pyarrow.

    test_pl_readers.py
"""

import os
import tempfile

import pyarrow as pa

import komira.pl as kpl
from komira import Session, UnsupportedOperation
from komira._ops import ColRef, Compare, Field, Filter, Lit, Project, Scan
from komira._plan._wire import arrow_id, field, pb, vocab

# Never opened: the stand-in answers its binding.
PATH = os.path.join(tempfile.gettempdir(), "readers_input.arrow")
TYPES = [("id", "int64"), ("x", "float64"), ("g", "string"), ("ok", "bool"), ("d", "date32")]


class StandIn(Session):
    """A session with no library: the Arrow IPC binding of a file of TYPES in
    the codec spelling `variant`, the paths asked about and the plans run."""

    def __init__(self, variant=vocab.SOURCE_VARIANT_ARROW_UNCOMPRESSED):
        self.variant = variant
        self.paths = []
        self.ran = []

    def _arrow_binding(self, path):
        self.paths.append(path)
        binding = pb.WireScanBinding(
            kind_name="komira.arrow.ipc",
            name=path,
            schema=pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in TYPES]),
            orientation=vocab.SOURCE_KIND_COLUMNAR,
            variant_tag=self.variant,
        )
        return binding.SerializeToString()

    def _plan_stream(self, plan, progress=None):
        self.ran.append(plan)
        return "result"

    def close(self):
        pass


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


def test_scan_ipc_is_a_scan_of_the_binding_at_each_codec():
    for variant in (
        vocab.SOURCE_VARIANT_ARROW_UNCOMPRESSED,
        vocab.SOURCE_VARIANT_ARROW_LZ4_FRAME,
        vocab.SOURCE_VARIANT_ARROW_ZSTD,
    ):
        session = StandIn(variant)
        lf = kpl.scan_ipc(PATH, session=session)
        assert session.paths == [PATH]
        assert lf.columns == [n for n, _ in TYPES]
        assert lf._plan == Scan(PATH, "arrow", tuple(Field(n, t) for n, t in TYPES))
        assert lf.schema == {
            "id": pa.int64(), "x": pa.float64(), "g": pa.string(), "ok": pa.bool_(), "d": pa.date32(),
        }, lf.schema
        assert lf.collect() == "result"
        plan = pb.WirePlanEnvelope.FromString(session.ran[-1]).plan
        assert plan.WhichOneof("node") == "scan"
        binding = plan.scan.source.binding
        assert (binding.kind_name, binding.name, binding.variant_tag) == ("komira.arrow.ipc", PATH, variant)
        assert plan.scan.source_kind == vocab.SOURCE_KIND_COLUMNAR
        assert [f.name for f in plan.output_schema.fields] == [n for n, _ in TYPES]


def test_scan_ipc_takes_the_verbs_of_any_scan():
    session = StandIn()
    lf = kpl.scan_ipc(PATH, session=session).filter(kpl.col("id") > 1).select("g", "id")
    scan = Scan(PATH, "arrow", tuple(Field(n, t) for n, t in TYPES))
    filtered = Filter(scan, Compare("gt", ColRef("id"), Lit(1)))
    assert lf._plan == Project(filtered, (("g", ColRef("g")), ("id", ColRef("id"))))
    lf.collect()
    assert pb.WirePlanEnvelope.FromString(session.ran[-1]).plan.WhichOneof("node") == "project"


def test_scan_ipc_expands_the_path_before_the_library_is_asked():
    session = StandIn()
    kpl.scan_ipc(os.path.join("a", "..", "x.arrow"), session=session)
    kpl.scan_ipc(os.path.join("~", "x.arrow"), session=session)
    assert session.paths == [
        os.path.abspath("x.arrow"),
        os.path.abspath(os.path.expanduser(os.path.join("~", "x.arrow"))),
    ]


def test_scan_ipc_refuses_what_it_cannot_read_before_the_library_is_asked():
    session = StandIn()
    refuses(
        lambda: kpl.scan_ipc([PATH, PATH], session=session),
        UnsupportedOperation,
        "scan_ipc: a list of files is not supported yet; read one file",
    )
    refuses(lambda: kpl.scan_ipc(7, session=session), TypeError, "path must be a str or os.PathLike[str], not int")
    refuses(lambda: kpl.scan_ipc(PATH, session="s"), TypeError, "session must be a komira.Session, not str")
    assert session.paths == []


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("pl_readers: {} tests passed".format(len(tests)))


if __name__ == "__main__":
    main()

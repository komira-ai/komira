"""A Python UDF declared with the public `@komira.udf` (or a plain function),
added to a frame as a column with `Series.map` and run by the komira/python
runtime of the installed komira wheel, its answers held to a plain Python loop
over the same rows (python/BUCK, `udf_installed_test`).

    <prefix>/bin/python3.13 -I test_udf_installed.py --site <dir>
        [--host-lib <lib>]... --udf-host <udf_host.py>

Run by wheel_install_run.py, which installed komira, pyarrow and protobuf into
`--site` and starts this from an empty working directory. No engine hosts a
UDF runtime but through a session (below), so the runtime's own checks host it
here through its C ABI with `--udf-host` (python/tests/udf_host.py, the host of
the runtime's own tests). In order:

- `import komira` is the package installed in `--site`, and the wheel carries
  the runtime at `<site>/komira/_lib/libkomira_udf_python.so`;
- a module of the user's own, written to a new directory that is no
  installed distribution, declares the functions with `komira.udf`;
  each call, over the columns of a frame `komira.read_parquet` made of a
  Parquet file, encodes as a UdfRef whose code is a bundle of that module, and
  a row function's explicit read set (`columns=`) is its UdfRef's read set;
- the runtime opened from the installed wheel starts its zygote with this
  interpreter and the installed `komira._udf.zygote`, forks a worker, and the
  worker's answers over the file's columns equal a Python loop over the same
  rows: a scalar function of two int64 columns (nulls, the int64 edges halved,
  zero and negatives), a scalar string function (empty, non-ASCII, null) and a
  column function over Arrow arrays, and each answers an empty batch with no
  rows;
- a result past int64 is refused by its row, and the instance answers the
  next batch;
- a code object of the same module whose function gives another answer, run
  by a fresh runtime, is found unequal to the loop by the same comparison,
  which names the first row that differs: the check fails on a wrong worker
  answer;
- the row function with the read set is refused by the runtime, which does
  not run that shape yet, with the field it does not read;
- the engine runs a frame whose column `df.assign(t=df["a"].map(f))` added
  at `materialize()`: the session sets the wheel's runtime on its context and
  writes the code objects its plan names, and the `t` column equals the loop
  row for row, the other columns are untouched, and a second `materialize()`
  of the same frame gives the same answer; so do a string function, a plain
  function given every value (`na_action=None`, a null as None) and given no
  null (`na_action="ignore"`), and a column function over Arrow arrays;
- over a file of many row groups, which reaches the engine in more than one
  batch, every row's `t` is the loop's for that row's own `a` (each row's `a`
  is different, so an answer given to another row does not match), and
  sorted by id the column equals the loop over the file's rows in order;
- a function that raises on a row is refused as `UDF_RAISED` with its row, a
  function that kills its worker is refused as `UDF_WORKER_CRASHED` and the
  next `materialize()` of the first frame runs in a new worker; a call inside
  a larger expression (`map(f) + 1`) is refused by the engine as
  `LOWERING_UDF_UNSERVED`; a frame of a session of its own runs, and closing
  that session removes its scratch tree; a SQL query naming the function is
  refused at `sql()` by its exact message;
- a module whose row function reads a column outside its `columns=` is
  refused as it is imported, with `UDF_FIELD_NOT_DECLARED`;
- no zygote or worker of a runtime hosted here outlives its shutdown.

Any failure raises; its last traceback line is what a failing run names.
"""

import ctypes
import hashlib
import importlib
import importlib.util
import os
import sys
import tempfile

_VALUED = ("--site", "--udf-host")

I64_MIN, I64_MAX = -(2**63), 2**63 - 1

# The user's module: the functions a user writes, in a file of their own.
USER_MODULE = "user_udfs"

USER_SOURCE = '''\
import os
import signal

import pyarrow.compute as pc

import komira


@komira.udf
def score(a: int, b: int) -> int:
    if a is None or b is None:
        return None
    return a * 3 - b


@komira.udf
def triple(a: int) -> int:
    return a * 3 - 1


@komira.udf
def tag(s: str) -> str:
    return None if s is None else "<" + s.upper() + ">"


def plain_tag(s: str) -> str:
    return "(none)" if s is None else s.lower()


@komira.udf(kind="map_batches_column", return_dtype="int64")
def shifted(values):
    return pc.subtract(values, 7)


@komira.udf
def boom(a: int) -> int:
    if a == 7:
        raise ValueError("seven is refused")
    return a


@komira.udf
def die(a: int) -> int:
    if a == 7:
        os.kill(os.getpid(), signal.SIGKILL)
    return a


@komira.udf(kind="row", return_dtype="int64", columns=("a", "b"))
def row_total(r):
    return r.a + r.b
'''

# A module whose row function reads `b`, which its read set leaves out.
OUTSIDE_MODULE = "user_outside"

OUTSIDE_SOURCE = '''\
import komira


@komira.udf(kind="row", return_dtype="int64", columns=["a"])
def outside(r):
    return r.a + r.b
'''

# The rows of the file of many row groups, by id: `a` is a different value on
# every row, so a value the engine gave another row's call does not match.
BIG_ROWS = 200_000
BIG_GROUP = 20_000


# The same module with `score` answering one more than it should.
WRONG_SOURCE = USER_SOURCE.replace("return a * 3 - b", "return a * 3 - b + 1")

# The rows of the Parquet file: nulls in each column, int64's edges halved,
# zero, negatives, and strings empty, non-ASCII and null.
ROWS = {
    "a": [0, 1, -1, 7, I64_MAX // 6, I64_MIN // 6, None, 5, -300],
    "b": [0, 2, -2, 1, 3, -3, 4, None, 300],
    "s": ["", "ab", "Zürich", None, "x y", "ß", "a", "Q", "mixed Case"],
}


def parse(argv):
    opts = {"host_lib": []}
    i = 0
    while i < len(argv):
        flag = argv[i]
        if i + 1 >= len(argv):
            raise SystemExit("test_udf_installed: flag {} needs a value".format(flag))
        if flag == "--host-lib":
            opts["host_lib"].append(argv[i + 1])
        elif flag in _VALUED:
            opts[flag[2:].replace("-", "_")] = argv[i + 1]
        else:
            raise SystemExit("test_udf_installed: unknown flag {}".format(flag))
        i += 2
    for flag in _VALUED:
        if flag[2:].replace("-", "_") not in opts:
            raise SystemExit("test_udf_installed: {} is required".format(flag))
    return opts


def load_path(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def same_as_loop(what, got, want):
    """Raises unless the worker's answer `got` is the loop's `want`, row for
    row, naming the first row that differs."""
    if len(got) != len(want):
        raise AssertionError("{}: the worker answered {} rows, the loop {}".format(what, len(got), len(want)))
    for i, (g, w) in enumerate(zip(got, want)):
        if g != w or type(g) is not type(w):
            raise AssertionError("{}: row {}: the worker answered {!r}, the loop {!r}".format(what, i, g, w))


class Planned:
    """The UdfRefs of one frame's UDF columns, and the spec the runtime is
    given for each, built from the UdfRef alone as an engine would."""

    def __init__(self, h, pa, pb, vocab):
        self.h, self.pa, self.pb, self.vocab = h, pa, pb, vocab
        self.shapes = {
            pb.SCALAR: h.SHAPE_SCALAR,
            pb.ROW: h.SHAPE_ROW,
            pb.MAP_BATCHES_COLUMN: h.SHAPE_MAP_BATCHES_COLUMN,
        }
        self.forms = {pb.PACKAGE: h.FORM_PACKAGE, pb.BUNDLE: h.FORM_BUNDLE}
        self.null_modes = {pb.UDF_NULL_MANUAL: h.NULL_MANUAL, pb.UDF_NULL_PROPAGATE: h.NULL_PROPAGATE}
        self.types = {"int64": pa.int64(), "string": pa.string(), "large_string": pa.large_string()}

    def arrow_type(self, wire_field):
        name = self.vocab.ArrowType.Name(wire_field.arrow_type_id + 1).removeprefix("ARROW_TYPE_").lower()
        assert name in self.types, "the test reads no column of the wire type {}".format(name)
        return self.types[name]

    def spec(self, ref, code_root, code=None):
        return self.h.Spec(
            ref.code.entry,
            shape=self.shapes[ref.kind],
            form=self.forms[ref.code.form],
            args=[("a%d" % i, self.arrow_type(f)) for i, f in enumerate(ref.arg_types)],
            result=self.arrow_type(ref.return_type),
            null_mode=self.null_modes[ref.null_mode],
            code=[(c.role, c.sha256) for c in ref.code.code] if code is None else code,
            code_root=code_root,
            desc=ref.code.descriptor,
            descriptor_version=ref.code.descriptor_version,
        )


def as_args(inst, *columns):
    """The columns as the instance's argument types: what the frame's scan
    reads them as (a Parquet string column is `large_string`)."""
    return [c.cast(t) for c, (_, t) in zip(columns, inst.spec.args)]


def instance(env, planned, ref, code=None):
    rt = env.runtime()
    udf = rt.load_ok(planned.spec(ref, env.code_root, code))
    return rt.open_context_ok().open_instance_ok(udf)


def main(argv):
    opts = parse(argv)
    for lib in opts["host_lib"]:
        ctypes.CDLL(lib, mode=ctypes.RTLD_GLOBAL)

    site = os.path.realpath(opts["site"])
    import komira

    init = os.path.realpath(komira.__file__)
    assert init == os.path.join(site, "komira", "__init__.py"), "komira was imported from {}, not from {}".format(init, site)
    lib_dir = os.path.join(site, "komira", "_lib")
    runtime_lib = os.path.join(lib_dir, "libkomira_udf_python.so")
    assert os.path.isfile(runtime_lib), "the wheel carries no {}: {}".format(runtime_lib, sorted(os.listdir(lib_dir)))

    import pyarrow as pa
    import pyarrow.parquet as pq

    from komira._capture import write_code
    from komira._ops import ColRef, Project
    from komira._plan import encode_plan
    from komira.plan.v1 import plan_pb2 as pb
    from komira.plan.v1 import plan_vocabulary_pb2 as vocab

    h = load_path("udf_host", opts["udf_host"])
    zygote = os.path.realpath(h.zygote_path())
    assert zygote == os.path.join(site, "komira", "_udf", "zygote.py"), "the zygote is {}, not the installed one".format(zygote)
    planned = Planned(h, pa, pb, vocab)

    with tempfile.TemporaryDirectory(dir=os.getcwd()) as work:
        user_dir = os.path.join(work, "user")
        os.mkdir(user_dir)
        with open(os.path.join(user_dir, USER_MODULE + ".py"), "w", encoding="utf-8") as f:
            f.write(USER_SOURCE)
        sys.path.insert(0, user_dir)
        user = importlib.import_module(USER_MODULE)

        path = os.path.join(work, "t.parquet")
        table = pa.table({"a": pa.array(ROWS["a"], pa.int64()), "b": pa.array(ROWS["b"], pa.int64()), "s": pa.array(ROWS["s"], pa.string())})
        pq.write_table(table, path)
        frame = komira.read_parquet(path)

        def planned_frame(*items):
            plan = Project(frame._plan, tuple(items))
            return plan, encode_plan(plan, frame._sources)

        # Each function's call over the frame's columns, encoded as the plan
        # door takes it; the code a bundle of the user's module.
        refs = {}
        for name, call in [
            ("score", user.score.expr(ColRef("a"), ColRef("b"))),
            ("tag", user.tag.expr(ColRef("s"))),
            ("shifted", user.shifted.expr(ColRef("a"))),
            ("row_total", user.row_total.expr()),
            ("boom", user.boom.expr(ColRef("a"))),
            ("die", user.die.expr(ColRef("a"))),
        ]:
            _, envelope = planned_frame((name, call))
            assert len(envelope.udfs) == 1, "{}: {} UdfRefs".format(name, len(envelope.udfs))
            ref = envelope.udfs[0]
            assert ref.code.runtime == "komira/python", "{}: runtime {}".format(name, ref.code.runtime)
            assert ref.code.form == pb.BUNDLE, "{}: the user's module is not a bundle".format(name)
            refs[name] = ref
        assert refs["score"].kind == pb.SCALAR and len(refs["score"].arg_types) == 2
        assert refs["shifted"].kind == pb.MAP_BATCHES_COLUMN
        assert refs["row_total"].kind == pb.ROW
        assert user.row_total.spec().read_set == ("a", "b"), user.row_total.spec().read_set
        assert refs["row_total"].HasField("read_set") and list(refs["row_total"].read_set.columns) == ["a", "b"], refs["row_total"].read_set
        assert [f.name for f in refs["row_total"].arg_types] == ["a", "b"], [f.name for f in refs["row_total"].arg_types]
        assert not refs["score"].HasField("read_set"), "a scalar function's UdfRef carries a read set"

        # The worker must import the module from its bundle, as a user's
        # engine would, not from the directory this process imported it from:
        # the session's runtime takes its sys.path when it is first set, at
        # the first materialize below.
        sys.path.remove(user_dir)

        columns = {n: table.column(n).combine_chunks() for n in ROWS}
        # The plain Python computations the worker's answers are held to.
        loop_score = [None if a is None or b is None else a * 3 - b for a, b in zip(ROWS["a"], ROWS["b"])]
        loop_tag = [None if s is None else "<" + s.upper() + ">" for s in ROWS["s"]]
        loop_shifted = [None if a is None else a - 7 for a in ROWS["a"]]
        assert loop_score == [user.score(a, b) for a, b in zip(ROWS["a"], ROWS["b"])]

        # What the engine does with a frame the public verbs build: the
        # column of `map` runs through the runtime the session sets, and a
        # function that fails is refused.
        loop_triple = [None if a is None else a * 3 - 1 for a in ROWS["a"]]
        loop_plain_tag = ["(none)" if s is None else s.lower() for s in ROWS["s"]]
        score_frame = frame.assign(t=frame["a"].map(user.triple))
        for run in ("the first run", "a second run on the same session"):
            got = score_frame.materialize().to_arrow()
            assert got.schema.names == ["a", "b", "s", "t"], got.schema.names
            same_as_loop("a of the frame, " + run, got.column("a").to_pylist(), ROWS["a"])
            same_as_loop("t of the frame, " + run, got.column("t").to_pylist(), loop_triple)
        mapped = frame.assign(
            tag=frame["s"].map(user.tag),
            plain=frame["s"].map(user.plain_tag),
            ignored=frame["s"].map(user.plain_tag, na_action="ignore"),
            shifted=frame["a"].map(user.shifted),
        )
        got = mapped.materialize().to_arrow()
        same_as_loop("tag of the frame", got.column("tag").to_pylist(), loop_tag)
        same_as_loop("a plain function given every value", got.column("plain").to_pylist(), loop_plain_tag)
        loop_ignored = [None if s is None else s.lower() for s in ROWS["s"]]
        same_as_loop("a plain function with na_action='ignore'", got.column("ignored").to_pylist(), loop_ignored)
        same_as_loop("shifted of the frame", got.column("shifted").to_pylist(), loop_shifted)

        # A file of many row groups: the rows reach the engine in more than
        # one batch, and each row's `t` must be the loop's for that row's `a`.
        big_path = os.path.join(work, "big.parquet")
        big_ids = list(range(BIG_ROWS))
        big_a = [(i * 7919) % BIG_ROWS - BIG_ROWS // 2 for i in big_ids]
        big = pa.table({"id": pa.array(big_ids, pa.int64()), "a": pa.array(big_a, pa.int64())})
        pq.write_table(big, big_path, row_group_size=BIG_GROUP)
        assert pq.ParquetFile(big_path).metadata.num_row_groups == BIG_ROWS // BIG_GROUP
        big_frame = komira.read_parquet(big_path)
        got = big_frame.assign(t=big_frame["a"].map(user.triple)).materialize().to_arrow()
        ids, a_got, t_got = (got.column(n).to_pylist() for n in ("id", "a", "t"))
        assert sorted(ids) == big_ids, "the frame's ids are not the file's"
        for i, a, t in zip(ids, a_got, t_got):
            if a != big_a[i] or t != big_a[i] * 3 - 1:
                raise AssertionError("row id {}: a {!r} and t {!r}, the loop a {!r} and t {!r}".format(i, a, t, big_a[i], big_a[i] * 3 - 1))
        got = big_frame.sort_values("id").assign(t=lambda d: d["a"].map(user.triple)).materialize().to_arrow()
        same_as_loop("t of the sorted frame of many row groups", got.column("t").to_pylist(), [a * 3 - 1 for a in big_a])

        def refused(fn):
            try:
                frame.assign(x=frame["a"].map(fn)).materialize().to_arrow()
            except komira.KomiraError as e:
                return str(e)
            raise AssertionError("the frame with {} ran".format(fn.__name__))

        text = refused(user.boom)
        want = "execute: UDF_RAISED: UDF 0 (user_udfs:boom, komira/python) (ERR_RAISED): "
        assert text.startswith(want), "boom is refused with {!r}, not {!r}...".format(text, want)
        assert "ValueError: seven is refused" in text and "(row 3 of the batch)" in text, text
        text = refused(user.die)
        want = "execute: UDF_WORKER_CRASHED: UDF 0 (user_udfs:die, komira/python) (ERR_WORKER_CRASHED): "
        assert text.startswith(want), "die is refused with {!r}, not {!r}...".format(text, want)
        got = score_frame.materialize().to_arrow()
        same_as_loop("t after a worker crashed", got.column("t").to_pylist(), loop_triple)

        # A call inside a larger expression is refused by the engine by name.
        try:
            frame.assign(y=frame["a"].map(user.triple) + 1).materialize().to_arrow()
        except komira.UnsupportedOperation as e:
            assert e.code == "LOWERING_UDF_UNSERVED", "a call under + is refused with {!r} ({})".format(str(e), e.code)
        else:
            raise AssertionError("a frame with a call under + ran")

        # A session of its own runs the frame too, and closing it removes the
        # scratch tree it made.
        own = komira.Session()
        own_frame = komira.read_parquet(path, session=own)
        got = own_frame.assign(t=own_frame["a"].map(user.triple)).materialize().to_arrow()
        same_as_loop("t on a session of its own", got.column("t").to_pylist(), loop_triple)
        scratch = own._udf.root
        assert scratch is not None and os.path.isdir(os.path.join(scratch, "code")), scratch
        own.close()
        assert not os.path.exists(scratch), "closing the session left {}".format(scratch)

        # A row function that reads a column its read set leaves out is
        # refused when its module is imported, where it is decorated.
        with open(os.path.join(user_dir, OUTSIDE_MODULE + ".py"), "w", encoding="utf-8") as f:
            f.write(OUTSIDE_SOURCE)
        sys.path.insert(0, user_dir)
        try:
            importlib.import_module(OUTSIDE_MODULE)
        except komira.UnsupportedOperation as e:
            want = (
                "UDF_FIELD_NOT_DECLARED: the row function `outside()` reads 'b', which its read set ['a'] "
                "does not hold: add it to columns=[...]"
            )
            assert str(e) == want, "the row function is refused with {!r}, not {!r}".format(str(e), want)
        else:
            raise AssertionError("a row function reading outside its read set was declared")
        finally:
            sys.path.remove(user_dir)
        with komira.Session() as s:
            s.register_parquet("t", path)
            try:
                s.sql("SELECT score(a, b) AS score FROM t")
            except komira.UnsupportedOperation as e:
                want = (
                    "bind: SQL not supported: scalar function 'score'. No UDFs are declared on this catalog either "
                    "\u2014 declare one with `catalog.declare_udf(f)`"
                )
                assert str(e) == want, "SQL naming the UDF is refused with {!r} ({}), not {!r}".format(str(e), type(e).__name__, want)
            else:
                raise AssertionError("SQL naming a Python function ran")

        code_root = os.path.join(work, "code")
        os.mkdir(code_root)
        for fn in (user.score, user.tag, user.shifted, user.row_total):
            write_code(code_root, fn)
        with h.Env(lib_dir) as env:
            env.code_root = code_root
            inst = instance(env, planned, refs["score"])
            got = inst.call_ok(as_args(inst, columns["a"], columns["b"]))
            assert got.type == pa.int64(), got.type
            same_as_loop("score", got.to_pylist(), loop_score)
            same_as_loop("score of an empty batch", inst.call_ok([pa.array([], pa.int64()), pa.array([], pa.int64())]).to_pylist(), [])
            over = inst.call([pa.array([1, I64_MAX // 2], pa.int64()), pa.array([0, 0], pa.int64())])
            assert over.status == h.ERR_RETURN_TYPE and over.array is None, over.err
            assert over.err.row == 1, over.err
            assert over.err.message == "row 1 returned int {}, which is not int64 without loss".format((I64_MAX // 2) * 3), over.err
            same_as_loop("score after a refused batch", inst.call_ok([pa.array([2], pa.int64()), pa.array([1], pa.int64())]).to_pylist(), [5])

            tag = instance(env, planned, refs["tag"])
            got = tag.call_ok(as_args(tag, columns["s"]))
            assert got.type == planned.arrow_type(refs["tag"].return_type), (got.type, refs["tag"].return_type)
            same_as_loop("tag", got.to_pylist(), loop_tag)
            same_as_loop("tag of an empty batch", tag.call_ok(as_args(tag, pa.array([], pa.string()))).to_pylist(), [])

            shifted = instance(env, planned, refs["shifted"])
            got = shifted.call_ok([columns["a"]])
            assert got.type == pa.int64(), got.type
            same_as_loop("shifted", got.to_pylist(), loop_shifted)
            same_as_loop("shifted of an empty batch", shifted.call_ok([pa.array([], pa.int64())]).to_pylist(), [])

            rt = env.runtime()
            status, err = rt.validate(planned.spec(refs["row_total"], code_root))
            assert status == h.ERR_UNSUPPORTED, (status, err)
            want = "descriptor field 6 (recorded_fields) is not read by this build of komira/python"
            assert err.message == want, "the row function is refused with {!r}, not {!r}".format(err.message, want)

        # The same module with a wrong `score`, a code object of its own, run
        # by a fresh runtime (a zygote that has not imported the right one).
        wrong = h.make_zip({USER_MODULE + ".py": WRONG_SOURCE})
        digest = hashlib.sha256(wrong)
        with open(os.path.join(code_root, digest.hexdigest()), "wb") as f:
            f.write(wrong)
        with h.Env(lib_dir) as env:
            env.code_root = code_root
            inst = instance(env, planned, refs["score"], code=[(h.ROLE_BUNDLE, digest.digest())])
            got = inst.call_ok(as_args(inst, columns["a"], columns["b"])).to_pylist()
            try:
                same_as_loop("score", got, loop_score)
            except AssertionError as e:
                assert str(e) == "score: row 0: the worker answered 1, the loop 0", str(e)
            else:
                raise AssertionError("a worker answering one more than the loop on every row passed the comparison")


if __name__ == "__main__":
    main(sys.argv[1:])

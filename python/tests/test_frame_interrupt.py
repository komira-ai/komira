"""Ctrl-C during a frame's terminal on a library older than ABI 1.12, which has
no komira_plan_stream_run: the stand-in fake_threads.c built with FAKE_RUN and
FAKE_PLAN=11, whose komira_plan_stream takes a command from the plan's bytes
(the frame's scan path carries it between `@@`) and, for
`interrupted:<cmd>`, raises SIGINT in the calling thread, as a Ctrl-C during
the call does, and then runs <cmd>. These are the cases of
test_sql_interrupt.py, made through a frame. The plan runs on the calling
thread and cannot be interrupted; what this holds is what happens once the
call returns:

- with Python's own handler, materialize raises KeyboardInterrupt, and the
  stream the call filled before Python raised is released exactly once;
- the same session then runs the next plan and reads its answer, and does so
  again after a second interrupted plan;
- a refusal (-3) during which SIGINT arrives raises KeyboardInterrupt, makes
  no stream, and the session answers after it; the refusal with no signal
  carries its message and status;
- with a handler that does not raise, materialize returns the result, which
  reads in full, and the handler has run once;
- with SIGINT ignored, materialize returns the result as if no signal came;
- a `progress` given to materialize or to collect raises KomiraError naming
  komira_plan_stream_run and ABI 1.12, makes no run handle and no call, and
  is never called; a `progress` that is not callable is still a TypeError;
  the session answers after;
- every plan ran through komira_plan_stream (journaled `plan`), and no run
  handle was made; no call overlapped another, and the session closes.

    test_frame_interrupt.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/fake_plan_v1_11/libkomira.so` is the stand-in reporting version 1.11
(`--runtime-dir`, which the rule passes, is not read).
"""

import ctypes
import gc
import os
import signal
import sys

import komira
from komira import KomiraError
from komira import _native, _ops
from komira._frame import DataFrame
from komira._ops import Field
from komira._plan import parquet_source
from komira._plan._wire import arrow_id, field, pb
from komira.pl._frame import _scan_frame

SCHEMA = pb.WireSchema(fields=[field("n", arrow_id("int64"), True)])


def path_of(cmd):
    """A scan path that carries the stand-in's command `cmd`."""
    return "/stand-in/@@{}@@.parquet".format(cmd)


def frame(s, cmd):
    """A pandas-shaped frame on `s` whose plan runs the command `cmd`."""
    path = path_of(cmd)
    scan = _ops.scan(path, "parquet", (Field("n", "int64"),))
    return DataFrame._new(s, scan, {path: parquet_source(path, SCHEMA.SerializeToString())})


def lazy(s, cmd):
    """A polars-shaped frame on `s` whose plan runs the command `cmd`."""
    path = path_of(cmd)
    return _scan_frame(s, path, "parquet", parquet_source(path, SCHEMA.SerializeToString()), SCHEMA)


class Fake:
    """The stand-in's journal and stream counts."""

    def __init__(self, path):
        lib = ctypes.CDLL(path)
        self._journal = lib.fake_journal
        self._journal.argtypes, self._journal.restype = [ctypes.c_char_p, ctypes.c_size_t], ctypes.c_size_t
        self._streams = lib.fake_streams
        self._streams.argtypes = [ctypes.POINTER(ctypes.c_int64)] * 2
        self._streams.restype = None
        self._overlaps = lib.fake_overlaps
        self._overlaps.argtypes, self._overlaps.restype = [], ctypes.c_int

    def journal(self):
        n = self._journal(None, 0)
        buf = ctypes.create_string_buffer(n)
        self._journal(buf, n)
        return buf.raw[:n].decode().splitlines()

    def streams(self):
        """(made, released), once every dropped stream was collected."""
        gc.collect()
        made, released = ctypes.c_int64(0), ctypes.c_int64(0)
        self._streams(ctypes.byref(made), ctypes.byref(released))
        return made.value, released.value

    def overlaps(self):
        return self._overlaps()


def raised(call):
    """The exception `call` raises."""
    try:
        call()
    except BaseException as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def since(fake, before):
    made, released = fake.streams()
    return made - before[0], released - before[1]


def check_interrupted_plan(fake, s):
    """An interrupted plan raises KeyboardInterrupt, and the one stream the
    call made is released."""
    before = fake.streams()
    e = raised(lambda: frame(s, "interrupted:ok").materialize())
    assert type(e) is KeyboardInterrupt, repr(e)
    del e
    assert since(fake, before) == (1, 1), since(fake, before)


def check_answers(fake, s):
    """The session runs a frame's plan and reads its whole answer: no rows of
    `n: int64`."""
    before = fake.streams()
    t = frame(s, "ok").materialize().to_arrow()
    assert t.num_rows == 0 and t.schema.names == ["n"], t
    assert since(fake, before) == (1, 1), since(fake, before)


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    directory = os.path.join(lib_dir, "fake_plan_v1_11")
    native = _native.load(directory)
    assert native.abi_version == 1011, native.abi_version
    assert native.has("komira_plan_stream") and not native.has("komira_plan_stream_run")
    fake = Fake(os.path.join(directory, _native._LIB_NAME))

    # Python's own handler, whatever the process was started with (a parent
    # that ignores SIGINT leaves it ignored in the child).
    signal.signal(signal.SIGINT, signal.default_int_handler)

    with komira.Session() as s:
        check_interrupted_plan(fake, s)
        check_answers(fake, s)
        check_interrupted_plan(fake, s)
        check_answers(fake, s)

        # A refusal during which SIGINT arrives: KeyboardInterrupt, no stream,
        # and the session answers the next call.
        before = fake.streams()
        e = raised(lambda: frame(s, "interrupted:fail:lower: the stand-in has no file").materialize())
        assert type(e) is KeyboardInterrupt, repr(e)
        del e
        assert since(fake, before) == (0, 0), since(fake, before)
        check_answers(fake, s)
        # The refusal itself, with no signal, still carries its message.
        e = raised(lambda: lazy(s, "fail:lower: the stand-in has no file").collect())
        assert type(e) is KomiraError and str(e) == "lower: the stand-in has no file" and e.status == -3, repr(e)

        # A handler that does not raise runs once, and materialize returns
        # the answer, which reads in full.
        seen = []
        signal.signal(signal.SIGINT, lambda signum, frame: seen.append(signum))
        before = fake.streams()
        result = frame(s, "interrupted:ok").materialize()
        assert seen == [signal.SIGINT], seen
        assert result.to_arrow().num_rows == 0
        del result
        assert since(fake, before) == (1, 1), since(fake, before)

        # SIGINT ignored: as if no signal came.
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        before = fake.streams()
        assert lazy(s, "interrupted:ok").collect().to_arrow().num_rows == 0
        assert since(fake, before) == (1, 1), since(fake, before)

        signal.signal(signal.SIGINT, signal.default_int_handler)
        check_answers(fake, s)

        # A 1.11 library has no komira_plan_stream_run, so progress cannot be
        # read: refused before any handle or call is made.
        want = "komira_plan_stream_run needs libkomira ABI version 1.12; the library at {} is 1.11".format(native.path)
        calls = []
        mark = len(fake.journal())
        before = fake.streams()
        for run in (
            lambda: frame(s, "ok").materialize(progress=lambda done, total: calls.append((done, total))),
            lambda: lazy(s, "ok").collect(progress=lambda done, total: calls.append((done, total))),
        ):
            e = raised(run)
            assert type(e) is KomiraError and str(e) == want and e.status is None, repr(e)
        e = raised(lambda: frame(s, "ok").materialize(progress=5))
        assert type(e) is TypeError and str(e) == "progress must be callable, not int", repr(e)
        assert calls == [] and since(fake, before) == (0, 0), (calls, since(fake, before))
        assert fake.journal()[mark:] == [], fake.journal()[mark:]
        check_answers(fake, s)

    assert s.closed
    lines = fake.journal()
    assert not any(line.startswith("r") for line in lines), lines
    assert any(" plan ok enter" in line for line in lines) and not any(" plan_run " in line for line in lines), lines
    assert fake.overlaps() == 0, lines
    print("frame_interrupt: libkomira {} answers a frame after Ctrl-C and releases every stream".format(komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])

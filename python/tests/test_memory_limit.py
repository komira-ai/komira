"""Session(memory_limit=) on the real libkomira, over labels.parquet (3000 rows,
`id` INT64 0 to 2999 and `label` cycling alpha to echo), through the polars-shaped
frames (`komira.pl.scan_parquet`, whose `collect()` runs the plan):

- with a memory limit of 1 byte, each frame whose operator must hold state
  raises MemoryLimitError from `collect`: an aggregate with no group key, a
  group_by over an integer key and over a string key, an n_unique, a sort and
  a row-number window. The error is a KomiraError, has status -3, the code
  MEMORY_BUDGET_EXCEEDED and the step "execute", and its message is the
  engine's, which starts with the code and names the operator that was denied
  memory and its budget;
- the session answers the next frame after the refusal, and a scan of a file
  that is not there is still a bind-step KomiraError, not a MemoryLimitError;
- the same frames, on a session with no limit and on one with a limit of
  1 GiB (and two workers), give the same answers, which are the ones the file
  holds.

    test_memory_limit.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` and `<dir>/labels.parquet`
the Parquet file.
"""

import os
import sys

import komira
from komira import _native

import komira.pl as kpl

FRAMES = {
    "an aggregate": lambda lf: lf.select(kpl.len().alias("n"), kpl.col("id").sum().alias("total")),
    "a group_by over an integer key": lambda lf: lf.group_by("id").agg(kpl.len().alias("n")),
    "a group_by over a string key": lambda lf: lf.group_by("label").agg(kpl.len().alias("n")),
    "an n_unique": lambda lf: lf.select(kpl.col("label").n_unique().alias("n")),
    "a sort": lambda lf: lf.sort("id", descending=True).select("id"),
    "a row-number window": lambda lf: lf.select(
        kpl.col("id"), kpl.col("id").rank("ordinal").over(order_by="id").alias("r")
    ),
}


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def answers(labels, s):
    """The rows of each frame; the rows of every frame but the sort in a fixed
    order, since a group_by's order is the engine's."""
    out = {}
    lf = kpl.scan_parquet(labels, session=s)
    for name, build in FRAMES.items():
        rows = build(lf).collect().to_arrow().to_pylist()
        out[name] = rows if name == "a sort" else sorted(rows, key=lambda r: sorted(r.items()))
    return out


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    assert komira.abi_version() >= 1007, komira.abi_version()
    labels = os.path.join(lib_dir, "labels.parquet")

    # A limit too small for any operator's state.
    with komira.Session(memory_limit=1) as s:
        lf = kpl.scan_parquet(labels, session=s)
        for name, build in FRAMES.items():
            e = raised(lambda: build(lf).collect())
            assert type(e) is komira.MemoryLimitError, (name, repr(e))
            assert isinstance(e, komira.KomiraError), name
            assert (e.status, e.code, e.step) == (-3, "MEMORY_BUDGET_EXCEEDED", "execute"), (name, e.status, e.code, e.step)
            assert str(e).startswith("execute: [Processor] MEMORY_BUDGET_EXCEEDED: pipeline_exec: the "), (name, str(e))
            assert " was denied " in str(e) and "budget 1" in str(e), (name, str(e))
        # The session answers the next frame, and other refusals keep their class.
        e = raised(lambda: kpl.scan_parquet(os.path.join(lib_dir, "nosuch.parquet"), session=s))
        assert type(e) is not komira.MemoryLimitError and isinstance(e, komira.KomiraError), repr(e)
        assert (e.status, e.step) == (-3, "bind"), (e.status, e.step)
        e = raised(lambda: FRAMES["a sort"](lf).collect())
        assert type(e) is komira.MemoryLimitError, repr(e)

    # No limit, and a limit that holds the state: the same answers.
    with komira.Session() as s:
        want = answers(labels, s)
    assert want["an aggregate"] == [{"n": 3000, "total": 4498500}], want["an aggregate"]
    assert [r["id"] for r in want["a group_by over an integer key"]] == list(range(3000))
    assert [r["n"] for r in want["a group_by over a string key"]] == [600] * 5
    assert want["an n_unique"] == [{"n": 5}], want["an n_unique"]
    assert [r["id"] for r in want["a sort"]] == list(range(2999, -1, -1))
    assert [r["r"] for r in want["a row-number window"]] == list(range(1, 3001))
    with komira.Session(threads=2, memory_limit=1 << 30) as s:
        assert answers(labels, s) == want
    print("memory limit: a limit of 1 byte raises MemoryLimitError for each operator, 1 GiB answers")


if __name__ == "__main__":
    main(sys.argv[1:])

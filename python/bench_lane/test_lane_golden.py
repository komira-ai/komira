"""The tiny reference checked in beside the lane (python/bench_lane/tiny_reference/),
held to the one the oracle writes (`:tiny_reference`): the same files, byte for
byte. The TypeScript lane's tests read the checked-in copy, so they hold no
Python rule; this test is what keeps that copy the oracle's.

    <prefix>/bin/python3.13 -I test_lane_golden.py --site <dir> [--host-lib <lib>]...
        --golden <dir> --reference <dir>

Run by wheel_install_run.py (python/bench_lane/BUCK `golden_test`). When the
oracle's output changes (the generator, the corpus or DuckDB's pin), copy the
output of `./buck2 build komira//python/bench_lane:tiny_reference
--show-output` over python/bench_lane/tiny_reference/. The cases:

- test_the_checked_in_reference_is_the_oracles: no file missing, none extra,
  none different.
- test_a_missing_an_extra_and_a_changed_file_are_each_named: `differences`
  over two directories of the test's own reports each kind, by path.

Derived from TPC-H; not comparable to published TPC-H results.
"""

import os
import sys
import tempfile

OPTS = {}


def files_of(root):
    """{path below `root`: bytes} of every file under `root`."""
    out = {}
    for top, dirs, names in os.walk(root):
        dirs.sort()
        for name in names:
            path = os.path.join(top, name)
            with open(path, "rb") as f:
                out[os.path.relpath(path, root)] = f.read()
    return out


def differences(golden, reference):
    """The ways the directory `golden` differs from `reference`, one line
    each, in path order; empty when they hold the same files."""
    have, want = files_of(golden), files_of(reference)
    out = []
    for path in sorted(set(have) | set(want)):
        if path not in have:
            out.append("missing from the checked-in copy: " + path)
        elif path not in want:
            out.append("not written by the oracle: " + path)
        elif have[path] != want[path]:
            out.append("differs from the oracle's: " + path)
    return out


def test_the_checked_in_reference_is_the_oracles():
    found = differences(OPTS["golden"], OPTS["reference"])
    assert not found, (
        "python/bench_lane/tiny_reference/ is not the oracle's output; copy the output of "
        "`./buck2 build komira//python/bench_lane:tiny_reference --show-output` over it:\n" + "\n".join(found)
    )
    assert "answers.json" in files_of(OPTS["golden"])


def _write(root, path, data):
    full = os.path.join(root, path)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, "wb") as f:
        f.write(data)


def test_a_missing_an_extra_and_a_changed_file_are_each_named():
    with tempfile.TemporaryDirectory(dir=os.getcwd()) as d:
        golden, reference = os.path.join(d, "golden"), os.path.join(d, "reference")
        for root in (golden, reference):
            _write(root, "answers.json", b"{}")
            _write(root, "tpch/region.parquet", b"same")
        assert differences(golden, reference) == []
        _write(reference, "tpch/nation.parquet", b"new")
        _write(golden, "h2o_join/x.parquet", b"old")
        _write(golden, "answers.json", b"{ }")
        assert differences(golden, reference) == [
            "differs from the oracle's: answers.json",
            "not written by the oracle: h2o_join/x.parquet",
            "missing from the checked-in copy: tpch/nation.parquet",
        ], differences(golden, reference)


def main(argv):
    i = 0
    while i < len(argv):
        flag = argv[i]
        if i + 1 >= len(argv):
            raise SystemExit("test_lane_golden: {} needs a value".format(flag))
        if flag != "--host-lib":
            OPTS[flag[2:]] = argv[i + 1]
        i += 2
    for k in ("golden", "reference"):
        if k not in OPTS:
            raise SystemExit("test_lane_golden: --{} is required".format(k))
    for name in sorted(n for n in globals() if n.startswith("test_")):
        globals()[name]()
        print("ok " + name)


if __name__ == "__main__":
    main(sys.argv[1:])

"""The CSV skip (the number of lines skipped before the header) of
`Native.csv_binding`, which `komira.read_csv(skiprows=...)` reaches, on the
stand-in (fake_libkomira.c):

- a skip above 0 reaches komira_csv_binding_with_skip with the skip as given,
  up to the largest int64, and a skip of 0, given or left out, reaches
  komira_csv_binding;
- a boolean, a non-integer, a negative skip and one past the largest int64
  are refused before any call.

    test_csv_skip.py --lib-dir <dir> --runtime-dir <dir> --fake <name>

`<dir>/<name>/libkomira.so` is a stand-in of fake_libkomira.c
(`--runtime-dir`, which the rule passes, is not read).
"""

import ctypes
import os
import sys

import komira
from komira import _native


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def main(args):
    def arg(name):
        return args[args.index(name) + 1]

    directory = os.path.abspath(os.path.join(arg("--lib-dir"), arg("--fake")))
    native = _native.load(directory)
    assert native.has("komira_csv_binding_with_skip")

    fake = ctypes.CDLL(native.path, mode=ctypes.RTLD_LOCAL)
    fake.komira_fake_csv_binding_calls.restype = ctypes.c_int32

    def calls():
        return fake.komira_fake_csv_binding_calls()

    ctx = native.ctx_new()
    # The stand-in answers its calls in the mode it is set to: "ok" makes
    # every call succeed.
    fake.komira_fake_set_mode(b"ok")

    # A skip of 0 is the call without a skip.
    got = native.csv_binding(ctx, "c.csv", delimiter=";", has_header=True, all_varchar=False)
    assert got == b"csv:c.csv:59:1:0", got
    got = native.csv_binding(ctx, "c.csv", delimiter=";", has_header=True, all_varchar=False, skip=0)
    assert got == b"csv:c.csv:59:1:0", got

    def refused_before_any_call(skip, cls, message):
        before = calls()
        e = raised(
            lambda: native.csv_binding(ctx, "c.csv", delimiter=",", has_header=True, all_varchar=False, skip=skip)
        )
        assert type(e) is cls and str(e) == message, repr(e)
        assert calls() == before, (calls(), before)

    refused_before_any_call(True, TypeError, "skip must be an int, not bool")
    refused_before_any_call("1", TypeError, "skip must be an int, not str")
    refused_before_any_call(1.0, TypeError, "skip must be an int, not float")
    refused_before_any_call(-1, ValueError, "skip must be 0 or more, and fit in 64 bits, not -1")
    refused_before_any_call(2**63, ValueError, "skip must be 0 or more, and fit in 64 bits, not {}".format(2**63))

    got = native.csv_binding(ctx, "c.csv", delimiter=";", has_header=True, all_varchar=False, skip=2)
    assert got == b"csv:c.csv:59:1:0:2", got
    got = native.csv_binding(ctx, "c.csv", delimiter=",", has_header=False, all_varchar=True, skip=2**63 - 1)
    assert got == b"csv:c.csv:44:0:1:9223372036854775807", got
    print("csv_skip: libkomira {} serves the CSV skip".format(komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
